resource "helm_release" "sealed_secrets" {
  name       = "sealed-secrets"
  repository = "https://bitnami-labs.github.io/sealed-secrets"
  chart      = "sealed-secrets"
  namespace  = "kube-system"
  version    = "2.16.1"

  # Pin the controller name so `kubeseal --controller-name` is stable across
  # chart version bumps. Every kubeseal invocation in the runbook depends on it.
  set {
    name  = "fullnameOverride"
    value = "sealed-secrets-controller"
  }

  # Renew the active sealing key every 30d. Old keys are retained as
  # decryption-only keys so existing SealedSecrets in git keep working.
  set {
    name  = "keyrenewperiod"
    value = "720h"
  }

  depends_on = [module.eks]
}
