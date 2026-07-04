# metrics-server — required by every HPA (k8s/*/hpa.yml).
# On the original cluster this was installed out-of-band (helm release
# "metrics-server" in kube-system, chart 3.13.0); it is managed here for new
# clusters. Keep manage_metrics_server=false for the original cluster until
# that release is terraform-imported:
#   terraform import 'helm_release.metrics_server[0]' kube-system/metrics-server
resource "helm_release" "metrics_server" {
  count = var.manage_metrics_server ? 1 : 0

  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version
  namespace  = "kube-system"
  values     = var.metrics_server_values

  depends_on = [module.eks]
}
