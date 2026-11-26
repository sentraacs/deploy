#!/usr/bin/env bash
set -euo pipefail

RADIUS_USER="${RADIUS_DB_USER:-freeradius}"
RADIUS_PASS="${RADIUS_DB_PASSWORD:-sentraacs_rad_pass}"

echo "[SentraACS PG Init] Applying 001_init.sql..."
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f /migrations/001_init.sql

echo "[SentraACS PG Init] Applying 002_radius_schema.sql..."
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f /migrations/002_radius_schema.sql

echo "[SentraACS PG Init] Provisioning least-privilege role '$RADIUS_USER' for schema 'radius'..."
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<EOSQL
DO \$\$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${RADIUS_USER}') THEN
        EXECUTE format('CREATE ROLE %I WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', '${RADIUS_USER}', '${RADIUS_PASS}');
    ELSE
        EXECUTE format('ALTER ROLE %I WITH LOGIN PASSWORD %L', '${RADIUS_USER}', '${RADIUS_PASS}');
    END IF;
END
\$\$;

REVOKE ALL ON SCHEMA public FROM "${RADIUS_USER}";
GRANT USAGE ON SCHEMA radius TO "${RADIUS_USER}";
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA radius TO "${RADIUS_USER}";
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA radius TO "${RADIUS_USER}";
ALTER DEFAULT PRIVILEGES IN SCHEMA radius GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "${RADIUS_USER}";
ALTER DEFAULT PRIVILEGES IN SCHEMA radius GRANT USAGE, SELECT ON SEQUENCES TO "${RADIUS_USER}";
ALTER ROLE "${RADIUS_USER}" SET search_path TO radius;
EOSQL

echo "[SentraACS PG Init] Database initialization completed."
