SET client_encoding = 'UTF8';

CREATE SCHEMA IF NOT EXISTS mob;

-- 1. Normalized 3NF Reference Schema
CREATE TABLE IF NOT EXISTS ref.company (
    company_id serial PRIMARY KEY,
    company_name text UNIQUE NOT NULL
);

CREATE TABLE IF NOT EXISTS ref.office (
    office_id serial PRIMARY KEY,
    company_id integer NOT NULL REFERENCES ref.company(company_id),
    office_number text NOT NULL,
    UNIQUE (company_id, office_number)
);

CREATE TABLE IF NOT EXISTS ref.plan_type (
    plan_type_id serial PRIMARY KEY,
    plan_type_name text UNIQUE NOT NULL
);

CREATE TABLE IF NOT EXISTS ref.transport_type (
    transport_type_id serial PRIMARY KEY,
    transport_type_name text UNIQUE NOT NULL
);

CREATE TABLE IF NOT EXISTS ref.carrier (
    carrier_code text PRIMARY KEY,
    carrier_name_en text NOT NULL
);

-- Deduplicated zones (parking, pickup, entrance, drop-off)
CREATE TABLE IF NOT EXISTS ref.zone (
    zone_id serial PRIMARY KEY,
    zone_name text,
    geom_wgs84 geometry(Geometry, 4326) NOT NULL,
    geom_utm geometry(Geometry, 32637) NOT NULL,
    geom_hash text UNIQUE NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_ref_zone_utm ON ref.zone USING gist (geom_utm);

CREATE TABLE IF NOT EXISTS ref.plan_3nf (
    plan_id text PRIMARY KEY,
    office_id integer NOT NULL REFERENCES ref.office(office_id),
    plan_type_id integer NOT NULL REFERENCES ref.plan_type(plan_type_id),
    transport_type_id integer NOT NULL REFERENCES ref.transport_type(transport_type_id),
    period text,
    number_of_buses integer CHECK (number_of_buses >= 0),
    allocated_haj integer CHECK (allocated_haj >= 0),
    path_geom geometry(Geometry, 4326),
    path_utm geometry(Geometry, 32637)
);

CREATE TABLE IF NOT EXISTS ref.plan_zone (
    plan_id text NOT NULL REFERENCES ref.plan_3nf(plan_id),
    zone_id integer NOT NULL REFERENCES ref.zone(zone_id),
    role text NOT NULL CHECK (role IN ('get_parking', 'set_parking', 'pickup', 'entrance', 'dropoff')),
    PRIMARY KEY (plan_id, role)
);

CREATE TABLE IF NOT EXISTS ref.bus_3nf (
    bus_id bigint PRIMARY KEY,
    company_id integer REFERENCES ref.company(company_id),
    carrier_code text REFERENCES ref.carrier(carrier_code),
    plate text NOT NULL,
    category text,
    seats integer CHECK (seats > 0)
);

-- 2. Silver & Data Quality Tables
CREATE TABLE IF NOT EXISTS silver.position (
    position_id bigint PRIMARY KEY,
    b_id bigint NOT NULL REFERENCES ref.bus_3nf(bus_id),
    run_no integer NOT NULL,
    st_ts timestamptz NOT NULL,
    dt_ts timestamptz NOT NULL,
    sim_ts timestamptz NOT NULL,
    geom geometry(Point, 4326) NOT NULL,
    sp real NOT NULL CHECK (sp >= 0 AND sp <= 160),
    ang smallint CHECK (ang >= 0 AND ang <= 359),
    UNIQUE (b_id, run_no, sim_ts)
);

CREATE TABLE IF NOT EXISTS dq.rejected_position (
    position_id bigint PRIMARY KEY,
    b_id bigint,
    run_no integer,
    st bigint,
    dt bigint,
    reason text NOT NULL,
    rejected_at timestamptz NOT NULL DEFAULT now()
);
