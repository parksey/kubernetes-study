output "namespace" {
  value = kubernetes_namespace_v1.this.metadata[0].name
}

output "db_secret_name" {
  description = "앱이 envFrom 으로 읽을 Secret (labs/db-migration/chart 의 dbSecret)"
  value       = module.postgres.secret_name
}

output "db_password" {
  value     = random_password.db.result
  sensitive = true # plan/apply 출력에서 가린다 (state 에는 그대로 있다)
}

output "next_step" {
  value = "helm install user-app ../db-migration/chart -n ${kubernetes_namespace_v1.this.metadata[0].name} --wait"
}
