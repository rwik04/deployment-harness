# External Secrets Operator — syncs Infisical secrets into the cluster.
# On the original cluster this was installed out-of-band (helm release
# "external-secrets" in the infisical namespace, chart 2.2.0); it is managed
# here for new clusters. Keep manage_external_secrets=false for the original
# cluster until that release is terraform-imported:
#   terraform import 'helm_release.external_secrets[0]' infisical/external-secrets
resource "helm_release" "external_secrets" {
  count = var.manage_external_secrets ? 1 : 0

  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = var.external_secrets_chart_version
  namespace        = "infisical"
  create_namespace = true
  values           = var.external_secrets_values

  depends_on = [module.eks]
}
