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
