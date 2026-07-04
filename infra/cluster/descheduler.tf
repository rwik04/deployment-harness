resource "helm_release" "descheduler" {
  name             = "descheduler"
  repository       = "https://kubernetes-sigs.github.io/descheduler/"
  chart            = "descheduler"
  version          = "0.32.0"
  namespace        = "kube-system"
  create_namespace = false

  values = [
    yamlencode({
      kind     = "CronJob"
      schedule = "*/10 * * * *"

      deschedulerPolicyAPIVersion = "descheduler/v1alpha2"

      deschedulerPolicy = {
        profiles = [
          {
            name = "rebalance"
            pluginConfig = [
              {
                name = "DefaultEvictor"
                args = {
                  evictLocalStoragePods   = true
                  evictSystemCriticalPods = false
                  ignorePvcPods           = true
                  nodeFit                 = true
                }
              },
              {
                name = "LowNodeUtilization"
                args = {
                  thresholds = {
                    memory = 50
                  }
                  targetThresholds = {
                    memory = 75
                  }
                  evictableNamespaces = {
                    exclude = [
                      "kube-system",
                      "kube-public",
                      "kube-node-lease",
                      "argocd",
                      "monitoring",
                      "clickhouse",
                      "neo4j",
                      "qdrant",
                      "supabase",
                      "infisical",
                      "langfuse",
                      "redis",
                      "minio",
                      "smtp",
                      "flash",
                    ]
                  }
                }
              },
              {
                name = "RemovePodsViolatingTopologySpreadConstraint"
                args = {
                  constraints = ["DoNotSchedule"]
                  namespaces = {
                    exclude = [
                      "kube-system",
                      "kube-public",
                      "kube-node-lease",
                      "argocd",
                      "monitoring",
                      "clickhouse",
                      "neo4j",
                      "qdrant",
                      "supabase",
                      "infisical",
                      "langfuse",
                      "redis",
                      "minio",
                      "smtp",
                      "flash",
                    ]
                  }
                }
              },
            ]
            plugins = {
              balance = {
                enabled = [
                  "LowNodeUtilization",
                  "RemovePodsViolatingTopologySpreadConstraint",
                ]
              }
            }
          },
        ]
      }

      resources = {
        requests = {
          cpu    = "20m"
          memory = "64Mi"
        }
        limits = {
          cpu    = "200m"
          memory = "256Mi"
        }
      }
    })
  ]

  depends_on = [
    module.eks,
  ]
}

resource "kubernetes_cluster_role_v1" "descheduler_extra" {
  metadata {
    name = "descheduler-extra"
  }

  rule {
    api_groups = ["policy"]
    resources  = ["poddisruptionbudgets"]
    verbs      = ["get", "list", "watch"]
  }

  depends_on = [helm_release.descheduler]
}

resource "kubernetes_cluster_role_binding_v1" "descheduler_extra" {
  metadata {
    name = "descheduler-extra"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.descheduler_extra.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "descheduler"
    namespace = "kube-system"
  }
}
