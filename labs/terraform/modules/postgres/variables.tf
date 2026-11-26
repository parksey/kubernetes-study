variable "namespace" {
  type = string
}

variable "password" {
  type      = string
  sensitive = true
}

variable "pg_version" {
  type = string
}

variable "memory" {
  type = string
}

variable "labels" {
  type    = map(string)
  default = {}
}
