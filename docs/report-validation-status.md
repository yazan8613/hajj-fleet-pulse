# Report validation and required refresh

This note accompanies the original four-page report. The original PDF's PostgreSQL version has been corrected
from 16 to 17 to match `docker-compose.yml`.

The uploaded archive did not contain `data/plans.csv`, `data/buses.csv`, the simulator source, a database dump,
or execution logs. Therefore the following figures in the original report remain **unverified** and must be
recomputed from the instructor's original inputs before submission:

- raw row counts, batch counts, active-bus counts and run number;
- DQ rejection counts and the count promoted to Silver;
- number of trajectories and zone-visit intervals;
- five slowest plans and their zone dwell explanations;
- all index execution times, buffer counts, index build times and index sizes.

The previous report described an `eDwithin` predicate on a temporal trajectory. The corrected SQL now follows
the assignment's approach: `whenTrue(tIntersects(traj, ST_Buffer(zone.geom_utm, 30)))`, without `eDwithin`.
The index benchmark has also been replaced by a runner that actually performs one warm-up and five measured
runs per query and computes the median. Replace the old numeric benchmark table with the JSON output from
`scripts/benchmark_indexes.py` after running it on the completed dataset.

Do not present the previous numeric results as newly verified results until the full pipeline has been rerun.
