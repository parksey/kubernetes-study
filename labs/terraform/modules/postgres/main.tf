# module : 리소스 묶음을 재사용 단위로 만든 것 (helm chart 와 비슷한 역할)
# 실제 클라우드라면 이 자리에 aws_db_instance(RDS) 가 들어간다

resource "kubernetes_secret_v1" "credentials" {
  metadata {
    name      = "postgres-credentials"
    namespace = var.namespace
    labels    = var.labels
  }

  data = {
    PGHOST     = kubernetes_service_v1.postgres.metadata[0].name
    PGDATABASE = "app"
    PGUSER     = "app"
    PGPASSWORD = var.password
  }
}

resource "kubernetes_deployment_v1" "postgres" {
  metadata {
    name      = "postgres"
    namespace = var.namespace
    labels    = var.labels
  }

  spec {
    replicas = 1

    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = { app = "postgres" }
    }

    template {
      metadata {
        labels = merge(var.labels, { app = "postgres" })
      }

      spec {
        container {
          name  = "postgres"
          image = "postgres:${var.pg_version}"

          env {
            name  = "POSTGRES_DB"
            value = "app"
          }
          env {
            name  = "POSTGRES_USER"
            value = "app"
          }
          env {
            name = "POSTGRES_PASSWORD"
            value_from {
              secret_key_ref {
                name = "postgres-credentials"
                key  = "PGPASSWORD"
              }
            }
          }

          port {
            container_port = 5432
          }

          resources {
            requests = { memory = var.memory }
            limits   = { memory = var.memory }
          }

          readiness_probe {
            exec {
              command = ["pg_isready", "-U", "app"]
            }
            period_seconds = 5
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/lib/postgresql/data"
          }
        }

        volume {
          name = "data"
          empty_dir {}
        }
      }
    }
  }

  # pod 가 Ready 가 될 때까지 apply 가 기다린다
  wait_for_rollout = true
}

resource "kubernetes_service_v1" "postgres" {
  metadata {
    name      = "postgres"
    namespace = var.namespace
    labels    = var.labels
  }

  spec {
    selector = { app = "postgres" }
    port {
      port = 5432
    }
  }
}
