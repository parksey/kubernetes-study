terraform {
  required_version = ">= 1.9"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # state 를 어디에 저장할지. 기본은 로컬 terraform.tfstate
  # 팀에서는 원격 저장소 + lock 을 쓴다 (docs/13-terraform.md 참고)
  # backend "s3" {
  #   bucket       = "my-tf-state"
  #   key          = "k8s-study/terraform.tfstate"
  #   region       = "ap-northeast-2"
  #   use_lockfile = true
  # }
}
