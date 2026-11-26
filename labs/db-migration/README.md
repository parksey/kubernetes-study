# DB 마이그레이션 + 배포/롤백 실습
`users.name` → `users.full_name` 변경을 expand-contract로 단계별 배포한다 ([개념](../../docs/12-db-migration.md))

```
db-migration/
├── postgres.yaml          # namespace db-lab, postgres, 접속 Secret
├── load.yaml              # 클러스터 안에서 Service 로 계속 요청을 보내는 pod
├── app/                   # APP_MODE(v1/v2/v3)로 동작이 바뀌는 node 앱
└── chart/
    ├── values.yaml        # appMode, migration.target
    ├── migrations/        # V1~V4 flyway SQL
    └── templates/
        ├── migration-configmap.yaml  # SQL → ConfigMap (pre-upgrade 훅, weight -1)
        ├── migration-job.yaml        # flyway migrate (pre-upgrade 훅, weight 0)
        ├── deployment.yaml           # preStop sleep, readinessProbe
        └── service.yaml
```

| 단계 | `migration.target` | `appMode` | 스키마 |
|---|---|---|---|
| 0 | 1 | v1 | name |
| 1 expand | 2 | v1 | name, full_name |
| 2 dual write | 2 | v2 | 동일 |
| 3 backfill | 3 | v2 | full_name 채움 |
| 4 switch | 3 | v3 | 동일 |
| 5 contract | 4 | v3 | full_name 만 |

## 준비
```bash
cd labs/db-migration
kubectl apply -f postgres.yaml
kubectl -n db-lab rollout status deploy/postgres

# minikube 안에 이미지 빌드 (pullPolicy: Never)
minikube image build -t user-app:1.0.0 app
```

## 0. 최초 설치
```bash
helm install user-app ./chart -n db-lab --wait
kubectl -n db-lab logs job/user-app-migrate   # flyway 로그 : V1 Success, V2~V4 Pending

# 다른 터미널에서 요청을 계속 보내며 지켜본다
kubectl apply -f load.yaml
kubectl -n db-lab logs -f load
# 09:43:54 POST 201 | GET {"mode":"v1","users":[...]} 200
```
- `kubectl port-forward svc/...` 는 쓰지 않는다 : Service 가 아니라 **pod 하나에 고정**되어서 배포 중 트래픽 분산을 볼 수 없고, 그 pod 가 죽으면 끊긴다

스키마 확인
```bash
kubectl -n db-lab exec deploy/postgres -- psql -U app -c '\d users'
kubectl -n db-lab exec deploy/postgres -- psql -U app -c 'select version, description from flyway_schema_history'
```

## 1~4. 단계별 배포
한 단계씩 실행하고, 매번 load 로그에 500 이 없는지, `\d users` 가 어떻게 바뀌는지 확인한다
```bash
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=2 --set appMode=v1   # 1 expand
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=2 --set appMode=v2   # 2 dual write
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=3 --set appMode=v2   # 3 backfill
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=3 --set appMode=v3   # 4 switch
```
- 2, 4 단계는 rolling 중에 `"mode":"v1"` 과 `"mode":"v2"` 응답이 섞인다 → 그래도 500 이 없다
- 1단계는 pod 템플릿이 안 바뀌어서 pod 교체 없이 마이그레이션만 실행된다

## 롤백 해보기 (contract 전)
```bash
helm history user-app -n db-lab
helm rollback user-app -n db-lab --wait   # 직전 revision(v2) 으로 : 정상 (스키마에 name 이 남아 있다)
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=3 --set appMode=v3   # 다시 v3
```

## 5. contract 와 롤백 불가 확인
```bash
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=4 --set appMode=v3   # 5 contract

# appMode=v2 였던 revision 번호를 찾아서 그쪽으로 롤백
for r in $(helm history user-app -n db-lab -o json | jq '.[].revision'); do
  echo "rev $r $(helm get values user-app -n db-lab --revision $r -o json)"
done
helm rollback user-app {v2 revision} -n db-lab --wait
```

[결과]
```
Rollback was a success! Happy Helming!        ← helm 은 성공
user-app-xxx   1/1 Running   v2                ← pod 도 전부 Ready
POST 500 | GET {"mode":"v2","error":"column \"name\" does not exist"} 500   ← 실제로는 전부 실패
```
- `helm rollback` 은 pre-rollback 훅만 실행 → flyway 가 돌지 않는다. 스키마는 V4 그대로
- readinessProbe(`/health`)는 DB 스키마를 확인하지 않으니 pod 는 Ready → **배포 도구는 정상이라고 보고한다**
- `helm get values --revision` 의 `migration.target` 도 믿으면 안 된다 : 값은 3 으로 되돌아가도 DB 는 V4 다 → 스키마 상태의 진실은 `flyway_schema_history`
- 복구 : roll-forward
  ```bash
  helm upgrade user-app ./chart -n db-lab --wait --set migration.target=4 --set appMode=v3
  ```

## 실습하며 만난 문제

[1. 종료 중인 옛 pod 가 백필 이후에도 옛 방식으로 썼다]
- 처음엔 node 가 SIGTERM 을 처리하지 않았다 (PID 1 은 기본 핸들러가 없다) → 옛 v1 pod 가 grace period 30초 동안 살아서 name 만 채운 행을 계속 썼다
- 그 사이 3단계 backfill 이 끝나 버려서, 백필 **이후** 에 full_name 이 빈 행이 90개 생겼다
- 5단계 V4 의 `SET NOT NULL` 이 실패 → PostgreSQL 은 DDL 도 트랜잭션이라 V4 전체가 롤백, helm 은 훅 실패로 앱 교체를 중단 → 데이터는 안전
- 교훈
  - backfill 은 "rollout 완료" 가 아니라 **옛 버전 writer 가 완전히 사라진 뒤** (비동기 worker, consumer, 배치 포함)
  - contract 에 `NOT NULL` 같은 제약을 걸어 두면 안전장치가 된다
  - 앱은 SIGTERM 을 처리해야 한다 (`app/src/server.js` 마지막 부분)

[2. pod 교체 순간 요청이 timeout]
- pod 종료와 Service endpoint 제거는 **동시에** 시작된다 → 이미 종료 중인 pod 로 요청이 가서 실패 (`000`)
- `preStop: sleep 3` 으로 endpoint 에서 빠질 시간을 준 뒤 SIGTERM 을 받게 했다 → 실패 0건

## 잘못된 방법 비교 : 한 번에 바꾸기
```bash
helm uninstall user-app -n db-lab
kubectl -n db-lab exec deploy/postgres -- psql -U app -c 'drop table users; drop table flyway_schema_history'

helm install user-app ./chart -n db-lab --wait                                             # v1, V1
helm upgrade user-app ./chart -n db-lab --wait --set migration.target=4 --set appMode=v3   # V2~V4 + v3 한 번에
```
- 마이그레이션이 먼저 실행 → rolling 이 끝날 때까지 남아 있는 v1 pod 요청이 500
- 이 상태에서는 롤백할 버전도 없다 (v1 은 name 이 필요한데 이미 지워졌다)

## 정리
```bash
helm uninstall user-app -n db-lab
kubectl delete -f load.yaml
kubectl delete -f postgres.yaml
```
