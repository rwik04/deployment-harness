from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PROFILES_SQL = (
    ROOT
    / "k8s"
    / "supabase"
    / "supabase-db"
    / "volumes"
    / "application_dbs"
    / "01-profiles.sql"
)


def test_set_api_key_recovers_orphaned_vault_secret_before_create():
    sql = PROFILES_SQL.read_text()

    orphan_lookup = "from vault.secrets\n      where vault.secrets.name = secret_name"
    assert orphan_lookup in sql
    assert sql.index(orphan_lookup) < sql.index("select vault.create_secret(")
    assert "perform vault.update_secret(\n        orphaned_vault_id" in sql
