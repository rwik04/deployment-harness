-- NOTE: change to your own passwords for production environments
\set pgpass `echo "$POSTGRES_PASSWORD"`

ALTER USER authenticator WITH PASSWORD :'pgpass';
ALTER USER pgbouncer WITH PASSWORD :'pgpass';
ALTER USER supabase_auth_admin WITH PASSWORD :'pgpass';
ALTER USER supabase_functions_admin WITH PASSWORD :'pgpass';
ALTER USER supabase_storage_admin WITH PASSWORD :'pgpass';

-- Fix auth schema ownership: the supabase/postgres image creates auth tables
-- as the postgres user, but GoTrue (supabase_auth_admin) needs to own them
-- to run migrations and serve requests.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'auth') THEN
    EXECUTE (
      SELECT string_agg(
        format('ALTER TABLE auth.%I OWNER TO supabase_auth_admin', tablename), '; '
      )
      FROM pg_tables
      WHERE schemaname = 'auth' AND tableowner <> 'supabase_auth_admin'
    );
  END IF;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'auth') THEN
    EXECUTE (
      SELECT coalesce(string_agg(
        format('ALTER SEQUENCE auth.%I OWNER TO supabase_auth_admin', sequencename), '; '
      ), 'SELECT 1')
      FROM pg_sequences
      WHERE schemaname = 'auth' AND sequenceowner <> 'supabase_auth_admin'
    );
  END IF;
END $$;

-- Transfer ownership of all functions in the auth schema to supabase_auth_admin.
-- The supabase/postgres image creates auth.uid(), auth.role(), auth.email(), auth.jwt()
-- as the postgres user, but GoTrue needs to own them to run CREATE OR REPLACE during migrations.
DO $$
DECLARE
  _rec RECORD;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'auth') THEN
    FOR _rec IN
      SELECT p.oid::regprocedure AS func_signature
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_roles r ON r.oid = p.proowner
      WHERE n.nspname = 'auth'
        AND r.rolname <> 'supabase_auth_admin'
    LOOP
      EXECUTE format('ALTER FUNCTION %s OWNER TO supabase_auth_admin', _rec.func_signature);
    END LOOP;
  END IF;
END $$;

ALTER SCHEMA auth OWNER TO supabase_auth_admin;

GRANT ALL ON SCHEMA auth TO supabase_auth_admin;
GRANT ALL ON ALL TABLES IN SCHEMA auth TO supabase_auth_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA auth TO supabase_auth_admin;
GRANT ALL ON ALL FUNCTIONS IN SCHEMA auth TO supabase_auth_admin;

-- supabase_storage_admin needs to SET ROLE to these roles for RLS context
GRANT anon TO supabase_storage_admin;
GRANT authenticated TO supabase_storage_admin;
GRANT service_role TO supabase_storage_admin;

-- supabase_auth_admin needs the same role memberships
GRANT anon TO supabase_auth_admin;
GRANT authenticated TO supabase_auth_admin;
GRANT service_role TO supabase_auth_admin;
