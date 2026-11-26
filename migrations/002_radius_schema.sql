-- ==============================================================================
-- SentraACS Migration 002: Isolated FreeRADIUS Schema (radius)
-- Compatible with FreeRADIUS 3.2+ rlm_sql_postgresql & millions of requests
-- ==============================================================================

CREATE SCHEMA IF NOT EXISTS radius;

-- ------------------------------------------------------------------------------
-- NAS / MikroTik / Juniper Devices
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS radius.nas (
    id          SERIAL PRIMARY KEY,
    pop_id      UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    nasname     TEXT NOT NULL,
    shortname   TEXT NOT NULL,
    type        TEXT NOT NULL DEFAULT 'other',
    ports       INTEGER,
    secret      TEXT NOT NULL,
    server      TEXT,
    community   TEXT,
    description TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_radius_nas_nasname ON radius.nas (nasname);

CREATE TABLE IF NOT EXISTS radius.nasreload (
    nasipaddress INET PRIMARY KEY,
    reloadtime   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- User & Group Attribute Tables
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS radius.radcheck (
    id        BIGSERIAL PRIMARY KEY,
    username  TEXT NOT NULL DEFAULT '',
    attribute TEXT NOT NULL DEFAULT '',
    op        CHAR(2) NOT NULL DEFAULT '==',
    value     TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_radius_radcheck_username ON radius.radcheck (username);

CREATE TABLE IF NOT EXISTS radius.radreply (
    id        BIGSERIAL PRIMARY KEY,
    username  TEXT NOT NULL DEFAULT '',
    attribute TEXT NOT NULL DEFAULT '',
    op        CHAR(2) NOT NULL DEFAULT '=',
    value     TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_radius_radreply_username ON radius.radreply (username);

CREATE TABLE IF NOT EXISTS radius.radgroupcheck (
    id        BIGSERIAL PRIMARY KEY,
    groupname TEXT NOT NULL DEFAULT '',
    attribute TEXT NOT NULL DEFAULT '',
    op        CHAR(2) NOT NULL DEFAULT '==',
    value     TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_radius_radgroupcheck_groupname ON radius.radgroupcheck (groupname);

CREATE TABLE IF NOT EXISTS radius.radgroupreply (
    id        BIGSERIAL PRIMARY KEY,
    groupname TEXT NOT NULL DEFAULT '',
    attribute TEXT NOT NULL DEFAULT '',
    op        CHAR(2) NOT NULL DEFAULT '=',
    value     TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_radius_radgroupreply_groupname ON radius.radgroupreply (groupname);

CREATE TABLE IF NOT EXISTS radius.radusergroup (
    id        BIGSERIAL PRIMARY KEY,
    username  TEXT NOT NULL DEFAULT '',
    groupname TEXT NOT NULL DEFAULT '',
    priority  INTEGER NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_radius_radusergroup_username ON radius.radusergroup (username);

-- ------------------------------------------------------------------------------
-- RADIUS Accounting (Hot Table + Partial Indexes + BRIN + Archive Table)
-- Note: acctuniqueid stays UNIQUE for standard FreeRADIUS 3.2 ON CONFLICT compatibility.
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS radius.radacct (
    radacctid           BIGSERIAL PRIMARY KEY,
    acctsessionid       TEXT NOT NULL,
    acctuniqueid        TEXT NOT NULL UNIQUE,
    username            TEXT,
    realm               TEXT,
    nasipaddress        INET NOT NULL,
    nasportid           TEXT,
    nasporttype         TEXT,
    acctstarttime       TIMESTAMPTZ,
    acctupdatetime      TIMESTAMPTZ,
    acctstoptime        TIMESTAMPTZ,
    acctinterval        BIGINT,
    acctsessiontime     BIGINT,
    acctauthentic       TEXT,
    connectinfo_start   TEXT,
    connectinfo_stop    TEXT,
    acctinputoctets     BIGINT,
    acctoutputoctets    BIGINT,
    calledstationid     TEXT,
    callingstationid    TEXT,
    acctterminatecause  TEXT,
    servicetype         TEXT,
    framedprotocol      TEXT,
    framedipaddress     INET,
    framedipv6address   INET,
    framedipv6prefix    INET,
    framedinterfaceid   TEXT,
    delegatedipv6prefix INET,
    class               TEXT
);

CREATE INDEX IF NOT EXISTS radacct_active_session_idx
    ON radius.radacct (acctuniqueid)
    WHERE acctstoptime IS NULL;

CREATE INDEX IF NOT EXISTS radacct_active_user_idx
    ON radius.radacct (username)
    WHERE acctstoptime IS NULL;

CREATE INDEX IF NOT EXISTS radacct_start_user_idx
    ON radius.radacct (acctstarttime, username);

CREATE INDEX IF NOT EXISTS radacct_starttime_brin
    ON radius.radacct USING BRIN (acctstarttime);

CREATE INDEX IF NOT EXISTS radacct_framedip_idx
    ON radius.radacct (framedipaddress);

-- Archive table & rolling archive function to keep hot radacct lean at millions of rows
CREATE TABLE IF NOT EXISTS radius.radacct_archive (
    LIKE radius.radacct INCLUDING DEFAULTS INCLUDING INDEXES
);

CREATE OR REPLACE FUNCTION radius.archive_old_accounting(older_than INTERVAL DEFAULT INTERVAL '90 days')
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    moved_rows BIGINT;
BEGIN
    WITH moved AS (
        DELETE FROM radius.radacct
        WHERE acctstoptime IS NOT NULL
          AND acctstoptime < NOW() - older_than
        RETURNING *
    )
    INSERT INTO radius.radacct_archive
    SELECT * FROM moved
    ON CONFLICT DO NOTHING;

    GET DIAGNOSTICS moved_rows = ROW_COUNT;
    RETURN moved_rows;
END;
$$;

-- ------------------------------------------------------------------------------
-- Post-Auth Audit Log
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS radius.radpostauth (
    id               BIGSERIAL PRIMARY KEY,
    username         TEXT NOT NULL,
    pass             TEXT,
    reply            TEXT,
    calledstationid  TEXT,
    callingstationid TEXT,
    authdate         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_radius_radpostauth_username ON radius.radpostauth (username);
CREATE INDEX IF NOT EXISTS idx_radius_radpostauth_authdate_brin ON radius.radpostauth USING BRIN (authdate);

-- ------------------------------------------------------------------------------
-- Helper View for Active Sessions
-- ------------------------------------------------------------------------------
CREATE OR REPLACE VIEW radius.v_active_sessions AS
SELECT
    radacctid,
    acctsessionid,
    acctuniqueid,
    username,
    nasipaddress,
    nasportid,
    acctstarttime,
    acctupdatetime,
    acctsessiontime,
    acctinputoctets,
    acctoutputoctets,
    callingstationid,
    calledstationid,
    framedipaddress,
    servicetype,
    framedprotocol
FROM radius.radacct
WHERE acctstoptime IS NULL;

INSERT INTO public.schema_migrations (version)
VALUES ('002_radius_schema')
ON CONFLICT (version) DO NOTHING;
