SET client_encoding = 'UTF8';
BEGIN;

-- Build one temporal point sequence per bus/run in WGS84, split at gaps > 5 minutes,
-- then transform to UTM 37N so distance and buffer operations are measured in meters.
DROP TABLE IF EXISTS mob.zone_visit, mob.bus_run CASCADE;
CREATE TABLE mob.bus_run (
    b_id bigint NOT NULL REFERENCES ref.bus_3nf(bus_id),
    run_no integer NOT NULL,
    traj tgeompoint NOT NULL,
    PRIMARY KEY (b_id,run_no)
);

INSERT INTO mob.bus_run(b_id,run_no,traj)
SELECT b_id,run_no,
       transform(
         tgeompointSeqSetGaps(
           array_agg(tgeompoint(geom,sim_ts) ORDER BY sim_ts),
           INTERVAL '5 minutes'
         ),
         32637
       )
FROM silver.position
GROUP BY b_id,run_no
HAVING COUNT(*) >= 2;
CREATE INDEX idx_mob_bus_run_traj ON mob.bus_run USING gist(traj);

-- Zone geometries are prepared and deduplicated in 01-transform.sql.
-- Join each bus only to zones assigned to its plan. tDwithin/eDwithin is intentionally
-- not used: the assignment instructions require a temporal intersection with a buffer.
CREATE TABLE mob.zone_visit (
    visit_id bigserial PRIMARY KEY,
    b_id bigint NOT NULL,
    run_no integer NOT NULL,
    plan_id text NOT NULL,
    zone_id integer NOT NULL,
    role text NOT NULL,
    enter_ts timestamptz NOT NULL,
    exit_ts timestamptz NOT NULL,
    dwell interval NOT NULL CHECK (dwell >= INTERVAL '0 seconds')
);

WITH periods AS (
    SELECT r.b_id,r.run_no,bp.plan_id,z.zone_id,pz.role,
           whenTrue(tIntersects(r.traj,ST_Buffer(z.geom_utm,30))) AS periods_inside
    FROM mob.bus_run r
    JOIN ref.bus_plan bp ON bp.bus_id=r.b_id
    JOIN ref.plan_zone pz ON pz.plan_id=bp.plan_id
    JOIN ref.zone z ON z.zone_id=pz.zone_id
), unpacked AS (
    SELECT b_id,run_no,plan_id,zone_id,role,
           unnest(spans(periods_inside)) AS visit_span
    FROM periods
    WHERE periods_inside IS NOT NULL
)
INSERT INTO mob.zone_visit(b_id,run_no,plan_id,zone_id,role,enter_ts,exit_ts,dwell)
SELECT b_id,run_no,plan_id,zone_id,role,
       lower(visit_span),upper(visit_span),duration(visit_span)
FROM unpacked
WHERE upper(visit_span) >= lower(visit_span);

CREATE INDEX idx_mob_zone_visit_plan ON mob.zone_visit(plan_id,role);
CREATE INDEX idx_mob_zone_visit_bus_run ON mob.zone_visit(b_id,run_no);
COMMIT;
