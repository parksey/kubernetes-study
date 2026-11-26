# provider : terraform 이 API 를 호출할 대상 (AWS, GCP, k8s, github ...)
# 여기서는 minikube 를 AWS 대신 쓴다
provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}
