from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PROACTIVE_TABS_SQL = (
    ROOT
    / "k8s"
    / "supabase"
    / "supabase-db"
    / "volumes"
    / "application_dbs"
    / "19-proactive_tabs.sql"
)


def test_proactive_migration_keeps_atomic_proposal_boundary():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "CREATE TABLE IF NOT EXISTS public.proactive_tab_evaluations" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_complete_batch" in sql
    assert "FOR UPDATE;" in sql
    assert "v_decision := 'rejected';" in sql
    assert "proactive_tab_evaluations" in sql


def test_proactive_migration_validates_scope_and_evidence_before_persisting():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "proposal references a project outside the batch user scope" in sql
    assert "signal.source_refs @> jsonb_build_array" in sql
    assert "tab is not accessible to the batch user" in sql
    assert "status = 'retired'" in sql


def test_proactive_migration_keeps_signal_enqueue_idempotent():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "UNIQUE (user_id, signal_type, idempotency_key)" in sql
    assert "ON CONFLICT (user_id, signal_type, idempotency_key) DO NOTHING" in sql
    assert "FOR UPDATE SKIP LOCKED" in sql


def test_proactive_projection_is_scoped_and_only_returns_reference_ids():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "CREATE OR REPLACE FUNCTION public.proactive_get_project_projection" in sql
    assert "tab.tenant_id IS NOT DISTINCT FROM p_tenant_id" in sql
    assert "tab.status IN ('watching', 'ready', 'surfaced', 'deferred', 'accepted')" in sql
    assert "LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 50))" in sql
    assert "'evidence_id', evidence.evidence_id" in sql


def test_master_context_is_ready_only_and_bounded():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "CREATE OR REPLACE FUNCTION public.proactive_get_master_tab_context" in sql
    assert "AND tab.status = 'ready'" in sql
    assert "AND (tab.expires_at IS NULL OR tab.expires_at > now())" in sql
    assert "LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 3), 3))" in sql
    assert "proactive_get_master_tab_context(uuid, uuid, uuid, integer)" in sql


def test_typed_findings_are_batched_as_project_activity():
    sql = PROACTIVE_TABS_SQL.read_text()

    assert "'ARTIFACT_UPDATED', 'PROJECT_STATE_CHANGED', 'TYPED_FINDING'" in sql


def test_batch_evidence_and_bounded_retry_are_canonical():
    sql = PROACTIVE_TABS_SQL.read_text()
    assert "CREATE TABLE IF NOT EXISTS public.proactive_batch_evidence" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_record_batch_evidence" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_retry_or_fail_batch" in sql
    assert "WHERE status = 'ready' AND ready_at <= now()" in sql


def test_deterministic_gates_and_execution_grants_stay_canonical():
    sql = PROACTIVE_TABS_SQL.read_text()
    assert "CREATE TABLE IF NOT EXISTS public.proactive_patterns" in sql
    assert "CREATE TABLE IF NOT EXISTS public.proactive_execution_grants" in sql
    assert "explicit monitor lacks trusted condition and timing" in sql
    assert "artifact readiness requires current state and artifact evidence" in sql
    assert "recurring work lacks three comparable trusted outcomes" in sql
    assert "structured finding lacks trusted producer fields" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_accept_ready_tab" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_claim_execution_grant" in sql
    assert "UNIQUE (tab_id, target_project_id)" in sql


def test_browser_ready_tabs_are_scoped_and_cannot_supply_target_authority():
    sql = PROACTIVE_TABS_SQL.read_text()
    assert "CREATE OR REPLACE FUNCTION public.proactive_get_ready_tabs" in sql
    assert "AND tab.status = 'ready'" in sql
    assert "AND tab.recommended_target = 'existing_project'" in sql
    assert "AND (tab.expires_at IS NULL OR tab.expires_at > now())" in sql
    assert "CREATE OR REPLACE FUNCTION public.proactive_accept_displayed_ready_tab" in sql
    assert "RETURN public.proactive_accept_ready_tab(" in sql
    assert "p_default_enabled boolean DEFAULT false" in sql


def test_phase_two_eligibility_and_acceptance_boundaries_remain_enforced():
    sql = PROACTIVE_TABS_SQL.read_text()
    assert "open_tab requires source-backed evidence" in sql
    assert "only evidenced watching tabs may become ready" in sql
    assert "tab does not meet deterministic ready policy" in sql
    assert "ready tab not found" in sql
    assert "acceptance target does not match the ready tab" in sql
    assert "status IN ('ready', 'accepted')" in sql
