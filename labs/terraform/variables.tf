variable "env" {
  description = "환경 이름 (dev, prod). namespace 이름에 붙는다"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.env)
    error_message = "env 는 dev 또는 prod 만 가능"
  }
}

variable "kubeconfig_path" {
  type    = string
  default = "~/.kube/config"
}

variable "kube_context" {
  type    = string
  default = "minikube"
}

variable "postgres" {
  description = "환경별로 달라지는 DB 설정"
  type = object({
    version = string
    memory  = string
  })
}
