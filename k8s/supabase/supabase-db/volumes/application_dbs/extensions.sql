-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;



-- Enable all useful extensions for Supabase initialization
-- This file should be mounted in docker-compose.yml as a migration script

-- All extensions in a transaction for atomicity
BEGIN;

-- Set search_path to ensure extensions are created in the correct schema
SET LOCAL search_path = extensions;


-- Data Types & Full-Text Search
CREATE EXTENSION IF NOT EXISTS ltree;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS unaccent;
CREATE EXTENSION IF NOT EXISTS dict_int;
CREATE EXTENSION IF NOT EXISTS dict_xsyn;
CREATE EXTENSION IF NOT EXISTS pgroonga;

-- Monitoring & Performance
-- Note: hypopg must be created before index_advisor (index_advisor depends on hypopg)
CREATE EXTENSION IF NOT EXISTS hypopg;
CREATE EXTENSION IF NOT EXISTS index_advisor;
CREATE EXTENSION IF NOT EXISTS pg_stat_monitor;

-- Scheduling & Jobs
CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE EXTENSION IF NOT EXISTS pgmq;

-- TimescaleDB requires special handling - it has license restrictions and may fail
-- Note: TimescaleDB may fail due to license restrictions (Apache license has limitations)
-- Create it outside the transaction to avoid search_path issues
DO $$
BEGIN
    -- Ensure extensions schema exists
    IF NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'extensions') THEN
        CREATE SCHEMA extensions;
    END IF;
    
    -- Set search_path for this DO block
    PERFORM set_config('search_path', 'extensions', false);
    
    IF EXISTS (SELECT 1 FROM pg_available_extensions WHERE name = 'timescaledb') THEN
        BEGIN
            CREATE EXTENSION IF NOT EXISTS timescaledb SCHEMA extensions;
        EXCEPTION 
            WHEN OTHERS THEN
                -- TimescaleDB may fail due to license restrictions or other issues
                -- Log the error but continue - this is non-critical
                RAISE NOTICE 'Skipping timescaledb extension: %', SQLERRM;
        END;
    END IF;
END $$;

-- Arrays & Utilities
CREATE EXTENSION IF NOT EXISTS intarray;

-- Real-time & Notifications
CREATE EXTENSION IF NOT EXISTS tcn;

-- Reports & Data Import
CREATE EXTENSION IF NOT EXISTS tablefunc;
CREATE EXTENSION IF NOT EXISTS file_fdw;

-- Advanced Indexes
CREATE EXTENSION IF NOT EXISTS btree_gin;
CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE EXTENSION IF NOT EXISTS rum;

-- Security & Audit
CREATE EXTENSION IF NOT EXISTS pgaudit;

-- ID Obfuscation
CREATE EXTENSION IF NOT EXISTS pg_hashids;

-- Note: The following extensions are already enabled by Supabase by default:
-- pg_graphql, pg_net, pg_stat_statements, pgcrypto, pgjwt, 
-- plpgsql, supabase_vault, uuid-ossp, wrappers

COMMIT;
