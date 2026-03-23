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

GRANT ALL ON SCHEMA auth TO supabase_auth_admin;
GRANT ALL ON ALL TABLES IN SCHEMA auth TO supabase_auth_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA auth TO supabase_auth_admin;
