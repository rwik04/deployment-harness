resource "helm_release" "prometheus" {
  name             = "prometheus"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  # Pinned to the version the original cluster runs (was previously unpinned;
  # an unpinned chart would give a new cluster whatever is latest that day).
  version          = "83.4.3"
  namespace        = "monitoring"
  create_namespace = true

  values = [
    yamlencode({
      nodeExporter = {
        enabled = true

        tolerations = [
          {
            operator = "Exists"
          }
        ]
      }

      kubeApiServer = {
        enabled = true
      }

      kubelet = {
        enabled = true
        serviceMonitor = {
          https = true
        }
      }

      grafana = {
        ingress = {
          enabled          = true
          ingressClassName = "alb"
          annotations = {
            "alb.ingress.kubernetes.io/group.name" = var.ingress_group_name
            "alb.ingress.kubernetes.io/scheme"      = "internet-facing"
            "alb.ingress.kubernetes.io/target-type" = "ip"
            "alb.ingress.kubernetes.io/listen-ports" = "[{\"HTTP\":80},{\"HTTPS\":443}]"
            "alb.ingress.kubernetes.io/ssl-redirect"    = "443"
            "alb.ingress.kubernetes.io/certificate-arn" = aws_acm_certificate.alb["monitoring"].arn
          }
          hosts = ["monitoring.${var.domain}"]
          path  = "/"
        }
      }

      prometheus = {
        prometheusSpec = {
          retention = "15d"

          storageSpec = {
            volumeClaimTemplate = {
              spec = {
                storageClassName = "gp3"
                accessModes      = ["ReadWriteOnce"]
                resources = {
                  requests = {
                    storage = "20Gi"
                  }
                }
              }
            }
          }

          serviceMonitorSelectorNilUsesHelmValues = false
          podMonitorSelectorNilUsesHelmValues     = false
        }
      }
    })
  ]
}
