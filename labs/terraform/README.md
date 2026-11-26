# Terraform 실습
AWS 없이 minikube 를 대상으로 "앱이 올라갈 자리(namespace, DB, 접속 Secret)"를 Terraform 으로 만들고, 그 위에 helm 으로 앱을 올린다 ([개념](../../docs/13-terraform.md))

```
terraform/
├── versions.tf          # terraform, provider 버전 고정 + backend
├── providers.tf         # kubernetes provider (minikube context)
├── variables.tf         # env, postgres 설정
├── main.tf              # namespace, random_password, module "postgres"
├── outputs.tf
├── dev.tfvars           # 환경별 값
├── prod.tfvars
└── modules/postgres/    # Secret + Deployment + Service (실제 클라우드라면 RDS 자리)
```

```
Terraform  : namespace tf-dev, postgres, Secret postgres-credentials   ← 인프라 계층
Helm       : user-app (labs/db-migration/chart)                        ← 앱 계층
```

## 설치
```bash
brew tap hashicorp/tap
brew install hashicorp/tap/terraform   # homebrew 기본 terraform 은 라이선스 변경 전 1.5.x 에 멈춰 있다
terraform version
```

## 1. init, plan, apply
```bash
cd labs/terraform
minikube image build -t user-app:1.0.0 ../db-migration/app   # 앱 이미지 (db-migration 실습에서 했으면 생략)

terraform init       # provider 다운로드 → .terraform/, .terraform.lock.hcl 생성
terraform fmt        # 코드 정렬
terraform validate   # 문법 검사

terraform plan -var-file=dev.tfvars -out=dev.tfplan   # 무엇을 바꿀지 미리보기
terraform apply dev.tfplan                            # 미리본 그대로 적용
```
```
Plan: 5 to add, 0 to change, 0 to destroy.
Outputs:
db_password    = <sensitive>
namespace      = "tf-dev"
next_step      = "helm install user-app ../db-migration/chart -n tf-dev --wait"
```
- `-out` 으로 저장한 plan 을 apply 하면 **리뷰한 내용과 실제 적용이 같다**는 게 보장된다
- 리소스 생성 순서는 terraform 이 참조 관계로 계산한다 (namespace → secret, deployment, service)

앱 올리기
```bash
helm install user-app ../db-migration/chart -n tf-dev --wait
kubectl -n tf-dev run c --rm -it --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -s -XPOST 'http://user-app/users?name=hello'
# {"mode":"v1","created":"hello"}
```

## 2. state 들여다보기
```bash
terraform state list
terraform state show module.postgres.kubernetes_deployment_v1.postgres
terraform output -raw db_password
grep -A2 '"result"' terraform.tfstate   # 비밀번호가 평문으로 있다 → state 는 커밋 금지, 원격 저장소는 암호화
```

## 3. drift : 누군가 콘솔(kubectl)로 직접 바꾸면
```bash
kubectl -n tf-dev scale deploy/postgres --replicas=2
kubectl -n tf-dev label secret postgres-credentials owner=manual

terraform plan -var-file=dev.tfvars
```
```
~ replicas = "2" -> "1"
- "owner"  = "manual" -> null
Plan: 0 to add, 2 to change, 0 to destroy.
```
- terraform 은 **코드 = 원하는 상태**로 보고, 실제와 다르면 코드 쪽으로 되돌린다
- 이 예시는 실제로 위험한 상태다 : postgres 가 emptyDir 로 2개 뜨면 **DB 가 두 개로 갈라지고** Service 가 요청을 나눠 보낸다
- 수동 변경을 유지하고 싶다면 코드를 고쳐야 한다 → "콘솔에서 바꾸지 말고 코드로"
```bash
terraform apply -var-file=dev.tfvars   # 원래대로
```

## 4. replace : 지우고 다시 만드는 변경
dev state 에 prod 값을 잘못 넣으면?
```bash
terraform plan -var-file=prod.tfvars
```
```
# kubernetes_namespace_v1.this must be replaced
    ~ name = "tf-dev" -> "tf-prod" # forces replacement
Plan: 4 to add, 0 to change, 4 to destroy.
```
- namespace 이름은 바꿀 수 없는 속성 → 삭제 후 생성
- namespace 가 지워지면 그 안의 **DB, helm 으로 올린 user-app 까지 전부 삭제**된다 (terraform 이 모르는 리소스도)
- plan 에서 `destroy`, `must be replaced` 가 보이면 멈추고 이유를 확인한다

[막는 방법 1 : prevent_destroy]
`main.tf` 의 namespace 에 추가하고 다시 plan
```hcl
resource "kubernetes_namespace_v1" "this" {
  # ...
  lifecycle {
    prevent_destroy = true
  }
}
```
```
Error: Instance cannot be destroyed
Resource kubernetes_namespace_v1.this has lifecycle.prevent_destroy set, but the plan calls for this resource to be destroyed.
```
- 실제로는 RDS, S3 버킷처럼 데이터가 있는 리소스에 건다
- 확인 후 다시 지운다 (안 지우면 6번 destroy 도 막힌다)

[막는 방법 2 : 환경마다 state 분리]
- 같은 코드에 tfvars 만 바꿔 쓰면 state 가 하나라서 이런 사고가 난다
- 환경별로 state 를 나눈다 : 디렉터리 분리 (`envs/dev`, `envs/prod` 가 같은 module 을 호출) 또는 workspace
```bash
terraform workspace new prod
terraform apply -var-file=prod.tfvars   # tf-prod 가 별도 state 로 생성. tf-dev 는 그대로
terraform workspace select default
```

## 5. import : 이미 있는 리소스를 terraform 관리로 가져오기
```bash
kubectl -n tf-dev create configmap app-config --from-literal=LOG_LEVEL=debug
```
`import.tf` 를 만든다
```hcl
import {
  to = kubernetes_config_map_v1.app_config
  id = "tf-dev/app-config"
}
```
```bash
terraform plan -var-file=dev.tfvars -generate-config-out=generated.tf
# Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.
cat generated.tf      # 현재 상태를 보고 코드를 만들어 준다 → 정리해서 main.tf 로 옮긴다
terraform apply -var-file=dev.tfvars
```
- 레거시 인프라를 IaC 로 옮길 때 쓰는 방법 (콘솔로 만든 리소스 → 코드)

## 6. 정리
```bash
helm uninstall user-app -n tf-dev     # terraform 이 모르는 리소스는 먼저 지운다
terraform destroy -var-file=dev.tfvars
```
