BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TABLE IF NOT EXISTS clario_chats (
  chat_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title text NOT NULL,
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_clario_chats_user_id
  ON clario_chats(user_id);

CREATE INDEX IF NOT EXISTS idx_clario_chats_updated_at
  ON clario_chats(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_clario_chats_user_updated
  ON clario_chats(user_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS clario_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id uuid NOT NULL REFERENCES clario_chats(chat_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id text NOT NULL UNIQUE,
  title text,
  query text NOT NULL,
  source_file_name text,
  source_file_type text,
  source_file_size bigint,
  ocr_mode text DEFAULT 'ocr',
  request_id text,
  status text DEFAULT 'running',
  raw_text text,
  overlay_image_base64 text,
  boxes jsonb,
  extracted_fields jsonb,
  result_json jsonb,
  processing_time_ms int,
  num_pages int,
  error_message text,
  created_at timestamptz DEFAULT now(),
  finished_at timestamptz,
  CONSTRAINT clario_conversation_status_check
    CHECK (status IN ('running', 'completed', 'failed', 'cancelled'))
);

CREATE INDEX IF NOT EXISTS idx_clario_conversations_chat_id
  ON clario_conversations(chat_id);

CREATE INDEX IF NOT EXISTS idx_clario_conversations_user_id
  ON clario_conversations(user_id);

CREATE INDEX IF NOT EXISTS idx_clario_conversations_chat_created
  ON clario_conversations(chat_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_clario_conversations_request_id
  ON clario_conversations(request_id);

ALTER TABLE clario_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE clario_conversations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Clario chats select policy" ON clario_chats;
CREATE POLICY "Clario chats select policy"
  ON clario_chats FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario chats insert policy" ON clario_chats;
CREATE POLICY "Clario chats insert policy"
  ON clario_chats FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario chats update policy" ON clario_chats;
CREATE POLICY "Clario chats update policy"
  ON clario_chats FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario chats delete policy" ON clario_chats;
CREATE POLICY "Clario chats delete policy"
  ON clario_chats FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario conversations select policy" ON clario_conversations;
CREATE POLICY "Clario conversations select policy"
  ON clario_conversations FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario conversations insert policy" ON clario_conversations;
CREATE POLICY "Clario conversations insert policy"
  ON clario_conversations FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario conversations update policy" ON clario_conversations;
CREATE POLICY "Clario conversations update policy"
  ON clario_conversations FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Clario conversations delete policy" ON clario_conversations;
CREATE POLICY "Clario conversations delete policy"
  ON clario_conversations FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

CREATE OR REPLACE FUNCTION update_clario_chat_timestamp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS clario_chats_updated_at ON clario_chats;
CREATE TRIGGER clario_chats_updated_at
BEFORE UPDATE ON clario_chats
FOR EACH ROW
EXECUTE FUNCTION update_clario_chat_timestamp();

CREATE OR REPLACE FUNCTION sync_clario_conversation_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM clario_chats
    WHERE chat_id = NEW.chat_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_clario_conversation_user_id_trigger ON clario_conversations;
CREATE TRIGGER sync_clario_conversation_user_id_trigger
BEFORE INSERT OR UPDATE OF chat_id ON clario_conversations
FOR EACH ROW
EXECUTE FUNCTION sync_clario_conversation_user_id();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN;
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.clario_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_clario_chats_workspace_project_id
  ON public.clario_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.clario_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_clario_chats_project_id
  ON public.clario_chats (project_id);
COMMIT;
