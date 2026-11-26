# Terraform (IaC)
인프라를 코드로 선언하고, 코드와 실제 인프라를 같게 맞추는 도구

```
콘솔에서 클릭       : 누가, 언제, 왜 바꿨는지 모른다. dev 와 prod 가 조금씩 다르다. 똑같이 다시 만들 수 없다
코드로 선언 (IaC)   : git 에 이력이 남고, PR 로 리뷰하고, 같은 코드로 여러 환경을 똑같이 만든다
```
- k8s YAML, helm chart 도 IaC 다. Terraform 은 **k8s 바깥** (VPC, EKS 클러스터, RDS, S3, IAM, DNS) 까지 같은 방식으로 다룬다

## 어디까지 Terraform 이 맡나

```
[Terraform]  클라우드 계정, 네트워크(VPC), k8s 클러스터(EKS), DB(RDS), 캐시, 버킷, IAM, DNS
             클러스터 기반 컴포넌트 (ingress controller, argoCD, monitoring) ← 팀마다 다름
[argoCD]     앱 (helm chart), 자주 바뀌는 것
```

| 구분 | Terraform | Helm / argoCD |
|---|---|---|
| 대상 | 클라우드 리소스 전반 | k8s 리소스 |
| 변경 빈도 | 낮음 (주, 월 단위) | 높음 (하루 여러 번) |
| 적용 방식 | plan 확인 후 apply (사람이 승인) | git push → 자동 sync |
| 상태 저장 | state 파일 | 클러스터 자체 (helm 은 Secret 에 이력) |

- 앱 배포까지 Terraform 으로 하면 배포마다 plan/apply 가 필요하고, argoCD 와 서로 되돌리는 충돌이 생긴다 → 보통 경계를 나눈다
- 경계에서 값 전달 : Terraform 이 만든 DB 주소, 비밀번호 → k8s Secret (또는 AWS Secrets Manager + External Secrets) → 앱이 읽는다

## 다른 도구와 비교

| 도구 | 방식 | 특징 |
|---|---|---|
| Terraform / OpenTofu | 선언형, HCL | 멀티 클라우드, 생태계 가장 큼. OpenTofu 는 라이선스 변경 후 나온 오픈소스 포크 |
| CloudFormation / CDK | 선언형 | AWS 전용 |
| Pulumi | 선언형, 일반 언어 (TS, Python, Go) | 반복문, 조건을 언어로 |
| Ansible | 절차형 | 서버 안의 설정 (패키지 설치 등), 리소스 생성은 약함 |
| Crossplane | k8s CRD | 클라우드 리소스를 k8s YAML 로 → argoCD 로 GitOps |

## 핵심 개념

| 개념 | 의미 | 예시 |
|---|---|---|
| provider | API 를 호출할 대상 플러그인 | `aws`, `kubernetes`, `helm`, `github` |
| resource | 만들고 관리할 대상 | `aws_db_instance`, `kubernetes_namespace_v1` |
| data | 이미 있는 것을 읽기만 | 기존 VPC 조회 |
| variable / output | 입력값 / 출력값 | `env`, DB 주소 |
| locals | 코드 안에서 쓰는 계산값 | `namespace = "tf-${var.env}"` |
| module | 리소스 묶음 재사용 단위 | `modules/postgres` (helm chart 와 비슷한 역할) |
| **state** | terraform 이 만든 리소스의 실제 정보 기록 | `terraform.tfstate` |

[동작 흐름]
```
코드 (.tf)          원하는 상태
state               terraform 이 알고 있는 마지막 상태
실제 인프라         API 로 조회한 현재 상태

terraform plan  = 세 개를 비교해서 "무엇을 생성/수정/삭제할지" 계산
terraform apply = 계산한 대로 API 호출 → state 갱신
```

```
terraform init       provider 다운로드, backend 연결
terraform fmt        코드 정렬
terraform validate   문법 검사
terraform plan       변경 미리보기 (-out 으로 저장)
terraform apply      적용
terraform destroy    전부 삭제
terraform import     기존 리소스를 state 로 가져오기
```

[plan 기호]
```
+  create                    새로 만든다
~  update in-place           고친다
-/+ must be replaced         지우고 다시 만든다 ← 데이터가 있는 리소스면 데이터 삭제
-  destroy                   지운다
```
- 어떤 속성은 바꿀 수 없어서 replace 가 된다 (namespace 이름, RDS 의 엔진, 서브넷 등) → plan 에 `# forces replacement` 표시

## State
terraform 의 핵심이자 가장 위험한 부분

- 코드의 `aws_db_instance.main` 과 실제 RDS `db-abc123` 을 연결해 두는 기록
- state 가 없으면 terraform 은 "아무것도 만든 적 없다"고 보고 → 다시 만들려 하거나, 만든 리소스를 관리하지 못한다
  - 실습 중 실제로 겪음 : state 파일을 지웠더니 tf-dev namespace 가 남은 채 terraform 관리에서 빠졌다 → kubectl 로 직접 지워야 했다
- **비밀번호 같은 민감한 값이 평문으로 들어 있다** → git 커밋 금지

[팀에서 쓰는 법 : remote backend + lock]
```hcl
terraform {
  backend "s3" {
    bucket       = "my-tf-state"
    key          = "prod/network/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true   # 1.10+ : S3 자체로 lock (이전에는 DynamoDB 테이블)
  }
}
```
- 원격 저장 : 모두 같은 state 를 본다
- lock : 두 사람이 동시에 apply 하면 state 가 꼬인다 → 먼저 잡은 사람만 진행
- 버킷 버전 관리 : state 가 망가졌을 때 이전 버전으로

[state 나누기]
- 하나의 거대한 state = plan 이 느리고, 실수 하나가 전체에 영향 (blast radius)
- 환경별 (dev, prod), 계층별 (network, cluster, database, app-infra) 로 나눈다
- 나누는 방법
  - 디렉터리 분리 : `envs/dev/main.tf`, `envs/prod/main.tf` 가 같은 module 호출 (많이 쓰는 방식, 환경별 차이가 코드에 보인다)
  - workspace : 같은 코드, state 만 분리 (`terraform workspace new prod`)

## Drift
누군가 콘솔에서 직접 바꾸면 코드와 실제가 달라진다

```
코드 : replicas = 1
실제 : replicas = 2   (kubectl scale 로 바꿈)
plan : ~ replicas = "2" -> "1"   ← 다음 apply 때 되돌린다
```
- 장애 대응 중 콘솔로 고친 것이 다음 apply 에서 조용히 사라지는 사고가 흔하다
- 대응 : 콘솔 쓰기 권한 제한, 정기적으로 `terraform plan` 을 돌려 drift 감지, 긴급 변경 후 반드시 코드 반영

## Terraform 에서 롤백이란
`terraform rollback` 같은 명령은 없다

```
helm         : helm rollback → 이전 revision 의 YAML 을 다시 적용
argoCD       : 이전 커밋으로 sync
terraform    : 이전 코드로 git revert → plan → apply   (= roll-forward)
```
- terraform 은 항상 "지금 코드 상태로 맞춘다" 만 한다. 되돌리기도 **되돌린 코드를 새로 적용**하는 것
- 그래서 [DB 마이그레이션](12-db-migration.md)과 같은 문제가 생긴다
  - 서브넷 추가 → revert : 서브넷 삭제. 그 사이 서브넷에 뭔가 떠 있으면 실패
  - RDS 인스턴스 타입 변경 → revert : 다시 변경. 재시작 다운타임 두 번
  - RDS 삭제 → revert : **새 빈 DB 가 생긴다**. 데이터는 스냅샷에서 복구해야 한다
- 데이터가 있는 리소스 보호
  ```hcl
  resource "aws_db_instance" "main" {
    deletion_protection       = true           # AWS API 레벨 보호
    skip_final_snapshot       = false          # 삭제 시 스냅샷
    final_snapshot_identifier = "main-final"
    lifecycle {
      prevent_destroy = true                   # terraform 레벨 보호 : 삭제 plan 이면 에러
    }
  }
  ```
- 무중단 교체가 필요하면 `create_before_destroy = true` : 새 것을 먼저 만들고 옛 것을 지운다 (이름 충돌 주의)

## 버전 고정
```hcl
terraform {
  required_version = ">= 1.9"
  required_providers {
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.35" }  # 2.35 이상 3.0 미만
  }
}
```
- `.terraform.lock.hcl` : 실제 설치된 provider 버전과 해시 → **커밋한다** (모두 같은 버전)
- provider 메이저 업그레이드는 속성 이름이 바뀌어 대량 replace 가 생길 수 있다 → plan 확인 필수
- module 도 git 태그로 버전 고정 (`source = "git::https://...//modules/rds?ref=v1.2.0"`)

## 실무 워크플로
```
1. 브랜치에서 .tf 수정
2. PR 생성 → CI 가 terraform fmt -check, validate, plan 실행 → plan 결과를 PR 코멘트로
3. 리뷰어가 plan 확인 (특히 destroy, replace)
4. 머지 → CI 가 저장된 plan 으로 apply (또는 PR 에서 apply 후 머지)
```
- 도구 : Atlantis, Terraform Cloud/HCP, GitHub Actions
- 정책 검사 : tflint, checkov, OPA (예 : "S3 퍼블릭 금지", "prod 에서 destroy 금지")

## 배포 전략과 연결
- Blue-Green 인프라 : 새 클러스터/로드밸런서를 terraform 으로 옆에 만들고, DNS (Route53 weighted record) 비율로 전환
  ```hcl
  resource "aws_route53_record" "blue"  { weighted_routing_policy { weight = 90 } ... }
  resource "aws_route53_record" "green" { weighted_routing_policy { weight = 10 } ... }
  ```
- Strangler Fig : 레거시와 신규 사이 라우팅 계층 (ALB 리스너 규칙, API Gateway) 을 terraform 으로 관리하며 경로를 하나씩 신규로 옮긴다

## 실습
[labs/terraform](../labs/terraform/README.md) : minikube 에 namespace + postgres 를 terraform 으로 만들고 helm 으로 앱 올리기, drift, replace, prevent_destroy, workspace, import
