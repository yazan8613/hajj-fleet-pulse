SET client_encoding = 'UTF8';
BEGIN;

-- Populate normalized reference entities.
INSERT INTO ref.company(company_name)
SELECT DISTINCT company_name
FROM (
  SELECT owner_company_name AS company_name FROM ref.plan
  UNION ALL
  SELECT service_company AS company_name FROM ref.bus
) companies
WHERE company_name IS NOT NULL AND btrim(company_name) <> ''
ON CONFLICT DO NOTHING;

INSERT INTO ref.office(company_id, office_number)
SELECT DISTINCT c.company_id, COALESCE(p.owner_office_number, 'DEFAULT')
FROM ref.plan p JOIN ref.company c ON c.company_name = p.owner_company_name
ON CONFLICT DO NOTHING;

INSERT INTO ref.plan_type(plan_type_name)
SELECT DISTINCT plan_type_name FROM ref.plan WHERE plan_type_name IS NOT NULL
ON CONFLICT DO NOTHING;

INSERT INTO ref.transport_type(transport_type_name)
SELECT DISTINCT transport_type_name FROM ref.plan WHERE transport_type_name IS NOT NULL
ON CONFLICT DO NOTHING;

INSERT INTO ref.carrier(carrier_code, carrier_name_en)
SELECT DISTINCT carrier_code, COALESCE(carrier_name_en, carrier_code)
FROM ref.bus WHERE carrier_code IS NOT NULL
ON CONFLICT (carrier_code) DO NOTHING;

INSERT INTO ref.plan_3nf(plan_id, office_id, plan_type_id, transport_type_id, period,
                         number_of_buses, allocated_haj, path_geom, path_utm)
SELECT p.plan_id, o.office_id, pt.plan_type_id, tt.transport_type_id, p.period,
       p.number_of_buses, p.allocated_haj, p.path_geom, p.path_utm
FROM ref.plan p
JOIN ref.company c ON c.company_name = p.owner_company_name
JOIN ref.office o ON o.company_id = c.company_id AND o.office_number = COALESCE(p.owner_office_number,'DEFAULT')
JOIN ref.plan_type pt ON pt.plan_type_name = p.plan_type_name
JOIN ref.transport_type tt ON tt.transport_type_name = p.transport_type_name
ON CONFLICT (plan_id) DO NOTHING;

INSERT INTO ref.bus_3nf(bus_id, company_id, carrier_code, plate, category, seats)
SELECT b.bus_id, c.company_id, b.carrier_code, COALESCE(b.plate,'UNKNOWN'), b.category, COALESCE(b.seats,49)
FROM ref.bus b
LEFT JOIN ref.company c ON c.company_name=b.service_company
ON CONFLICT (bus_id) DO NOTHING;

-- Assign shared zones to plans. Each zone includes a 50m margin around its supplied geometry/key point.
TRUNCATE ref.plan_zone, ref.zone RESTART IDENTITY CASCADE;
WITH raw_zones AS (
    SELECT plan_id, 'get_parking'::text role, get_parking_name zname, get_parking_geom g4326,
           ST_Buffer(get_parking_utm,50) gutm FROM ref.plan WHERE get_parking_utm IS NOT NULL
    UNION ALL
    SELECT plan_id,'set_parking',set_parking_name,set_parking_geom,ST_Buffer(set_parking_utm,50)
    FROM ref.plan WHERE set_parking_utm IS NOT NULL
    UNION ALL
    SELECT plan_id,'pickup',start_point_name,start_point_geom,ST_Buffer(start_point_utm,50)
    FROM ref.plan WHERE start_point_utm IS NOT NULL
    UNION ALL
    SELECT plan_id,'entrance',entrance_name,COALESCE(entrance_polygon,entrance_point_geom),ST_Buffer(entrance_utm,50)
    FROM ref.plan WHERE entrance_utm IS NOT NULL
    UNION ALL
    SELECT plan_id,'dropoff',end_point_name,end_geom,ST_Buffer(end_utm,50)
    FROM ref.plan WHERE end_utm IS NOT NULL
), inserted AS (
    INSERT INTO ref.zone(zone_name,geom_wgs84,geom_utm,geom_hash)
    SELECT DISTINCT ON (md5(ST_AsBinary(gutm))) zname,g4326,gutm,md5(ST_AsBinary(gutm))
    FROM raw_zones WHERE gutm IS NOT NULL AND g4326 IS NOT NULL
    ORDER BY md5(ST_AsBinary(gutm)), zname
    ON CONFLICT (geom_hash) DO NOTHING
    RETURNING zone_id
)
INSERT INTO ref.plan_zone(plan_id,zone_id,role)
SELECT rz.plan_id,z.zone_id,rz.role
FROM raw_zones rz JOIN ref.zone z ON z.geom_hash=md5(ST_AsBinary(rz.gutm))
WHERE rz.gutm IS NOT NULL
ON CONFLICT DO NOTHING;

-- Rebuild silver/DQ deterministically from raw. Exact payload duplicates and repeated bus/device-time
-- pairs are separate rules. Arrival order is ingested_at/position_id; physical speed uses simulated time.
TRUNCATE silver.position, dq.rejected_position;

CREATE TEMP TABLE _enriched ON COMMIT DROP AS
WITH run_params AS (
    SELECT DISTINCT ON (runs) runs AS run_no, window_start, speed_factor
    FROM raw.sim_status
    WHERE runs IS NOT NULL AND window_start IS NOT NULL AND speed_factor IS NOT NULL
    ORDER BY runs, status_id DESC
)
SELECT r.*, rp.window_start, rp.speed_factor,
       CASE WHEN rp.window_start IS NOT NULL AND rp.speed_factor IS NOT NULL
            THEN (rp.window_start + ((r.dt-rp.window_start)*rp.speed_factor))::bigint END AS sim_ms,
       b.bus_id AS known_bus_id
FROM raw.position r
LEFT JOIN run_params rp ON rp.run_no=r.run_no
LEFT JOIN ref.bus_3nf b ON b.bus_id=r.b_id;

CREATE TEMP TABLE _classified ON COMMIT DROP AS
WITH flags AS (
    SELECT e.*,
      CASE
        WHEN b_id IS NULL OR st IS NULL OR dt IS NULL OR lt IS NULL OR ln IS NULL OR sp IS NULL OR ang IS NULL OR run_no IS NULL THEN 'missing_fields'
        WHEN known_bus_id IS NULL THEN 'unknown_bus_id'
        WHEN (lt=0 AND ln=0) OR lt NOT BETWEEN -90 AND 90 OR ln NOT BETWEEN -180 AND 180 THEN 'invalid_coordinates'
        WHEN sp < 0 OR sp > 160 THEN 'invalid_speed'
        WHEN window_start IS NULL OR speed_factor IS NULL OR sim_ms IS NULL THEN 'missing_run_metadata'
        WHEN ABS(st-dt) > 300000 THEN 'clock_skew'
        WHEN (st-dt) > 30000 THEN 'late_arrival'
        ELSE NULL
      END AS basic_reason,
      ROW_NUMBER() OVER (PARTITION BY payload ORDER BY position_id) AS exact_dup_rn,
      ROW_NUMBER() OVER (PARTITION BY b_id,run_no,dt ORDER BY ingested_at,position_id) AS bus_dt_dup_rn,
      LAG(dt) OVER (PARTITION BY b_id,run_no ORDER BY ingested_at,position_id) AS prior_arrival_dt
    FROM _enriched e
), sequenced AS (
    SELECT f.*,
      to_timestamp(sim_ms/1000.0) AS sim_ts,
      ST_SetSRID(ST_MakePoint(ln,lt),4326) AS geom,
      LAG(to_timestamp(sim_ms/1000.0)) OVER (PARTITION BY b_id,run_no ORDER BY sim_ms,position_id) AS prev_sim_ts,
      LAG(ST_SetSRID(ST_MakePoint(ln,lt),4326)) OVER (PARTITION BY b_id,run_no ORDER BY sim_ms,position_id) AS prev_geom
    FROM flags f
    WHERE basic_reason IS NULL AND exact_dup_rn=1 AND bus_dt_dup_rn=1
), speed_checked AS (
    SELECT s.*,
      CASE WHEN prev_geom IS NOT NULL AND sim_ts>prev_sim_ts
        THEN ST_DistanceSphere(geom,prev_geom)/EXTRACT(EPOCH FROM (sim_ts-prev_sim_ts))*3.6 END AS implied_kmh
    FROM sequenced s
)
SELECT e.position_id,e.b_id,e.run_no,e.st,e.dt,e.lt,e.ln,e.sp,e.ang,
  CASE
    WHEN e.basic_reason IS NOT NULL THEN e.basic_reason
    WHEN e.exact_dup_rn>1 THEN 'exact_duplicate'
    WHEN e.bus_dt_dup_rn>1 THEN 'duplicate_b_id_dt'
    WHEN e.prior_arrival_dt IS NOT NULL AND e.dt<e.prior_arrival_dt THEN 'out_of_order'
    WHEN s.prev_sim_ts IS NOT NULL AND s.sim_ts<=s.prev_sim_ts THEN 'non_increasing_sim_time'
    WHEN s.implied_kmh>150 THEN 'impossible_jump'
    ELSE NULL
  END AS reject_reason,
  to_timestamp(e.st/1000.0) AS st_ts,
  to_timestamp(e.dt/1000.0) AS dt_ts,
  to_timestamp(e.sim_ms/1000.0) AS sim_ts,
  ST_SetSRID(ST_MakePoint(e.ln,e.lt),4326) AS geom
FROM flags e
LEFT JOIN speed_checked s ON s.position_id=e.position_id;

INSERT INTO dq.rejected_position(position_id,b_id,run_no,st,dt,reason)
SELECT position_id,b_id,run_no,st,dt,reject_reason
FROM _classified WHERE reject_reason IS NOT NULL
ON CONFLICT (position_id) DO NOTHING;

INSERT INTO silver.position(position_id,b_id,run_no,st_ts,dt_ts,sim_ts,geom,sp,ang)
SELECT position_id,b_id,run_no,st_ts,dt_ts,sim_ts,geom,sp,ang
FROM _classified WHERE reject_reason IS NULL
ON CONFLICT (position_id) DO NOTHING;

CREATE OR REPLACE VIEW dq.summary AS
SELECT date_trunc('hour', COALESCE(to_timestamp(st/1000.0), rejected_at)) AS hour_bucket,
       reason, COUNT(*) AS rejected_count
FROM dq.rejected_position
GROUP BY 1,2
ORDER BY 1,3 DESC;
COMMIT;
