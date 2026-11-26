# 이 실습에서 terraform 이 맡는 범위 = "앱이 올라갈 자리" (인프라 계층)
#   namespace, DB, DB 접속 Secret
# 앱 배포는 helm / argoCD 가 맡는다 (labs/db-migration/chart 를 이 namespace 에 설치)

locals {
  namespace = "tf-${var.env}"

  # 모든 리소스에 공통으로 붙일 label
  labels = {
    "app.kubernetes.io/managed-by" = "terraform"
    "env"                          = var.env
  }
}

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name   = local.namespace
    labels = local.labels
  }
}

# 비밀번호를 코드에 쓰지 않고 생성한다
# 주의 : 생성된 값은 state 파일에 평문으로 저장된다 → state 자체를 보호해야 한다
resource "random_password" "db" {
  length  = 20
  special = false
}

module "postgres" {
  source = "./modules/postgres"

  namespace  = kubernetes_namespace_v1.this.metadata[0].name # 참조 → namespace 가 먼저 만들어진다
  password   = random_password.db.result
  pg_version = var.postgres.version
  memory     = var.postgres.memory
  labels     = local.labels
}
