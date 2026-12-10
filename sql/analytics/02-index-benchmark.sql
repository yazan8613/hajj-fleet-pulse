-- This SQL file reports the three benchmark queries. For a reproducible median-of-five
-- benchmark, run: python scripts/benchmark_indexes.py (see README).
-- The Python runner performs one warm-up + five measured EXPLAIN (ANALYZE, BUFFERS) runs,
-- captures plans/times/buffers, measures index build time and pg_relation_size.
\echo 'Existing indexes on silver.position:'
\di silver.*
\echo 'Run the reproducible benchmark with: python scripts/benchmark_indexes.py'

-- Q1: reports for one bus in one run, ordered by simulated time.
EXPLAIN (ANALYZE, BUFFERS)
SELECT position_id,sim_ts,sp FROM silver.position
WHERE (b_id,run_no)=(SELECT b_id,run_no FROM silver.position ORDER BY b_id,run_no LIMIT 1) ORDER BY sim_ts;

-- Q2: buses reporting within 200m of an entrance gate. Use the same expression as the GiST index.
EXPLAIN (ANALYZE, BUFFERS)
SELECT DISTINCT p.b_id
FROM silver.position p
CROSS JOIN LATERAL (
  SELECT geom_utm FROM ref.plan
  WHERE entrance_utm IS NOT NULL
  ORDER BY plan_id LIMIT 1
) gate
WHERE ST_DWithin(ST_Transform(p.geom,32637),gate.geom_utm,200);

-- Q3: expected to be low-selectivity when most reports exceed 5km/h.
EXPLAIN (ANALYZE, BUFFERS)
SELECT b_id,COUNT(*) FROM silver.position WHERE sp>5 GROUP BY b_id;
