output "secret_name" {
  value = kubernetes_secret_v1.credentials.metadata[0].name
}

output "service_name" {
  value = kubernetes_service_v1.postgres.metadata[0].name
}
