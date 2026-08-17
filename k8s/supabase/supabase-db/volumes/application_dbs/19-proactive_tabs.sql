\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- Proactive Tabs: canonical, user-scoped attention state. This is an initial
-- migration; workspace files and Redis remain projections/transport only.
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
  linked_project_ids uuid[] NOT NULL DEFAULT '{}',
  kind text NOT NULL CHECK (kind IN ('explicit_monitor', 'recurring_work', 'artifact_readiness', 'structured_finding')),
  hypothesis text NOT NULL CHECK (char_length(hypothesis) BETWEEN 1 AND 4000),
  status text NOT NULL DEFAULT 'watching' CHECK (status IN ('watching', 'ready', 'surfaced', 'deferred', 'accepted', 'resolved', 'retired', 'muted')),
  recommended_target text NOT NULL DEFAULT 'user_choice' CHECK (recommended_target IN ('existing_project', 'new_project', 'user_choice')),
  target_project_id uuid,
  recommended_action text,
  watch_conditions jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_strength text NOT NULL DEFAULT 'tentative' CHECK (evidence_strength IN ('tentative', 'corroborated', 'strong')),
  attention_level text NOT NULL DEFAULT 'normal' CHECK (attention_level IN ('low', 'normal', 'high', 'urgent')),
  surface_policy text NOT NULL DEFAULT 'watch_quietly' CHECK (surface_policy IN ('watch_quietly', 'surface_when_relevant', 'eligible_to_surface')),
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
CREATE UNIQUE INDEX IF NOT EXISTS proactive_tabs_active_dedupe_idx
  ON public.proactive_tabs (user_id, dedupe_key)
  WHERE deleted_at IS NULL AND status <> 'retired';
CREATE INDEX IF NOT EXISTS proactive_tabs_user_status_idx
  ON public.proactive_tabs (user_id, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS proactive_tabs_due_idx
  ON public.proactive_tabs (next_evaluation_at)
  WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS public.proactive_tab_evidence (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tab_id uuid NOT NULL REFERENCES public.proactive_tabs(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  project_id uuid,
  evidence_kind text NOT NULL,
  evidence_id text NOT NULL,
  source_ref jsonb NOT NULL DEFAULT '{}'::jsonb,
  relationship text NOT NULL DEFAULT 'supports' CHECK (relationship IN ('supports', 'weakens', 'supersedes', 'outcome')),
  relevance_score numeric(5, 4),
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
  event_type text NOT NULL CHECK (event_type IN ('accepted', 'completed', 'edited', 'deferred', 'dismissed', 'muted', 'ignored', 'expired')),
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

-- Signals are persisted first and assigned to one deterministic, bounded batch.
CREATE TABLE IF NOT EXISTS public.proactive_signal_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  project_id uuid,
  category text NOT NULL,
  status text NOT NULL DEFAULT 'collecting' CHECK (status IN ('collecting', 'ready', 'processing', 'completed', 'failed')),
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
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'processing', 'completed', 'failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  CHECK (jsonb_typeof(source_refs) = 'array'),
  CHECK (jsonb_typeof(payload) = 'object'),
  UNIQUE (user_id, signal_type, idempotency_key)
);
CREATE INDEX IF NOT EXISTS proactive_signal_batch_idx
  ON public.proactive_signal_outbox (batch_id, created_at);

-- Every submitted proposal is auditable, including a deterministic rejection.
CREATE TABLE IF NOT EXISTS public.proactive_tab_evaluations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_id uuid NOT NULL UNIQUE REFERENCES public.proactive_signal_batches(id) ON DELETE CASCADE,
  tab_id uuid REFERENCES public.proactive_tabs(id) ON DELETE SET NULL,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid,
  action text NOT NULL,
  decision text NOT NULL CHECK (decision IN ('applied', 'rejected')),
  reason text,
  proposal jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (jsonb_typeof(proposal) = 'object')
);
CREATE INDEX IF NOT EXISTS proactive_tab_evaluations_user_idx
  ON public.proactive_tab_evaluations (user_id, created_at DESC);

DO $$
DECLARE table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'proactive_preferences', 'proactive_tabs', 'proactive_tab_evidence',
    'proactive_tab_feedback', 'proactive_user_memory', 'proactive_signal_batches',
    'proactive_signal_outbox', 'proactive_tab_evaluations'
  ]
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', table_name);
    EXECUTE format('DROP POLICY IF EXISTS proactive_owner_all ON public.%I', table_name);
    EXECUTE format(
      'CREATE POLICY proactive_owner_all ON public.%I FOR ALL '
      'USING ((select public.get_user_id()) = user_id) '
      'WITH CHECK ((select public.get_user_id()) = user_id)',
      table_name
    );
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
  v_tenant_id uuid := NULLIF(p_signal->>'tenant_id', '')::uuid;
  v_project_id uuid := NULLIF(p_signal->>'project_id', '')::uuid;
  v_signal_type text := p_signal->>'signal_type';
  v_category text;
  v_batch public.proactive_signal_batches;
  v_signal public.proactive_signal_outbox;
BEGIN
  SELECT * INTO v_signal
  FROM public.proactive_signal_outbox
  WHERE user_id = v_user_id
    AND signal_type = v_signal_type
    AND idempotency_key = p_signal->>'idempotency_key';
  IF FOUND THEN RETURN to_jsonb(v_signal); END IF;

  v_category := CASE
    WHEN v_signal_type IN ('USER_MESSAGE', 'EXPLICIT_MONITOR_REQUESTED', 'TAB_FEEDBACK_RECORDED') THEN 'user_intent'
    WHEN v_signal_type IN (
      'TASK_RESULT', 'AGENT_RESULT', 'TASK_FAILED', 'ARTIFACT_CREATED',
      'ARTIFACT_UPDATED', 'PROJECT_STATE_CHANGED'
    ) THEN 'project_activity'
    ELSE 'other'
  END;
  UPDATE public.proactive_signal_batches
  SET status = 'ready'
  WHERE status = 'collecting' AND ready_at <= now();

  SELECT * INTO v_batch
  FROM public.proactive_signal_batches
  WHERE user_id = v_user_id
    AND project_id IS NOT DISTINCT FROM v_project_id
    AND category = v_category
    AND status = 'collecting'
    AND signal_count < 25
  FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO public.proactive_signal_batches (user_id, tenant_id, project_id, category, ready_at)
    VALUES (v_user_id, v_tenant_id, v_project_id, v_category, now() + interval '10 minutes')
    RETURNING * INTO v_batch;
  END IF;

  INSERT INTO public.proactive_signal_outbox (
    batch_id, user_id, tenant_id, project_id, signal_type, source_event_id,
    source_refs, payload, idempotency_key
  ) VALUES (
    v_batch.id, v_user_id, v_tenant_id, v_project_id, v_signal_type,
    p_signal->>'source_event_id', COALESCE(p_signal->'source_refs', '[]'::jsonb),
    COALESCE(p_signal->'payload', '{}'::jsonb), p_signal->>'idempotency_key'
  ) ON CONFLICT (user_id, signal_type, idempotency_key) DO NOTHING
  RETURNING * INTO v_signal;
  IF NOT FOUND THEN
    SELECT * INTO v_signal
    FROM public.proactive_signal_outbox
    WHERE user_id = v_user_id
      AND signal_type = v_signal_type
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

  SELECT id INTO v_batch_id
  FROM public.proactive_signal_batches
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
DECLARE
  v_batch public.proactive_signal_batches;
  v_tab public.proactive_tabs;
  v_action text;
  v_tab_id uuid;
  v_target_project_id uuid;
  v_linked_project_ids uuid[] := '{}';
  v_evidence jsonb;
  v_decision text := 'applied';
  v_reason text;
BEGIN
  SELECT * INTO v_batch
  FROM public.proactive_signal_batches
  WHERE id = p_batch_id AND status = 'processing'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'processing signal batch not found';
  END IF;

  BEGIN
    IF jsonb_typeof(p_proposal) <> 'object' THEN
      RAISE EXCEPTION 'proposal must be an object';
    END IF;
    v_action := p_proposal->>'action';
    IF v_action NOT IN (
      'no_op', 'open_tab', 'update_tab', 'attach_evidence',
      'mark_ready', 'defer_tab', 'retire_tab'
    ) THEN
      RAISE EXCEPTION 'unsupported proactive proposal action';
    END IF;
    IF p_proposal ? 'watch_conditions'
      AND jsonb_typeof(p_proposal->'watch_conditions') <> 'object' THEN
      RAISE EXCEPTION 'watch_conditions must be an object';
    END IF;
    IF p_proposal ? 'expires_at'
      AND (p_proposal->>'expires_at')::timestamptz <= now() THEN
      RAISE EXCEPTION 'expires_at must be in the future';
    END IF;
    IF p_proposal ? 'next_evaluation_at'
      AND p_proposal ? 'expires_at'
      AND (p_proposal->>'next_evaluation_at')::timestamptz
        > (p_proposal->>'expires_at')::timestamptz THEN
      RAISE EXCEPTION 'next_evaluation_at cannot be after expires_at';
    END IF;
    IF NULLIF(p_proposal->>'tab_id', '') IS NOT NULL THEN
      v_tab_id := (p_proposal->>'tab_id')::uuid;
    END IF;
    IF NULLIF(p_proposal->>'target_project_id', '') IS NOT NULL THEN
      v_target_project_id := (p_proposal->>'target_project_id')::uuid;
    END IF;
    SELECT COALESCE(array_agg(value::uuid), '{}')
    INTO v_linked_project_ids
    FROM jsonb_array_elements_text(COALESCE(p_proposal->'linked_project_ids', '[]'));

    IF EXISTS (
      SELECT 1 FROM unnest(v_linked_project_ids || ARRAY[v_target_project_id]) project_id
      WHERE project_id IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM public.meridian_threads thread
          WHERE thread.meridian_project_id = project_id
            AND thread.user_id = v_batch.user_id
        )
    ) THEN
      RAISE EXCEPTION 'proposal references a project outside the batch user scope';
    END IF;
    IF p_proposal->>'recommended_target' = 'existing_project'
      AND v_target_project_id IS NULL THEN
      RAISE EXCEPTION 'existing_project requires a target project';
    END IF;

    IF v_action = 'open_tab' THEN
      IF v_tab_id IS NOT NULL
        OR COALESCE(length(btrim(p_proposal->>'hypothesis')), 0) = 0
        OR p_proposal->>'kind' NOT IN (
          'explicit_monitor', 'recurring_work', 'artifact_readiness',
          'structured_finding'
        ) THEN
        RAISE EXCEPTION 'open_tab requires a supported kind and hypothesis and no tab_id';
      END IF;
      INSERT INTO public.proactive_tabs (
        user_id, tenant_id, origin_project_id, linked_project_ids, kind, hypothesis,
        recommended_target, target_project_id, recommended_action, watch_conditions,
        evidence_strength, attention_level, surface_policy, dedupe_key,
        next_evaluation_at, expires_at
      ) VALUES (
        v_batch.user_id, v_batch.tenant_id, v_batch.project_id, v_linked_project_ids,
        p_proposal->>'kind', btrim(p_proposal->>'hypothesis'),
        COALESCE(p_proposal->>'recommended_target', 'user_choice'), v_target_project_id,
        NULLIF(btrim(p_proposal->>'recommended_action'), ''),
        COALESCE(p_proposal->'watch_conditions', '{}'),
        COALESCE(p_proposal->>'evidence_strength', 'tentative'),
        COALESCE(p_proposal->>'attention_level', 'normal'),
        COALESCE(p_proposal->>'surface_policy', 'watch_quietly'),
        md5(
          lower(p_proposal->>'kind') || ':' ||
          regexp_replace(lower(btrim(p_proposal->>'hypothesis')), '\\s+', ' ', 'g') || ':' ||
          COALESCE(v_batch.project_id::text, '')
        ),
        NULLIF(p_proposal->>'next_evaluation_at', '')::timestamptz,
        NULLIF(p_proposal->>'expires_at', '')::timestamptz
      ) ON CONFLICT (user_id, dedupe_key)
        WHERE deleted_at IS NULL AND status <> 'retired'
      DO UPDATE SET
        linked_project_ids = EXCLUDED.linked_project_ids,
        target_project_id = EXCLUDED.target_project_id,
        recommended_action = EXCLUDED.recommended_action,
        watch_conditions = EXCLUDED.watch_conditions,
        updated_at = now()
      RETURNING * INTO v_tab;
    ELSIF v_action <> 'no_op' THEN
      SELECT * INTO v_tab
      FROM public.proactive_tabs
      WHERE id = v_tab_id
        AND user_id = v_batch.user_id
        AND tenant_id IS NOT DISTINCT FROM v_batch.tenant_id
        AND deleted_at IS NULL
      FOR UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'tab is not accessible to the batch user';
      END IF;
      IF v_tab.expires_at IS NOT NULL AND v_tab.expires_at <= now() THEN
        RAISE EXCEPTION 'tab has expired';
      END IF;

      IF v_action = 'update_tab' THEN
        IF v_tab.status NOT IN ('watching', 'ready', 'deferred') THEN
          RAISE EXCEPTION 'tab cannot be updated';
        END IF;
        UPDATE public.proactive_tabs
        SET hypothesis = CASE
              WHEN p_proposal ? 'hypothesis' THEN btrim(p_proposal->>'hypothesis')
              ELSE hypothesis
            END,
            linked_project_ids = CASE
              WHEN p_proposal ? 'linked_project_ids' THEN v_linked_project_ids
              ELSE linked_project_ids
            END,
            target_project_id = CASE
              WHEN p_proposal ? 'target_project_id' THEN v_target_project_id
              ELSE target_project_id
            END,
            recommended_action = CASE
              WHEN p_proposal ? 'recommended_action'
                THEN NULLIF(btrim(p_proposal->>'recommended_action'), '')
              ELSE recommended_action
            END,
            watch_conditions = CASE
              WHEN p_proposal ? 'watch_conditions' THEN p_proposal->'watch_conditions'
              ELSE watch_conditions
            END,
            next_evaluation_at = CASE
              WHEN p_proposal ? 'next_evaluation_at'
                THEN (p_proposal->>'next_evaluation_at')::timestamptz
              ELSE next_evaluation_at
            END,
            expires_at = CASE
              WHEN p_proposal ? 'expires_at'
                THEN (p_proposal->>'expires_at')::timestamptz
              ELSE expires_at
            END,
            updated_at = now()
        WHERE id = v_tab.id
        RETURNING * INTO v_tab;
      ELSIF v_action = 'mark_ready' THEN
        IF v_tab.status <> 'watching' OR (
          NOT EXISTS (SELECT 1 FROM public.proactive_tab_evidence WHERE tab_id = v_tab.id)
          AND jsonb_array_length(COALESCE(p_proposal->'evidence_refs', '[]')) = 0
        ) THEN
          RAISE EXCEPTION 'only evidenced watching tabs may become ready';
        END IF;
        UPDATE public.proactive_tabs
        SET status = 'ready', updated_at = now()
        WHERE id = v_tab.id
        RETURNING * INTO v_tab;
      ELSIF v_action = 'defer_tab' THEN
        IF v_tab.status NOT IN ('watching', 'ready') THEN
          RAISE EXCEPTION 'tab cannot be deferred';
        END IF;
        UPDATE public.proactive_tabs
        SET status = 'deferred',
            next_evaluation_at = COALESCE(
              NULLIF(p_proposal->>'next_evaluation_at', '')::timestamptz,
              now() + interval '7 days'
            ),
            updated_at = now()
        WHERE id = v_tab.id
        RETURNING * INTO v_tab;
      ELSIF v_action = 'retire_tab' THEN
        IF v_tab.status NOT IN ('watching', 'ready', 'deferred') THEN
          RAISE EXCEPTION 'tab cannot be retired';
        END IF;
        UPDATE public.proactive_tabs
        SET status = 'retired',
            deleted_at = now(),
            resolved_at = now(),
            updated_at = now()
        WHERE id = v_tab.id
        RETURNING * INTO v_tab;
      ELSIF v_action <> 'attach_evidence' THEN
        RAISE EXCEPTION 'unsupported tab action';
      END IF;
    ELSIF jsonb_array_length(COALESCE(p_proposal->'evidence_refs', '[]')) > 0 THEN
      RAISE EXCEPTION 'no_op may not attach evidence';
    END IF;

    FOR v_evidence IN
      SELECT value
      FROM jsonb_array_elements(COALESCE(p_proposal->'evidence_refs', '[]'))
    LOOP
      IF COALESCE(length(btrim(v_evidence->>'evidence_kind')), 0) = 0
        OR COALESCE(length(btrim(v_evidence->>'evidence_id')), 0) = 0
        OR jsonb_typeof(v_evidence->'source_ref') <> 'object'
        OR NOT EXISTS (SELECT 1 FROM jsonb_object_keys(v_evidence->'source_ref'))
        OR NOT EXISTS (
          SELECT 1 FROM public.proactive_signal_outbox signal
          WHERE signal.batch_id = v_batch.id
            AND signal.source_refs @> jsonb_build_array(v_evidence->'source_ref')
        ) THEN
        RAISE EXCEPTION 'evidence is not accessible from this signal batch';
      END IF;
      INSERT INTO public.proactive_tab_evidence (
        tab_id, user_id, project_id, evidence_kind, evidence_id, source_ref,
        relationship, relevance_score, metadata
      ) VALUES (
        v_tab.id, v_batch.user_id, v_batch.project_id,
        btrim(v_evidence->>'evidence_kind'), btrim(v_evidence->>'evidence_id'),
        v_evidence->'source_ref', COALESCE(v_evidence->>'relationship', 'supports'),
        NULLIF(v_evidence->>'relevance_score', '')::numeric,
        COALESCE(v_evidence->'metadata', '{}')
      ) ON CONFLICT (tab_id, evidence_kind, evidence_id) DO NOTHING;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    v_decision := 'rejected';
    v_reason := SQLERRM;
    v_tab := NULL;
  END;

  INSERT INTO public.proactive_tab_evaluations (
    batch_id, tab_id, user_id, tenant_id, action, decision, reason, proposal
  ) VALUES (
    v_batch.id, v_tab.id, v_batch.user_id, v_batch.tenant_id,
    COALESCE(v_action, 'invalid'), v_decision, v_reason, p_proposal
  );
  UPDATE public.proactive_signal_outbox
  SET status = 'completed', processed_at = now()
  WHERE batch_id = v_batch.id AND status = 'processing';
  UPDATE public.proactive_signal_batches
  SET status = 'completed', proposal = p_proposal,
      last_error = CASE WHEN v_decision = 'rejected' THEN v_reason END,
      processed_at = now()
  WHERE id = v_batch.id;
  RETURN jsonb_build_object(
    'id', v_batch.id,
    'status', 'completed',
    'decision', v_decision,
    'tab_id', v_tab.id,
    'reason', v_reason
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.proactive_fail_batch(p_batch_id uuid, p_error text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_batch public.proactive_signal_batches;
BEGIN
  UPDATE public.proactive_signal_batches
  SET status = 'failed', last_error = p_error
  WHERE id = p_batch_id AND status = 'processing'
  RETURNING * INTO v_batch;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'processing signal batch not found';
  END IF;
  UPDATE public.proactive_signal_outbox
  SET status = 'failed'
  WHERE batch_id = p_batch_id AND status = 'processing';
  RETURN to_jsonb(v_batch);
END;
$$;

-- The platform database remains canonical. These functions return only the
-- compact, user-scoped data Meridian may materialise as a local projection.
CREATE OR REPLACE FUNCTION public.proactive_get_project_projection(
  p_user_id uuid,
  p_tenant_id uuid,
  p_project_id uuid,
  p_limit integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'user_id', p_user_id,
    'project_id', p_project_id,
    'tabs', COALESCE((
      SELECT jsonb_agg(tab_row.payload ORDER BY tab_row.attention_rank, tab_row.updated_at DESC, tab_row.id)
      FROM (
        SELECT
          tab.id,
          tab.updated_at,
          CASE tab.attention_level
            WHEN 'urgent' THEN 1
            WHEN 'high' THEN 2
            WHEN 'normal' THEN 3
            ELSE 4
          END AS attention_rank,
          jsonb_build_object(
            'tab_id', tab.id,
            'hypothesis', tab.hypothesis,
            'status', tab.status,
            'recommended_action', tab.recommended_action,
            'attention_level', tab.attention_level,
            'evidence_strength', tab.evidence_strength,
            'linked_project_ids', tab.linked_project_ids,
            'next_evaluation_at', tab.next_evaluation_at,
            'expires_at', tab.expires_at,
            'source_refs', COALESCE((
              SELECT jsonb_agg(
                jsonb_build_object(
                  'evidence_kind', evidence.evidence_kind,
                  'evidence_id', evidence.evidence_id,
                  'relationship', evidence.relationship
                )
                ORDER BY evidence.captured_at DESC, evidence.id
              )
              FROM (
                SELECT
                  evidence.evidence_kind,
                  evidence.evidence_id,
                  evidence.relationship,
                  evidence.captured_at,
                  evidence.id
                FROM public.proactive_tab_evidence AS evidence
                WHERE evidence.tab_id = tab.id
                ORDER BY evidence.captured_at DESC, evidence.id
                LIMIT 3
              ) AS evidence
            ), '[]'::jsonb)
          ) AS payload
        FROM public.proactive_tabs AS tab
        WHERE tab.user_id = p_user_id
          AND tab.tenant_id IS NOT DISTINCT FROM p_tenant_id
          AND tab.deleted_at IS NULL
          AND tab.status IN ('watching', 'ready', 'surfaced', 'deferred', 'accepted')
          AND (
            tab.origin_project_id = p_project_id
            OR tab.target_project_id = p_project_id
            OR p_project_id = ANY(tab.linked_project_ids)
          )
        ORDER BY
          CASE tab.attention_level
            WHEN 'urgent' THEN 1
            WHEN 'high' THEN 2
            WHEN 'normal' THEN 3
            ELSE 4
          END,
          tab.updated_at DESC,
          tab.id
        LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 50))
      ) AS tab_row
    ), '[]'::jsonb),
    'memory', COALESCE((
      SELECT jsonb_build_object(
        'attention_summary', memory.attention_summary,
        'active_tab_summary', memory.active_tab_summary,
        'preference_summary', memory.preference_summary,
        'recent_outcome_summary', memory.recent_outcome_summary,
        'revision', memory.revision,
        'updated_at', memory.updated_at
      )
      FROM public.proactive_user_memory AS memory
      WHERE memory.user_id = p_user_id
        AND memory.tenant_id IS NOT DISTINCT FROM p_tenant_id
    ), jsonb_build_object(
      'attention_summary', '',
      'active_tab_summary', '',
      'preference_summary', '',
      'recent_outcome_summary', '',
      'revision', 0,
      'updated_at', NULL
    ))
  );
$$;

REVOKE ALL ON FUNCTION
  public.proactive_get_processing_batch(uuid),
  public.proactive_enqueue_signal(jsonb),
  public.proactive_take_next_batch(),
  public.proactive_requeue_processing_batches(),
  public.proactive_complete_batch(uuid, jsonb),
  public.proactive_fail_batch(uuid, text),
  public.proactive_get_project_projection(uuid, uuid, uuid, integer)
FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  public.proactive_get_processing_batch(uuid),
  public.proactive_enqueue_signal(jsonb),
  public.proactive_take_next_batch(),
  public.proactive_requeue_processing_batches(),
  public.proactive_complete_batch(uuid, jsonb),
  public.proactive_fail_batch(uuid, text),
  public.proactive_get_project_projection(uuid, uuid, uuid, integer)
TO service_role;
