SET client_encoding = 'UTF8';

CREATE SCHEMA IF NOT EXISTS raw;
CREATE SCHEMA IF NOT EXISTS ref;
CREATE SCHEMA IF NOT EXISTS silver;
CREATE SCHEMA IF NOT EXISTS dq;
CREATE SCHEMA IF NOT EXISTS mob;

CREATE TABLE IF NOT EXISTS raw.position (
    position_id bigserial PRIMARY KEY,
    b_id        bigint,
    st          bigint,
    dt          bigint,
    lt          double precision,
    ln          double precision,
    sp          real,
    ang         smallint,
    run_no      integer,
    payload     jsonb NOT NULL,
    ingested_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.sim_status (
    status_id     bigserial PRIMARY KEY,
    polled_at     timestamptz NOT NULL DEFAULT now(),
    runs          integer,
    running       boolean,
    finished      boolean,
    window_start  bigint,
    window_end    bigint,
    speed_factor  real,
    active_buses  integer,
    payload       jsonb NOT NULL
);

CREATE TABLE IF NOT EXISTS raw.load_audit (
    batch_id        bigserial PRIMARY KEY,
    batch_time      timestamptz NOT NULL DEFAULT now(),
    rows_inserted   integer NOT NULL,
    first_st        bigint,
    last_st         bigint
);

CREATE TABLE IF NOT EXISTS ref.plan (
    plan_id text PRIMARY KEY,
    owner_company_name text,
    owner_office_number text,
    plan_type_name text,
    period text,
    transport_type_name text,
    number_of_buses integer,
    allocated_haj integer,
    timing_start_at text,
    timing_start_at_hijri text,
    timing_end_at text,
    timing_end_at_hijri text,
    get_parking_name text,
    get_parking_geom geometry(Geometry, 4326),
    get_parking_utm geometry(Geometry, 32637),
    set_parking_name text,
    set_parking_geom geometry(Geometry, 4326),
    set_parking_utm geometry(Geometry, 32637),
    start_point_name text,
    start_point_geom geometry(Geometry, 4326),
    start_point_utm geometry(Geometry, 32637),
    entrance_name text,
    entrance_point_geom geometry(Geometry, 4326),
    entrance_polygon geometry(Geometry, 4326),
    entrance_utm geometry(Geometry, 32637),
    end_point_name text,
    end_geom geometry(Geometry, 4326),
    end_utm geometry(Geometry, 32637),
    path_geom geometry(Geometry, 4326),
    path_utm geometry(Geometry, 32637),
    internal_path geometry(Geometry, 4326),
    updated_at text
);

CREATE TABLE IF NOT EXISTS ref.bus (
    bus_id bigint PRIMARY KEY,
    service_company text,
    carrier_code text,
    carrier_name_en text,
    plate text,
    category text,
    seats integer
);

CREATE TABLE IF NOT EXISTS ref.bus_plan (
    bus_id bigint REFERENCES ref.bus(bus_id),
    plan_id text REFERENCES ref.plan(plan_id),
    PRIMARY KEY (bus_id, plan_id)
);
