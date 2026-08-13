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

-- Raw signals are persisted immediately, then grouped into deterministic batches.
CREATE TABLE IF NOT EXISTS public.proactive_signal_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  project_id uuid,
  category text NOT NULL,
  status text NOT NULL DEFAULT 'collecting' CHECK (status IN ('collecting','ready','processing','completed','failed')),
  signal_count integer NOT NULL DEFAULT 0 CHECK (signal_count BETWEEN 0 AND 25),
  first_signal_at timestamptz NOT NULL DEFAULT now(),
  latest_signal_at timestamptz NOT NULL DEFAULT now(),
  ready_at timestamptz NOT NULL,
  attempts integer NOT NULL DEFAULT 0,
  proposal jsonb,
  last_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  CHECK (proposal IS NULL OR jsonb_typeof(proposal) = 'object')
);
CREATE UNIQUE INDEX IF NOT EXISTS proactive_open_signal_batch_idx
  ON public.proactive_signal_batches (user_id, COALESCE(project_id, '00000000-0000-0000-0000-000000000000'::uuid), category)
  WHERE status = 'collecting';
CREATE INDEX IF NOT EXISTS proactive_ready_signal_batch_idx
  ON public.proactive_signal_batches (ready_at, first_signal_at)
  WHERE status IN ('collecting', 'ready');

CREATE TABLE IF NOT EXISTS public.proactive_signal_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_id uuid NOT NULL REFERENCES public.proactive_signal_batches(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  project_id uuid,
  signal_type text NOT NULL,
  source_event_id text,
  source_refs jsonb NOT NULL DEFAULT '[]'::jsonb,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  idempotency_key text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued','processing','completed','failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  CHECK (jsonb_typeof(source_refs) = 'array'),
  CHECK (jsonb_typeof(payload) = 'object'),
  UNIQUE (user_id, signal_type, idempotency_key)
);
CREATE INDEX IF NOT EXISTS proactive_signal_batch_idx ON public.proactive_signal_outbox (batch_id, created_at);
DO $$
DECLARE table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'proactive_preferences', 'proactive_tabs', 'proactive_tab_evidence',
    'proactive_tab_feedback', 'proactive_user_memory', 'proactive_signal_batches', 'proactive_signal_outbox'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', table_name);
    EXECUTE format('DROP POLICY IF EXISTS proactive_owner_all ON public.%I', table_name);
    EXECUTE format('CREATE POLICY proactive_owner_all ON public.%I FOR ALL USING ((select public.get_user_id()) = user_id) WITH CHECK ((select public.get_user_id()) = user_id)', table_name);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.proactive_get_processing_batch(p_batch_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', batch.id,
    'user_id', batch.user_id,
    'tenant_id', batch.tenant_id,
    'project_id', batch.project_id,
    'category', batch.category,
    'signals', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'signal_id', signal.id,
        'signal_type', signal.signal_type,
        'source_event_id', signal.source_event_id,
        'source_refs', signal.source_refs,
        'payload', signal.payload
      ) ORDER BY signal.created_at)
      FROM public.proactive_signal_outbox signal
      WHERE signal.batch_id = batch.id
    ), '[]'::jsonb)
  )
  FROM public.proactive_signal_batches batch
  WHERE batch.id = p_batch_id AND batch.status = 'processing';
$$;

CREATE OR REPLACE FUNCTION public.proactive_enqueue_signal(p_signal jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user_id uuid := (p_signal->>'user_id')::uuid;
  v_tenant_id uuid := NULLIF(p_signal->>'tenant_id','')::uuid;
  v_project_id uuid := NULLIF(p_signal->>'project_id','')::uuid;
  v_signal_type text := p_signal->>'signal_type';
  v_category text;
  v_batch public.proactive_signal_batches;
  v_signal public.proactive_signal_outbox;
BEGIN
  SELECT * INTO v_signal FROM public.proactive_signal_outbox
  WHERE user_id = v_user_id AND signal_type = v_signal_type
    AND idempotency_key = p_signal->>'idempotency_key';
  IF FOUND THEN RETURN to_jsonb(v_signal); END IF;

  v_category := CASE
    WHEN v_signal_type IN ('USER_MESSAGE','EXPLICIT_MONITOR_REQUESTED','TAB_FEEDBACK_RECORDED') THEN 'user_intent'
    WHEN v_signal_type IN ('TASK_RESULT','AGENT_RESULT','TASK_FAILED','ARTIFACT_CREATED','ARTIFACT_UPDATED','PROJECT_STATE_CHANGED') THEN 'project_activity'
    ELSE 'other'
  END;

  UPDATE public.proactive_signal_batches
  SET status = 'ready'
  WHERE status = 'collecting' AND ready_at <= now();

  SELECT * INTO v_batch FROM public.proactive_signal_batches
  WHERE user_id = v_user_id
    AND project_id IS NOT DISTINCT FROM v_project_id
    AND category = v_category
    AND status = 'collecting'
    AND signal_count < 25
  FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO public.proactive_signal_batches (
      user_id, tenant_id, project_id, category, ready_at
    ) VALUES (
      v_user_id, v_tenant_id, v_project_id, v_category, now() + interval '10 minutes'
    ) RETURNING * INTO v_batch;
  END IF;

  INSERT INTO public.proactive_signal_outbox (
    batch_id, user_id, tenant_id, project_id, signal_type, source_event_id,
    source_refs, payload, idempotency_key
  ) VALUES (
    v_batch.id, v_user_id, v_tenant_id, v_project_id, v_signal_type,
    p_signal->>'source_event_id', COALESCE(p_signal->'source_refs','[]'::jsonb),
    COALESCE(p_signal->'payload','{}'::jsonb), p_signal->>'idempotency_key'
  ) ON CONFLICT (user_id, signal_type, idempotency_key) DO NOTHING
  RETURNING * INTO v_signal;

  IF NOT FOUND THEN
    SELECT * INTO v_signal FROM public.proactive_signal_outbox
    WHERE user_id = v_user_id AND signal_type = v_signal_type
      AND idempotency_key = p_signal->>'idempotency_key';
    RETURN to_jsonb(v_signal);
  END IF;

  UPDATE public.proactive_signal_batches
  SET signal_count = signal_count + 1,
      latest_signal_at = now(),
      ready_at = LEAST(first_signal_at + interval '30 minutes', now() + interval '10 minutes'),
      status = CASE WHEN signal_count + 1 >= 25 THEN 'ready' ELSE 'collecting' END
  WHERE id = v_batch.id;

  RETURN to_jsonb(v_signal);
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_take_next_batch()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_batch_id uuid;
BEGIN
  UPDATE public.proactive_signal_batches
  SET status = 'ready'
  WHERE status = 'collecting' AND (ready_at <= now() OR signal_count >= 25);

  SELECT id INTO v_batch_id FROM public.proactive_signal_batches
  WHERE status = 'ready'
  ORDER BY ready_at, first_signal_at
  FOR UPDATE SKIP LOCKED
  LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;

  UPDATE public.proactive_signal_batches
  SET status = 'processing', attempts = attempts + 1
  WHERE id = v_batch_id;
  UPDATE public.proactive_signal_outbox
  SET status = 'processing'
  WHERE batch_id = v_batch_id AND status = 'queued';

  RETURN public.proactive_get_processing_batch(v_batch_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_requeue_processing_batches()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_count integer;
BEGIN
  UPDATE public.proactive_signal_outbox signal
  SET status = 'queued'
  FROM public.proactive_signal_batches batch
  WHERE signal.batch_id = batch.id AND batch.status = 'processing';
  UPDATE public.proactive_signal_batches
  SET status = 'ready'
  WHERE status = 'processing';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_complete_batch(p_batch_id uuid, p_proposal jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_batch public.proactive_signal_batches;
BEGIN
  UPDATE public.proactive_signal_batches
  SET status = 'completed', proposal = p_proposal, processed_at = now()
  WHERE id = p_batch_id AND status = 'processing'
  RETURNING * INTO v_batch;
  IF NOT FOUND THEN RAISE EXCEPTION 'processing signal batch not found'; END IF;
  UPDATE public.proactive_signal_outbox
  SET status = 'completed', processed_at = now()
  WHERE batch_id = p_batch_id AND status = 'processing';
  RETURN to_jsonb(v_batch);
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_fail_batch(p_batch_id uuid, p_error text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_batch public.proactive_signal_batches;
BEGIN
  UPDATE public.proactive_signal_batches
  SET status = 'failed', last_error = p_error
  WHERE id = p_batch_id AND status = 'processing'
  RETURNING * INTO v_batch;
  IF NOT FOUND THEN RAISE EXCEPTION 'processing signal batch not found'; END IF;
  UPDATE public.proactive_signal_outbox
  SET status = 'failed'
  WHERE batch_id = p_batch_id AND status = 'processing';
  RETURN to_jsonb(v_batch);
END;
$$;

REVOKE ALL ON FUNCTION public.proactive_get_processing_batch(uuid), public.proactive_enqueue_signal(jsonb), public.proactive_take_next_batch(), public.proactive_requeue_processing_batches(), public.proactive_complete_batch(uuid, jsonb), public.proactive_fail_batch(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.proactive_get_processing_batch(uuid), public.proactive_enqueue_signal(jsonb), public.proactive_take_next_batch(), public.proactive_requeue_processing_batches(), public.proactive_complete_batch(uuid, jsonb), public.proactive_fail_batch(uuid, text) TO service_role;