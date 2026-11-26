-- ==============================================================================
-- SentraACS Migration 001: Core Schema (public)
-- PostgreSQL 16+
-- ==============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS public.schema_migrations (
    version    TEXT PRIMARY KEY,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 1. POP / Service Wilayah
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.pops (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    code        TEXT NOT NULL UNIQUE,
    name        TEXT NOT NULL,
    slug        TEXT NOT NULL UNIQUE,
    city        TEXT NOT NULL DEFAULT '',
    default_lat DOUBLE PRECISION NOT NULL DEFAULT -6.2088,
    default_lng DOUBLE PRECISION NOT NULL DEFAULT 106.8456,
    timezone    TEXT NOT NULL DEFAULT 'Asia/Jakarta',
    is_active   BOOLEAN NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.pops (id, code, name, slug, city, default_lat, default_lng, timezone, is_active)
VALUES (
    '00000000-0000-0000-0000-000000000001',
    'PUSAT',
    'Kantor Pusat',
    'pusat',
    'Jakarta',
    -6.2088,
    106.8456,
    'Asia/Jakarta',
    TRUE
)
ON CONFLICT (code) DO NOTHING;

-- ------------------------------------------------------------------------------
-- 2. Users & RBAC
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.users (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    pop_id        UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    name          TEXT NOT NULL,
    email         TEXT NOT NULL UNIQUE,
    phone         TEXT NOT NULL DEFAULT '',
    password_hash TEXT NOT NULL,
    role          TEXT NOT NULL CHECK (
        role IN ('superadmin', 'admin', 'manager', 'finance', 'support', 'technician', 'monitor')
    ),
    theme_prefs   JSONB NOT NULL DEFAULT '{"preset":"sentra-clean","mode":"light","sidebar":"light","density":"comfortable","accent":"#2563eb"}'::jsonb,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    last_login_at TIMESTAMPTZ,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_users_pop_role ON public.users (pop_id, role);

-- ------------------------------------------------------------------------------
-- 3. Refresh Tokens (JWT Sessions for Web & Flutter APK)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.refresh_tokens (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    token_hash  TEXT NOT NULL UNIQUE,
    device_name TEXT NOT NULL DEFAULT '',
    user_agent  TEXT NOT NULL DEFAULT '',
    ip_address  TEXT NOT NULL DEFAULT '',
    expires_at  TIMESTAMPTZ NOT NULL,
    revoked_at  TIMESTAMPTZ,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user_id ON public.refresh_tokens (user_id);
CREATE INDEX IF NOT EXISTS idx_refresh_tokens_expires ON public.refresh_tokens (expires_at);

-- ------------------------------------------------------------------------------
-- 4. API Keys (Third-Party Integrations)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.api_keys (
    id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name               TEXT NOT NULL,
    pop_id             UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    key_prefix         TEXT NOT NULL,
    key_hash           TEXT NOT NULL UNIQUE,
    secret_hash        TEXT NOT NULL,
    scopes             JSONB NOT NULL DEFAULT '[]'::jsonb,
    rate_limit_per_min INTEGER NOT NULL DEFAULT 60 CHECK (rate_limit_per_min > 0),
    is_active          BOOLEAN NOT NULL DEFAULT TRUE,
    last_used_at       TIMESTAMPTZ,
    expires_at         TIMESTAMPTZ,
    created_by         UUID REFERENCES public.users(id) ON DELETE SET NULL,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_api_keys_pop ON public.api_keys (pop_id, is_active);

-- ------------------------------------------------------------------------------
-- 5. Audit Logs
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.audit_logs (
    id              BIGSERIAL PRIMARY KEY,
    actor_user_id   UUID REFERENCES public.users(id) ON DELETE SET NULL,
    impersonated_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
    module          TEXT NOT NULL,
    action          TEXT NOT NULL,
    target_id       TEXT NOT NULL DEFAULT '',
    detail          JSONB NOT NULL DEFAULT '{}'::jsonb,
    ip_address      TEXT NOT NULL DEFAULT '',
    status          TEXT NOT NULL DEFAULT 'success',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON public.audit_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_module_action ON public.audit_logs (module, action);
CREATE INDEX IF NOT EXISTS idx_audit_logs_actor ON public.audit_logs (actor_user_id);

-- ------------------------------------------------------------------------------
-- 6. ACS Servers Registry
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.acs_servers (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    pop_id              UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    name                TEXT NOT NULL,
    nbi_url             TEXT NOT NULL UNIQUE,
    cwmp_url            TEXT NOT NULL DEFAULT '',
    fs_url              TEXT NOT NULL DEFAULT '',
    auth_mode           TEXT NOT NULL DEFAULT 'none' CHECK (auth_mode IN ('none', 'basic', 'apikey', 'bearer')),
    auth_username       TEXT NOT NULL DEFAULT '',
    auth_credential_enc TEXT NOT NULL DEFAULT '',
    is_default          BOOLEAN NOT NULL DEFAULT FALSE,
    bootstrapped_at     TIMESTAMPTZ,
    last_sync_at        TIMESTAMPTZ,
    last_error          TEXT NOT NULL DEFAULT '',
    status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'error')),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.acs_servers (id, pop_id, name, nbi_url, cwmp_url, fs_url, auth_mode, is_default, status)
VALUES (
    '00000000-0000-0000-0000-000000000010',
    '00000000-0000-0000-0000-000000000001',
    'GenieACS Local',
    'http://genieacs-nbi:7557',
    'http://127.0.0.1:7547',
    'http://127.0.0.1:7567',
    'none',
    TRUE,
    'active'
)
ON CONFLICT (nbi_url) DO NOTHING;

-- ------------------------------------------------------------------------------
-- 7. ONT Device Cache (Fast Query & APK-Compatible Summary)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.device_cache (
    device_id            TEXT PRIMARY KEY,
    acs_server_id        UUID NOT NULL REFERENCES public.acs_servers(id) ON DELETE CASCADE,
    serial_number        TEXT NOT NULL DEFAULT '',
    oui                  TEXT NOT NULL DEFAULT '',
    manufacturer         TEXT NOT NULL DEFAULT '',
    product_class        TEXT NOT NULL DEFAULT '',
    pppoe_username       TEXT NOT NULL DEFAULT '',
    customer_name        TEXT,
    ssid                 TEXT NOT NULL DEFAULT '',
    rx_power             DOUBLE PRECISION,
    tx_power             DOUBLE PRECISION,
    temperature          DOUBLE PRECISION,
    wan_ip               TEXT,
    ip_tr069             TEXT,
    pon_mode             TEXT,
    active_clients_count INTEGER NOT NULL DEFAULT 0,
    is_online            BOOLEAN NOT NULL DEFAULT FALSE,
    tags                 JSONB NOT NULL DEFAULT '[]'::jsonb,
    raw_summary          JSONB NOT NULL DEFAULT '{}'::jsonb,
    last_inform_at       TIMESTAMPTZ,
    synced_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_device_cache_server ON public.device_cache (acs_server_id);
CREATE INDEX IF NOT EXISTS idx_device_cache_serial ON public.device_cache (serial_number);
CREATE INDEX IF NOT EXISTS idx_device_cache_pppoe ON public.device_cache (pppoe_username);
CREATE INDEX IF NOT EXISTS idx_device_cache_online ON public.device_cache (is_online);
CREATE INDEX IF NOT EXISTS idx_device_cache_rx ON public.device_cache (rx_power);

-- ------------------------------------------------------------------------------
-- 8. FTTH GIS Infrastructure (OLT -> ODC -> ODP -> ONT Pins)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.network_olts (
    id              TEXT PRIMARY KEY,
    pop_id          UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    code            TEXT NOT NULL DEFAULT '',
    name            TEXT NOT NULL,
    vendor          TEXT NOT NULL DEFAULT '',
    model           TEXT NOT NULL DEFAULT '',
    host_ip         TEXT NOT NULL DEFAULT '',
    lat             DOUBLE PRECISION NOT NULL,
    lng             DOUBLE PRECISION NOT NULL,
    total_pon_ports INTEGER NOT NULL DEFAULT 8,
    notes           TEXT,
    status          TEXT NOT NULL DEFAULT 'active',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.network_odcs (
    id          TEXT PRIMARY KEY,
    pop_id      UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    olt_id      TEXT REFERENCES public.network_olts(id) ON DELETE SET NULL,
    code        TEXT NOT NULL DEFAULT '',
    name        TEXT NOT NULL,
    lat         DOUBLE PRECISION NOT NULL,
    lng         DOUBLE PRECISION NOT NULL,
    total_ports INTEGER NOT NULL DEFAULT 48,
    waypoints   JSONB NOT NULL DEFAULT '[]'::jsonb,
    notes       TEXT,
    status      TEXT NOT NULL DEFAULT 'active',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.network_odps (
    id          TEXT PRIMARY KEY,
    pop_id      UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    odc_id      TEXT REFERENCES public.network_odcs(id) ON DELETE SET NULL,
    code        TEXT NOT NULL DEFAULT '',
    name        TEXT NOT NULL,
    lat         DOUBLE PRECISION NOT NULL,
    lng         DOUBLE PRECISION NOT NULL,
    total_ports INTEGER NOT NULL DEFAULT 8,
    waypoints   JSONB NOT NULL DEFAULT '[]'::jsonb,
    notes       TEXT,
    status      TEXT NOT NULL DEFAULT 'active',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.network_client_pins (
    device_id      TEXT PRIMARY KEY,
    pop_id         UUID REFERENCES public.pops(id) ON DELETE SET NULL,
    odp_id         TEXT REFERENCES public.network_odps(id) ON DELETE SET NULL,
    odp_name       TEXT,
    lat            DOUBLE PRECISION NOT NULL,
    lng            DOUBLE PRECISION NOT NULL,
    dropcore_route JSONB NOT NULL DEFAULT '[]'::jsonb,
    updated_by     UUID REFERENCES public.users(id) ON DELETE SET NULL,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_network_odcs_olt ON public.network_odcs (olt_id);
CREATE INDEX IF NOT EXISTS idx_network_odps_odc ON public.network_odps (odc_id);
CREATE INDEX IF NOT EXISTS idx_network_client_pins_odp ON public.network_client_pins (odp_id);

-- ------------------------------------------------------------------------------
-- 9. Backup & Restore History
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.backup_history (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    filename         TEXT NOT NULL UNIQUE,
    backup_type      TEXT NOT NULL CHECK (backup_type IN ('manual', 'scheduled', 'pre_update', 'uploaded')),
    includes_postgres BOOLEAN NOT NULL DEFAULT TRUE,
    includes_mongo   BOOLEAN NOT NULL DEFAULT TRUE,
    size_bytes       BIGINT NOT NULL DEFAULT 0,
    sha256           TEXT NOT NULL DEFAULT '',
    status           TEXT NOT NULL DEFAULT 'completed' CHECK (status IN ('running', 'completed', 'failed')),
    error_message    TEXT NOT NULL DEFAULT '',
    created_by       UUID REFERENCES public.users(id) ON DELETE SET NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 10. System Settings (Branding, Theme, Map, Backup Schedule, Overview Layout)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.system_settings (
    key        TEXT PRIMARY KEY,
    value      JSONB NOT NULL,
    updated_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.system_settings (key, value) VALUES
('branding', '{"app_name":"SentraACS","company_name":"SentraACS ISP","tagline":"Unified ACS, Network GIS & Billing Platform","logo_url":""}'::jsonb),
('default_theme', '{"preset":"sentra-clean","mode":"light","sidebar":"light","density":"comfortable","accent":"#2563eb","locked":false}'::jsonb),
('map_config', '{"default_provider":"osm","google_maps_api_key":"","default_lat":-6.2088,"default_lng":106.8456,"default_zoom":13}'::jsonb),
('backup_schedule', '{"enabled":true,"cron":"0 3 * * *","retention_count":7}'::jsonb),
('overview_layout', '{"chartOrder":[],"hiddenCharts":[],"chartStyle":"bar","cardStyles":{}}'::jsonb)
ON CONFLICT (key) DO NOTHING;

-- ------------------------------------------------------------------------------
-- 11. License State (Foundation for 30-Day Hard-Lock & Module Entitlements)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.license_state (
    id                  INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    license_key_enc     TEXT NOT NULL DEFAULT '',
    tenant_id           TEXT NOT NULL DEFAULT 'local-dev',
    machine_fingerprint TEXT NOT NULL DEFAULT '',
    plan                TEXT NOT NULL DEFAULT 'dev-trial',
    modules             JSONB NOT NULL DEFAULT '["acs","netmap","backup","apikeys","radius"]'::jsonb,
    limits              JSONB NOT NULL DEFAULT '{"max_ont":10000,"max_nas":100}'::jsonb,
    status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'grace', 'suspended', 'expired')),
    expires_at          TIMESTAMPTZ,
    grace_until         TIMESTAMPTZ,
    last_verified_at    TIMESTAMPTZ,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.license_state (id, tenant_id, plan, status)
VALUES (1, 'local-dev', 'dev-trial', 'active')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.schema_migrations (version)
VALUES ('001_init')
ON CONFLICT (version) DO NOTHING;
