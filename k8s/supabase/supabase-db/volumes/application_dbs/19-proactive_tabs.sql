-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- PROACTIVE TABS -- canonical, user-scoped attention objects.
-- Depends: 01-profiles.sql and 13-meridian.sql. Safe to re-run on every sync.
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TABLE IF NOT EXISTS public.proactive_preferences (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  enabled boolean NOT NULL DEFAULT false,
  quiet_hours jsonb NOT NULL DEFAULT '{}'::jsonb,
  category_mutes jsonb NOT NULL DEFAULT '{}'::jsonb,
  max_surfaced_tabs integer NOT NULL DEFAULT 3 CHECK (max_surfaced_tabs BETWEEN 1 AND 20),
  new_project_allowed boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(quiet_hours) = 'object'),
  CHECK (jsonb_typeof(category_mutes) = 'object')
);

CREATE TABLE IF NOT EXISTS public.proactive_tabs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  origin_project_id uuid,
  linked_project_ids uuid[] NOT NULL DEFAULT '{}'::uuid[],
  kind text NOT NULL CHECK (kind IN ('explicit_monitor','recurring_work','artifact_readiness','structured_finding')),
  hypothesis text NOT NULL CHECK (char_length(hypothesis) BETWEEN 1 AND 4000),
  status text NOT NULL DEFAULT 'watching' CHECK (status IN ('watching','ready','surfaced','deferred','accepted','resolved','retired','muted')),
  recommended_target text NOT NULL DEFAULT 'user_choice' CHECK (recommended_target IN ('existing_project','new_project','user_choice')),
  target_project_id uuid,
  recommended_action text,
  watch_conditions jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_strength text NOT NULL DEFAULT 'tentative' CHECK (evidence_strength IN ('tentative','corroborated','strong')),
  attention_level text NOT NULL DEFAULT 'normal' CHECK (attention_level IN ('low','normal','high','urgent')),
  surface_policy text NOT NULL DEFAULT 'watch_quietly' CHECK (surface_policy IN ('watch_quietly','surface_when_relevant','eligible_to_surface')),
  dedupe_key text NOT NULL,
  next_evaluation_at timestamptz,
  expires_at timestamptz,
  surface_count integer NOT NULL DEFAULT 0 CHECK (surface_count >= 0),
  last_surfaced_at timestamptz,
  deleted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  CHECK (jsonb_typeof(watch_conditions) = 'object')
);
CREATE UNIQUE INDEX IF NOT EXISTS proactive_tabs_active_dedupe_idx ON public.proactive_tabs (user_id, dedupe_key) WHERE deleted_at IS NULL AND status <> 'retired';
CREATE INDEX IF NOT EXISTS proactive_tabs_user_status_idx ON public.proactive_tabs (user_id, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS proactive_tabs_due_idx ON public.proactive_tabs (next_evaluation_at) WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS public.proactive_tab_evidence (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tab_id uuid NOT NULL REFERENCES public.proactive_tabs(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  project_id uuid,
  evidence_kind text NOT NULL,
  evidence_id text NOT NULL,
  source_ref jsonb NOT NULL DEFAULT '{}'::jsonb,
  relationship text NOT NULL DEFAULT 'supports' CHECK (relationship IN ('supports','weakens','supersedes','outcome')),
  relevance_score numeric(5,4),
  captured_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  CHECK (jsonb_typeof(source_ref) = 'object'),
  CHECK (jsonb_typeof(metadata) = 'object'),
  UNIQUE (tab_id, evidence_kind, evidence_id)
);

CREATE TABLE IF NOT EXISTS public.proactive_tab_feedback (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tab_id uuid NOT NULL REFERENCES public.proactive_tabs(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (event_type IN ('accepted','completed','edited','deferred','dismissed','muted','ignored','expired')),
  target_project_id uuid,
  reason text,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(metadata) = 'object')
);

CREATE TABLE IF NOT EXISTS public.proactive_user_memory (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  attention_summary text NOT NULL DEFAULT '',
  active_tab_summary text NOT NULL DEFAULT '',
  preference_summary text NOT NULL DEFAULT '',
  recent_outcome_summary text NOT NULL DEFAULT '',
  revision integer NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- The single proactive agent handles one durable signal at a time.
CREATE TABLE IF NOT EXISTS public.proactive_signal_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  project_id uuid,
  signal_type text NOT NULL,
  source_event_id text,
  source_refs jsonb NOT NULL DEFAULT '[]'::jsonb,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  idempotency_key text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued','processing','completed','failed')),
  attempts integer NOT NULL DEFAULT 0,
  available_at timestamptz NOT NULL DEFAULT now(),
  last_error text,
  proposal jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  CHECK (jsonb_typeof(source_refs) = 'array'),
  CHECK (jsonb_typeof(payload) = 'object'),
  CHECK (proposal IS NULL OR jsonb_typeof(proposal) = 'object'),
  UNIQUE (user_id, signal_type, idempotency_key)
);
CREATE INDEX IF NOT EXISTS proactive_signal_queue_idx ON public.proactive_signal_outbox (available_at, created_at) WHERE status = 'queued';

DO $$
DECLARE table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'proactive_preferences', 'proactive_tabs', 'proactive_tab_evidence',
    'proactive_tab_feedback', 'proactive_user_memory', 'proactive_signal_outbox'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', table_name);
    EXECUTE format('DROP POLICY IF EXISTS proactive_owner_all ON public.%I', table_name);
    EXECUTE format('CREATE POLICY proactive_owner_all ON public.%I FOR ALL USING ((select public.get_user_id()) = user_id) WITH CHECK ((select public.get_user_id()) = user_id)', table_name);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.proactive_enqueue_signal(p_signal jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_row public.proactive_signal_outbox;
BEGIN
  INSERT INTO public.proactive_signal_outbox (
    user_id, tenant_id, project_id, signal_type, source_event_id,
    source_refs, payload, idempotency_key
  ) VALUES (
    (p_signal->>'user_id')::uuid, NULLIF(p_signal->>'tenant_id','')::uuid,
    NULLIF(p_signal->>'project_id','')::uuid, p_signal->>'signal_type',
    p_signal->>'source_event_id', COALESCE(p_signal->'source_refs','[]'::jsonb),
    COALESCE(p_signal->'payload','{}'::jsonb), p_signal->>'idempotency_key'
  ) ON CONFLICT (user_id, signal_type, idempotency_key) DO UPDATE
  SET available_at = LEAST(public.proactive_signal_outbox.available_at, now())
  RETURNING * INTO v_row;
  RETURN to_jsonb(v_row);
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_take_next_signal()
RETURNS SETOF public.proactive_signal_outbox LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN QUERY
  WITH next_signal AS (
    SELECT id FROM public.proactive_signal_outbox
    WHERE status = 'queued' AND available_at <= now()
    ORDER BY available_at, created_at
    FOR UPDATE SKIP LOCKED
    LIMIT 1
  )
  UPDATE public.proactive_signal_outbox signal
  SET status = 'processing', attempts = signal.attempts + 1
  FROM next_signal
  WHERE signal.id = next_signal.id
  RETURNING signal.*;
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_requeue_processing_signals()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_count integer;
BEGIN
  UPDATE public.proactive_signal_outbox SET status = 'queued'
  WHERE status = 'processing';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_complete_signal(p_signal_id uuid, p_proposal jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_row public.proactive_signal_outbox;
BEGIN
  UPDATE public.proactive_signal_outbox
  SET status = 'completed', proposal = p_proposal, processed_at = now()
  WHERE id = p_signal_id AND status = 'processing'
  RETURNING * INTO v_row;
  IF NOT FOUND THEN RAISE EXCEPTION 'processing signal not found'; END IF;
  RETURN to_jsonb(v_row);
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_fail_signal(p_signal_id uuid, p_error text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_row public.proactive_signal_outbox;
BEGIN
  UPDATE public.proactive_signal_outbox
  SET status = 'failed', last_error = p_error
  WHERE id = p_signal_id AND status = 'processing'
  RETURNING * INTO v_row;
  IF NOT FOUND THEN RAISE EXCEPTION 'processing signal not found'; END IF;
  RETURN to_jsonb(v_row);
END;
$$;

REVOKE ALL ON FUNCTION public.proactive_enqueue_signal(jsonb), public.proactive_take_next_signal(), public.proactive_requeue_processing_signals(), public.proactive_complete_signal(uuid, jsonb), public.proactive_fail_signal(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.proactive_enqueue_signal(jsonb), public.proactive_take_next_signal(), public.proactive_requeue_processing_signals(), public.proactive_complete_signal(uuid, jsonb), public.proactive_fail_signal(uuid, text) TO service_role;