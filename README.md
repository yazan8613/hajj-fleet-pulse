# Hajj Fleet Pulse — corrected project package

## 0. Required files that were absent from the uploaded archive

The uploaded ZIP did **not** contain the instructor-provided simulator implementation or reference CSVs.
They are not generated or replaced with synthetic data here.

- Put the original `plans.csv` and `buses.csv` in `data/`.
- Put the instructor-provided simulator Dockerfile/source and `config.example.json` in `simulator/`.
- Start the database with `docker compose up -d`.
- Start the simulator after supplying its original files with `docker compose --profile simulator up -d --build`.

The `simulator/README_REQUIRED.md` and `data/README_REQUIRED.md` document these missing prerequisites.

## 1. Database and ingestion

```bash
docker compose up -d
psql postgresql://student:student@localhost:5432/transit -v ON_ERROR_STOP=1 -f sql/ddl/01-schema.sql
pip install -r ingest/requirements.txt
python ingest/ingester.py
```

After the feed finishes, create the normalized tables and run the transformations as shown below.

The ingester loads the original CSVs, pages through `/buses` with a limit of 5,000, polls `/status`,
assigns each GPS row to the run whose `windowStart` is latest but not later than the device timestamp,
flattens WebSocket frames, writes micro-batches using COPY, preserves each source record as JSONB,
and writes one audit row per committed batch. It flushes and clears the batch only after a successful
commit, reconnects with exponential backoff, and logs disconnects.

Environment variables: `DB_DSN`, `SIM_HTTP_URL`, `SIM_WS_URL`, `API_TOKEN`, `BATCH_INTERVAL_SEC`,
`BATCH_MAX_ROWS`.

## 2. Transformations (run after the ingestion feed has completed)

```bash
psql postgresql://student:student@localhost:5432/transit -v ON_ERROR_STOP=1 -f sql/ddl/02-normalized-and-silver.sql
psql postgresql://student:student@localhost:5432/transit -v ON_ERROR_STOP=1 -f sql/transform/01-transform.sql
psql postgresql://student:student@localhost:5432/transit -v ON_ERROR_STOP=1 -f sql/transform/02-trajectories-and-zones.sql
```

`01-transform.sql` rebuilds the 3NF entities and DQ/Silver layers from raw data. It distinguishes exact JSON
payload duplicates from repeated `(b_id, run_no, dt)`, checks arrival order before sorting by simulated time,
checks invalid coordinates/speed, missing run metadata, unknown buses, late arrivals, clock skew and
impossible jumps. The 150 km/h implied-speed threshold is an explicit project assumption and should be
explained/adjusted by the team if the instructor provides a different acceptable operating threshold.

`02-trajectories-and-zones.sql` uses MobilityDB's `tgeompointSeqSetGaps` constructor with a five-minute
maximum time gap and transforms the result to EPSG:32637. Zone visits use `whenTrue(tIntersects(...))`
against a 30 m buffer, joined only to each bus's assigned plan zones.

## 3. Analytics and reproducible index benchmark

```bash
psql postgresql://student:student@localhost:5432/transit -v ON_ERROR_STOP=1 -f sql/analytics/01-bus-speed.sql
pip install -r ingest/requirements.txt
python scripts/benchmark_indexes.py
```

The benchmark script performs one warm-up plus five measured `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)`
runs for each of the three required queries, reports median execution time and buffer counts, measures
index build time and index size, and restores the unique `(b_id,run_no,sim_ts)` constraint. Save its JSON
output in `docs/` and update the report with the newly measured results.

## 4. Validation checks

```sql
SELECT COUNT(*) FROM raw.position;
SELECT COUNT(*) FROM silver.position;
SELECT reason, COUNT(*) FROM dq.rejected_position GROUP BY reason ORDER BY reason;
SELECT COUNT(*) FROM mob.bus_run;
SELECT role, COUNT(*) FROM mob.zone_visit GROUP BY role ORDER BY role;
SELECT * FROM dq.summary;
```

## 5. Report and academic integrity

The report supplied in the original ZIP contains previously reported measurements and row counts. Those
numbers could not be independently verified from this archive because the simulator, CSVs, database, and
execution logs were absent. Re-run the pipeline and benchmark before treating those values as final.
See `docs/report-validation-status.md` for the exact items that must be refreshed. The report's PostgreSQL
version statement has been corrected to 17 in the PDF.

## 6. Academic integrity / AI-tools disclosure

ChatGPT was used during project review and code correction to identify and repair implementation issues.
If the team also used Gemini or other tools, list each tool and the specific work it assisted with. Every team
member must be able to explain every submitted line and verify all generated results independently.
