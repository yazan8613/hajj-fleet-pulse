"""Reliable WebSocket ingester for Hajj Fleet Pulse."""
import asyncio
import bisect
import csv
import json
import logging
import os
import time
from typing import Any

import psycopg
import requests
import websockets

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
log = logging.getLogger("ingester")

DB_DSN = os.getenv("DB_DSN", "postgresql://student:student@localhost:5432/transit")
HTTP_BASE = os.getenv("SIM_HTTP_URL", "http://localhost:8080")
WS_URL = os.getenv("SIM_WS_URL", "ws://localhost:8080/ws/positions")
API_TOKEN = os.getenv("API_TOKEN", "")
BATCH_INTERVAL_SEC = float(os.getenv("BATCH_INTERVAL_SEC", "1.5"))
BATCH_MAX_ROWS = int(os.getenv("BATCH_MAX_ROWS", "1500"))


def auth_headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {API_TOKEN}"} if API_TOKEN else {}


def load_reference_data(conn: psycopg.Connection) -> None:
    """Load the supplied reference CSVs. CSV files must be in ./data."""
    with conn.cursor() as cur:
        cur.execute("SET client_encoding = 'UTF8'")
        with open("data/plans.csv", encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                cur.execute("""
                    INSERT INTO ref.plan (
                      plan_id, owner_company_name, owner_office_number, plan_type_name,
                      period, transport_type_name, number_of_buses, allocated_haj,
                      timing_start_at, timing_start_at_hijri, timing_end_at, timing_end_at_hijri,
                      get_parking_name, get_parking_geom, get_parking_utm,
                      set_parking_name, set_parking_geom, set_parking_utm,
                      start_point_name, start_point_geom, start_point_utm,
                      entrance_name, entrance_point_geom, entrance_polygon, entrance_utm,
                      end_point_name, end_geom, end_utm, path_geom, path_utm, internal_path, updated_at
                    ) VALUES (
                      %(plan_id)s, %(owner_company_name)s, %(owner_office_number)s, %(plan_type_name)s,
                      %(period)s, %(transport_type_name)s, NULLIF(%(number_of_buses)s, '')::int,
                      NULLIF(%(allocated_haj)s, '')::int, %(timing_start_at)s, %(timing_start_at_hijri)s,
                      %(timing_end_at)s, %(timing_end_at_hijri)s,
                      %(get_parking_name)s, ST_GeomFromText(NULLIF(%(get_parking_geom)s, ''),4326),
                      ST_Transform(ST_GeomFromText(NULLIF(%(get_parking_geom)s, ''),4326),32637),
                      %(set_parking_name)s, ST_GeomFromText(NULLIF(%(set_parking_geom)s, ''),4326),
                      ST_Transform(ST_GeomFromText(NULLIF(%(set_parking_geom)s, ''),4326),32637),
                      %(start_point_name)s, ST_GeomFromText(NULLIF(%(start_point_geom)s, ''),4326),
                      ST_Transform(ST_GeomFromText(NULLIF(%(start_point_geom)s, ''),4326),32637),
                      %(entrance_name)s, ST_GeomFromText(NULLIF(%(entrance_point_geom)s, ''),4326),
                      ST_GeomFromText(NULLIF(%(entrance_polygon)s, ''),4326),
                      ST_Transform(COALESCE(ST_GeomFromText(NULLIF(%(entrance_polygon)s,''),4326),
                        ST_GeomFromText(NULLIF(%(entrance_point_geom)s,''),4326)),32637),
                      %(end_point_name)s, ST_GeomFromText(NULLIF(%(end_geom)s,''),4326),
                      ST_Transform(ST_GeomFromText(NULLIF(%(end_geom)s,''),4326),32637),
                      ST_GeomFromText(NULLIF(%(path_geom)s,''),4326),
                      ST_Transform(ST_GeomFromText(NULLIF(%(path_geom)s,''),4326),32637),
                      ST_GeomFromText(NULLIF(%(internal_path)s,''),4326), %(updated_at)s
                    ) ON CONFLICT (plan_id) DO NOTHING
                """, row)
        with open("data/buses.csv", encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                cur.execute("""
                    INSERT INTO ref.bus (bus_id, service_company, carrier_code, carrier_name_en, plate, category, seats)
                    VALUES (%(bus_id)s::bigint, %(service_company)s, %(carrier_code)s, %(carrier_name_en)s,
                            %(plate)s, %(category)s, NULLIF(%(seats)s,'')::int)
                    ON CONFLICT (bus_id) DO NOTHING
                """, row)
    conn.commit()
    log.info("Reference CSVs loaded")


def load_bus_plans(conn: psycopg.Connection) -> None:
    offset, limit, total_links = 0, 5000, 0
    with conn.cursor() as cur:
        while True:
            response = requests.get(f"{HTTP_BASE}/buses", params={"offset": offset, "limit": limit},
                                    headers=auth_headers(), timeout=30)
            response.raise_for_status()
            page = response.json()
            items = page.get("items", [])
            if not items:
                break
            for item in items:
                bus_id = item.get("bId", item.get("bus_id"))
                plan_id = item.get("planId", item.get("plan_id"))
                if bus_id is not None and plan_id is not None:
                    cur.execute("""INSERT INTO ref.bus_plan(bus_id,plan_id) VALUES (%s,%s)
                                   ON CONFLICT DO NOTHING""", (int(bus_id), str(plan_id)))
                    total_links += 1
            offset += len(items)
            if offset >= int(page.get("total", offset)):
                break
    conn.commit()
    log.info("Loaded %s bus-plan mappings", total_links)


def poll_status_once(conn: psycopg.Connection) -> dict[str, Any]:
    response = requests.get(f"{HTTP_BASE}/status", headers=auth_headers(), timeout=15)
    response.raise_for_status()
    status = response.json()
    with conn.cursor() as cur:
        cur.execute("""INSERT INTO raw.sim_status
          (runs,running,finished,window_start,window_end,speed_factor,active_buses,payload)
          VALUES (%s,%s,%s,%s,%s,%s,%s,%s::jsonb)""",
          (status.get("runs"), status.get("running"), status.get("finished"),
           status.get("windowStart"), status.get("windowEnd"), status.get("speedFactor"),
           status.get("activeBuses"), json.dumps(status)))
    conn.commit()
    return status


def get_run_windows(conn: psycopg.Connection) -> list[tuple[int, int, float]]:
    with conn.cursor() as cur:
        cur.execute("""SELECT runs, window_start, speed_factor
                        FROM (SELECT DISTINCT ON (runs) runs, window_start, speed_factor, status_id
                              FROM raw.sim_status
                              WHERE runs IS NOT NULL AND window_start IS NOT NULL AND speed_factor IS NOT NULL
                              ORDER BY runs, status_id DESC) s
                        ORDER BY window_start""")
        return [(int(r), int(w), float(sf)) for r, w, sf in cur.fetchall()]


def resolve_run(dt_ms: int | None, windows: list[tuple[int, int, float]], fallback: int) -> int:
    if dt_ms is None or not windows:
        return fallback
    starts = [item[1] for item in windows]
    index = bisect.bisect_right(starts, int(dt_ms)) - 1
    return windows[index][0] if index >= 0 else fallback


def flush_batch(conn: psycopg.Connection, batch: list[tuple]) -> int:
    if not batch:
        return 0
    # Tuple layout: b_id, st, dt, lt, ln, sp, ang, run_no, payload.
    send_times = [r[1] for r in batch if r[1] is not None]
    with conn.cursor() as cur:
        with cur.copy("COPY raw.position (b_id,st,dt,lt,ln,sp,ang,run_no,payload) FROM STDIN") as copy:
            for row in batch:
                copy.write_row(row)
        cur.execute("INSERT INTO raw.load_audit(rows_inserted,first_st,last_st) VALUES (%s,%s,%s)",
                    (len(batch), min(send_times) if send_times else None,
                     max(send_times) if send_times else None))
    conn.commit()
    return len(batch)


async def consume_stream(conn: psycopg.Connection) -> None:
    ws_target = f"{WS_URL}?token={API_TOKEN}" if API_TOKEN else WS_URL
    backoff, batch, last_poll = 1.0, [], 0.0
    last_flush = time.monotonic()
    empty_frames = total_inserted = 0
    status = poll_status_once(conn)
    fallback_run = int(status.get("runs") or 1)
    run_windows = get_run_windows(conn)
    last_poll = time.monotonic()
    if status.get("finished") and not status.get("running"):
        log.warning("Simulator feed is already finished; start the feed before launching the ingester")
        return

    while True:
        try:
            async with websockets.connect(ws_target, ping_interval=20, ping_timeout=20, close_timeout=10) as ws:
                log.info("Connected to %s", WS_URL)
                backoff = 1.0
                while True:
                    now = time.monotonic()
                    if now - last_poll >= 60:
                        status = poll_status_once(conn)
                        fallback_run = int(status.get("runs") or fallback_run)
                        run_windows = get_run_windows(conn)
                        last_poll = now
                        log.info("Status: run=%s running=%s finished=%s active=%s", fallback_run,
                                 status.get("running"), status.get("finished"), status.get("activeBuses"))

                    try:
                        raw_msg = await asyncio.wait_for(ws.recv(), timeout=5.0)
                    except asyncio.TimeoutError:
                        if batch:
                            total_inserted += flush_batch(conn, batch)
                            batch.clear()
                            last_flush = time.monotonic()
                        if time.monotonic() - last_poll >= 60.0:
                            status = poll_status_once(conn)
                            fallback_run = int(status.get("runs") or fallback_run)
                            run_windows = get_run_windows(conn)
                            last_poll = time.monotonic()
                            if status.get("finished") and not status.get("running"):
                                log.info("Feed finished; %s rows ingested", total_inserted)
                                return
                        continue

                    frame = json.loads(raw_msg)
                    positions = frame.get("positions") or {}
                    if not positions:
                        empty_frames += 1
                        continue
                    empty_frames = 0
                    for key, record in positions.items():
                        bus_id = record.get("bId")
                        if bus_id is None and str(key).isdigit():
                            bus_id = int(key)
                        dt = record.get("dt")
                        run_no = resolve_run(dt, run_windows, fallback_run)
                        batch.append((bus_id, record.get("st"), dt, record.get("lt"), record.get("ln"),
                                      record.get("sp"), record.get("ang"), run_no,
                                      json.dumps(record, ensure_ascii=False)))
                    if len(batch) >= BATCH_MAX_ROWS or time.monotonic() - last_flush >= BATCH_INTERVAL_SEC:
                        inserted = flush_batch(conn, batch)
                        total_inserted += inserted
                        batch.clear()
                        last_flush = time.monotonic()
                        if total_inserted and total_inserted % 15000 < inserted:
                            log.info("Ingested %s rows", total_inserted)
        except asyncio.CancelledError:
            if batch:
                total_inserted += flush_batch(conn, batch)
                batch.clear()
            raise
        except Exception as exc:
            # Flush before reconnecting; clear only after the transaction commits.
            if batch:
                inserted = flush_batch(conn, batch)
                total_inserted += inserted
                batch.clear()
            try:
                status = poll_status_once(conn)
                if status.get("finished") and not status.get("running"):
                    log.info("Simulator is finished after disconnect; %s rows ingested", total_inserted)
                    return
                fallback_run = int(status.get("runs") or fallback_run)
                run_windows = get_run_windows(conn)
                last_poll = time.monotonic()
            except Exception as status_error:
                log.warning("Could not check simulator status after disconnect: %s", status_error)
            log.warning("WebSocket disconnected (%s); reconnecting in %.1fs", exc, backoff)
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, 30.0)


def main() -> None:
    with psycopg.connect(DB_DSN) as conn:
        load_reference_data(conn)
        load_bus_plans(conn)
        asyncio.run(consume_stream(conn))


if __name__ == "__main__":
    main()
