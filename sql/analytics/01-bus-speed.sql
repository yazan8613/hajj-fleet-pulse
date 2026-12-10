SET client_encoding = 'UTF8';

-- View: distance and average speed per bus per run
CREATE OR REPLACE VIEW mob.v_bus_speed AS
SELECT
    b_id,
    run_no,
    round((twAvg(speed(traj)) * 3.6)::numeric, 1) AS avg_kmh,
    round((length(traj) / 1000)::numeric, 1) AS km
FROM mob.bus_run;

-- Average speed per plan
SELECT
    p.plan_id,
    pt.plan_type_name,
    c.company_name,
    COUNT(DISTINCT v.b_id) AS active_buses,
    round(AVG(v.km)::numeric, 1) AS avg_km,
    round(AVG(v.avg_kmh)::numeric, 1) AS plan_avg_kmh
FROM mob.v_bus_speed v
JOIN ref.bus_plan bp ON bp.bus_id = v.b_id
JOIN ref.plan_3nf p ON p.plan_id = bp.plan_id
JOIN ref.plan_type pt ON pt.plan_type_id = p.plan_type_id
JOIN ref.office o ON o.office_id = p.office_id
JOIN ref.company c ON c.company_id = o.company_id
GROUP BY p.plan_id, pt.plan_type_name, c.company_name
ORDER BY plan_avg_kmh ASC;

-- Top 5 slowest plans explained by zone dwell time
WITH slowest_plans AS (
    SELECT
        p.plan_id,
        pt.plan_type_name,
        c.company_name,
        COUNT(DISTINCT v.b_id) AS buses,
        round(AVG(v.km)::numeric, 1) AS avg_km,
        round(AVG(v.avg_kmh)::numeric, 1) AS plan_avg_kmh
    FROM mob.v_bus_speed v
    JOIN ref.bus_plan bp ON bp.bus_id = v.b_id
    JOIN ref.plan_3nf p ON p.plan_id = bp.plan_id
    JOIN ref.plan_type pt ON pt.plan_type_id = p.plan_type_id
    JOIN ref.office o ON o.office_id = p.office_id
    JOIN ref.company c ON c.company_id = o.company_id
    GROUP BY p.plan_id, pt.plan_type_name, c.company_name
    ORDER BY plan_avg_kmh ASC
    LIMIT 5
)
SELECT
    sp.plan_id,
    sp.plan_type_name,
    sp.buses,
    sp.avg_km,
    sp.plan_avg_kmh,
    zv.role,
    round(AVG(EXTRACT(EPOCH FROM zv.dwell) / 60.0)::numeric, 1) AS avg_dwell_min
FROM slowest_plans sp
LEFT JOIN mob.zone_visit zv ON zv.plan_id = sp.plan_id
GROUP BY sp.plan_id, sp.plan_type_name, sp.buses, sp.avg_km, sp.plan_avg_kmh, zv.role
ORDER BY sp.plan_avg_kmh ASC, avg_dwell_min DESC;
