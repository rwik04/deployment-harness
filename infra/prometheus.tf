resource "helm_release" "prometheus" {
  name             = "prometheus"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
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
            "alb.ingress.kubernetes.io/group.name" = "finaiance-public"
            "alb.ingress.kubernetes.io/scheme"      = "internet-facing"
            "alb.ingress.kubernetes.io/target-type" = "ip"
            "alb.ingress.kubernetes.io/listen-ports" = "[{\"HTTP\":80},{\"HTTPS\":443}]"
            "alb.ingress.kubernetes.io/ssl-redirect"    = "443"
            "alb.ingress.kubernetes.io/certificate-arn" = "arn:aws:acm:us-east-1:548772673111:certificate/e0dd1708-b101-4d15-bd59-17fb0b3d4b60"
          }
          hosts = ["monitoring.finaiance.com"]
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