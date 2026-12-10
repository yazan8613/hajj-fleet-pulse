"""Reproducible index benchmark: warm-up + median of five EXPLAIN ANALYZE runs."""
import json, os, statistics, time
import psycopg

DSN = os.getenv('DB_DSN', 'postgresql://student:student@localhost:5432/transit')
QUERIES = {
 'q1_bus_run_time': "SELECT position_id,sim_ts,sp FROM silver.position WHERE (b_id,run_no)=(SELECT b_id,run_no FROM silver.position ORDER BY b_id,run_no LIMIT 1) ORDER BY sim_ts",
 'q2_near_gate': "SELECT DISTINCT p.b_id FROM silver.position p CROSS JOIN LATERAL (SELECT entrance_utm AS geom_utm FROM ref.plan WHERE entrance_utm IS NOT NULL ORDER BY plan_id LIMIT 1) g WHERE ST_DWithin(ST_Transform(p.geom,32637),g.geom_utm,200)",
 'q3_speed_gt_5': "SELECT b_id,COUNT(*) FROM silver.position WHERE sp>5 GROUP BY b_id",
}
INDEXES = {
 'q1_bus_run_time': ('idx_bench_bus_run_ts', 'CREATE INDEX idx_bench_bus_run_ts ON silver.position(b_id,run_no,sim_ts)'),
 'q2_near_gate': ('idx_bench_geom_utm', 'CREATE INDEX idx_bench_geom_utm ON silver.position USING gist(ST_Transform(geom,32637))'),
 'q3_speed_gt_5': ('idx_bench_speed', 'CREATE INDEX idx_bench_speed ON silver.position(sp)'),
}

def explain(cur, sql):
    cur.execute('EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' + sql)
    doc = cur.fetchone()[0][0]
    plan = doc['Plan']
    return {'ms': float(doc['Execution Time']), 'shared_hit': int(plan.get('Shared Hit Blocks',0)),
            'shared_read': int(plan.get('Shared Read Blocks',0)), 'plan': plan.get('Node Type','unknown'),
            'plan_json': doc['Plan']}

def main():
    results=[]
    with psycopg.connect(DSN, autocommit=True) as conn:
      with conn.cursor() as cur:
        # Remove benchmark indexes from any earlier run and the pre-existing UNIQUE index,
        # so the baseline genuinely measures without the tested access paths.
        for name,_ in INDEXES.values(): cur.execute(f'DROP INDEX IF EXISTS silver.{name}')
        cur.execute('DROP INDEX IF EXISTS silver.idx_silver_bus_run_ts')
        cur.execute('DROP INDEX IF EXISTS silver.idx_silver_geom_utm')
        cur.execute('DROP INDEX IF EXISTS silver.idx_silver_sp')
        cur.execute('ALTER TABLE silver.position DROP CONSTRAINT IF EXISTS position_b_id_run_no_sim_ts_key')
        cur.execute('DROP INDEX IF EXISTS silver.position_b_id_run_no_sim_ts_key')
        for key,sql in QUERIES.items():
          cur.execute(sql)  # one warm-up
          samples=[explain(cur,sql) for _ in range(5)]
          results.append({'query':key,'phase':'without_index','median_ms':statistics.median(x['ms'] for x in samples),
                          'median_shared_read':statistics.median(x['shared_read'] for x in samples),
                          'median_shared_hit':statistics.median(x['shared_hit'] for x in samples),
                          'plans':[x['plan'] for x in samples]})
        build=[]
        for key,(name,ddl) in INDEXES.items():
          start=time.perf_counter(); cur.execute(ddl); elapsed=(time.perf_counter()-start)*1000
          cur.execute('SELECT pg_size_pretty(pg_relation_size(%s::regclass)),pg_relation_size(%s::regclass)',(f'silver.{name}',f'silver.{name}'))
          pretty,size=cur.fetchone(); build.append({'index':name,'build_ms':round(elapsed,3),'size_bytes':size,'size_pretty':pretty})
        for key,sql in QUERIES.items():
          cur.execute(sql)  # warm-up
          samples=[explain(cur,sql) for _ in range(5)]
          results.append({'query':key,'phase':'with_index','median_ms':statistics.median(x['ms'] for x in samples),
                          'median_shared_read':statistics.median(x['shared_read'] for x in samples),
                          'median_shared_hit':statistics.median(x['shared_hit'] for x in samples),
                          'plans':[x['plan'] for x in samples]})
        # Restore the uniqueness invariant from the silver DDL. The Q1 benchmark index
        # provides the same key order but is not unique; restore the unique constraint.
        cur.execute('DROP INDEX IF EXISTS silver.idx_bench_bus_run_ts')
        cur.execute('ALTER TABLE silver.position ADD CONSTRAINT position_b_id_run_no_sim_ts_key UNIQUE(b_id,run_no,sim_ts)')
    print(json.dumps({'measurements':results,'index_builds':build},indent=2))

if __name__=='__main__': main()
