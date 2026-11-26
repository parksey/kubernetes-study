# DB 스키마 변경과 배포, 롤백
앱은 되돌리기 쉽지만 DB는 되돌리기 어렵다

```
앱(pod)   : stateless → 이전 이미지로 바꾸면 끝 (rollout undo, helm rollback, git revert)
DB        : stateful  → 스키마는 되돌려도, 그 사이 쌓인 데이터는 어떻게?
```
- [배포 전략](10-k8s-deploy-strategy.md)의 Rolling, Canary, Blue-Green은 모두 **v1과 v2가 같은 DB를 동시에 쓰는 시간**이 있다
- 그래서 핵심 질문은 하나다 : **"지금 스키마에서 v1도, v2도 정상 동작하는가?"**

## 문제 상황
`users.name` 컬럼을 `full_name`으로 바꾸고 싶다

[한 번에 바꾸면]
```
1. 마이그레이션  ALTER TABLE users RENAME COLUMN name TO full_name;
2. 앱 배포       v1 → v2 (rolling)
```

```
t1  스키마 변경 완료        v1 v1 v1   ← 전부 에러 (column "name" does not exist)
t2  rolling 중              v1 v1 v2   ← v1 은 에러, v2 만 정상
t3                          v2 v2 v2   ← 정상
```
- 순서를 바꿔 앱을 먼저 배포해도 똑같다 (v2가 `full_name`을 못 찾는다)
- 카나리로 10%만 보내도 **스키마는 100%에 적용**되니 v1 90%가 전부 깨진다 → 카나리가 DB 변경을 보호해주지 못한다
- 롤백 : 앱을 v1으로 되돌려도 컬럼 이름은 이미 바뀌었다 → 롤백도 실패

## 원칙
1. **스키마 변경과 앱 배포를 분리한다** : 한 배포에 둘을 묶지 않는다
2. **모든 스키마는 직전 앱 버전과 호환된다** (backward compatible) : 추가만 하고, 삭제와 변경은 나중에
3. **DB는 되돌리지 않고 앞으로 고친다** (roll-forward) : down 마이그레이션은 데이터를 잃을 수 있다
4. **파괴적 변경(삭제)은 마지막에, 따로** : 롤백할 일이 없다고 확신할 때

## Expand and Contract (Parallel Change)
한 번에 바꾸는 대신 **늘렸다가(expand) → 옮기고(migrate) → 줄인다(contract)**

| 단계 | 스키마 | 앱 | 동시에 떠 있는 버전 | 앱 롤백 가능? |
|---|---|---|---|---|
| 0 | `name` | v1 : name 읽기/쓰기 | v1 | - |
| 1 expand | `name`, `full_name`(nullable) 추가 | v1 그대로 | v1 | O (스키마만 바뀜, v1 은 full_name 을 모른다) |
| 2 dual write | 동일 | v2 : **둘 다 쓰고** full_name 우선 읽기 | v1 + v2 | O (v1 이 쓰는 name 도 계속 채워진다) |
| 3 backfill | 기존 행의 full_name 채우기 | v2 | v2 | O |
| 4 switch | 동일 | v3 : full_name 만 읽기/쓰기 | v2 + v3 | O (v2 는 둘 다 읽을 수 있다) |
| 5 contract | `name` 삭제 | v3 | v3 | **X** (v1, v2 는 name 이 필요하다) |

- 각 단계는 **별개 배포**다. 단계 사이에 며칠씩 지켜봐도 된다
- 2단계의 dual write가 핵심 : v2로 쓴 데이터를 v1이 읽어도 문제가 없어야 롤백이 된다
- backfill은 **모든 writer가 dual write를 한 뒤에** : v1이 남아 있는 동안 백필하면, 그 뒤에 v1이 쓴 행은 full_name이 비어 있다
- 5단계 contract 이후의 롤백은 "앱 롤백"이 아니라 "새로 고쳐서 배포(roll-forward)"다

[다른 변경도 같은 패턴]

| 변경 | expand | contract |
|---|---|---|
| 컬럼 이름 변경 | 새 컬럼 추가 + dual write + backfill | 옛 컬럼 삭제 |
| 컬럼 타입 변경 (int → bigint) | 새 타입 컬럼 추가 | 옛 컬럼 삭제 |
| NOT NULL 추가 | 앱이 항상 값을 넣도록 먼저 배포 + backfill | 제약 추가 |
| 테이블 분리 | 새 테이블 + dual write | 옛 테이블 삭제 |
| 컬럼 삭제 | 앱에서 사용 중단 먼저 배포 | 컬럼 삭제 |

## 버저닝
버전이 **세 개**로 따로 움직인다

| 대상 | 예시 | 어디에 기록 |
|---|---|---|
| 앱 버전 | `1.4.0`, 이미지 태그 `user-app:1.4.0` 또는 git sha | 이미지 태그, Chart `appVersion` |
| 배포 단위 버전 | chart `0.3.0`, helm revision 7, argoCD sync 이력 | Chart `version`, helm history, git |
| 스키마 버전 | `V3__backfill_full_name.sql` | DB 안의 이력 테이블 (`flyway_schema_history`) |

- 앱과 chart는 **git과 레지스트리에** 있어서 언제든 이전 것을 다시 꺼낼 수 있다
- 스키마 버전은 **DB 안에** 있다 → 이전 상태로 돌아가려면 역방향 SQL을 실행해야 하고, 데이터는 되살릴 수 없다
- 그래서 "앱 버전 N은 스키마 버전 몇~몇에서 동작한다"는 **호환 범위**를 의식해야 한다

```
           스키마 V1   V2   V3   V4
앱 v1         O       O    O    X
앱 v2         X       O    O    X
앱 v3         X       O*   O    O     * 백필 전 데이터는 full_name 이 비어 있다
```
- 배포 가능한 조합 = 이 표에서 **옆 칸으로 한 칸씩만** 움직이는 것

[SemVer로 표현하면]
- MAJOR : 하위 호환이 깨지는 변경 (contract 포함) → 롤백 불가 지점
- MINOR : 기능 추가 (expand)
- PATCH : 버그 수정

## 마이그레이션 도구
마이그레이션 SQL을 파일로 버전 관리하고, DB에 어디까지 적용했는지 기록하는 도구

| 도구 | 특징 |
|---|---|
| Flyway | `V{n}__설명.sql` 파일 순서대로 적용. 단순. undo 는 유료 |
| Liquibase | XML/YAML/SQL changelog, rollback 정의 가능 |
| Atlas | 원하는 스키마를 선언하면 차이를 계산 (Terraform 처럼) |
| golang-migrate, Prisma, Alembic, Django | 언어/프레임워크에 붙어 있는 도구 |

[동작]
```
flyway_schema_history
| version | description        | checksum | success |
| 1       | create users       | 12345    | true    |
| 2       | expand add full... | 67890    | true    |

새 배포 → 파일 V1~V4 중 history 에 없는 V3, V4 만 순서대로 실행
```
- 이미 적용한 파일을 수정하면 checksum이 달라져 실패한다 → **적용된 마이그레이션은 고치지 말고 새 파일로**
- 동시에 두 곳에서 실행하면 DB lock으로 하나만 진행한다

## k8s에서 마이그레이션 실행 위치

| 위치 | 장점 | 문제 |
|---|---|---|
| 앱 시작 시 (Spring `flyway.enabled`) | 설정 간단 | replica 3개가 동시에 실행, 실패하면 pod 가 CrashLoop, 롤링 중에 스키마가 바뀐다 |
| initContainer | 앱보다 먼저 실행 | replica 수만큼 실행, 앱 pod 가 재시작될 때마다 실행 |
| **Job (helm pre-upgrade 훅, argoCD PreSync 훅)** | 배포당 1번, 실패하면 배포 중단 | 훅 동작을 이해해야 한다 |
| CI 파이프라인 단계 | 배포와 완전히 분리 | 클러스터 안 DB 에 접근 경로 필요 |

- 보통 **Job + 훅**을 쓴다 : 마이그레이션 실패 → 앱 pod 교체가 시작되지 않는다
- argoCD는 helm 훅 annotation(`helm.sh/hook: pre-upgrade`)을 PreSync 훅으로 인식한다

[helm rollback 주의]
```
helm upgrade   → pre-upgrade 훅 실행 → 마이그레이션 O
helm rollback  → pre-rollback 훅만 실행 → 마이그레이션 X, 스키마는 그대로
```
- `helm rollback`은 **k8s 리소스만** 이전 revision으로 되돌린다. DB는 모른다
- argoCD에서 이전 커밋으로 되돌려도 마찬가지 : flyway는 "이미 적용된 버전보다 낮은 파일"을 되돌리지 않는다
- 실습에서 확인 : contract 후 rollback → `Rollback was a success!`, pod 전부 Ready, 그런데 요청은 전부 500
  - readinessProbe 는 스키마 호환을 모른다 → **배포 도구의 "성공"을 믿지 말고 에러율 지표로 판단**

## 롤백 시나리오별 대응

| 상황 | 대응 |
|---|---|
| expand 후 앱에 버그 | 앱만 롤백. 추가된 컬럼은 그냥 둔다 (v1 은 모른다) |
| dual write 중 앱에 버그 | 앱만 롤백. name 도 계속 채워졌으니 v1 정상 |
| backfill 이 잘못됨 | 백필을 다시 하는 새 마이그레이션 (roll-forward) |
| contract 후 문제 | 앱 롤백 불가 → 수정 버전을 빠르게 배포. 최악이면 백업/PITR 복구 |
| 마이그레이션 자체가 중간에 실패 | 트랜잭션 DDL 을 지원하는 DB(PostgreSQL)는 자동 롤백, MySQL 은 DDL 이 자동 커밋이라 반쯤 적용될 수 있다 → 한 파일에 DDL 하나씩 |

[down 마이그레이션을 쓰지 않는 이유]
```
up   : ALTER TABLE users DROP COLUMN name;
down : ALTER TABLE users ADD COLUMN name TEXT;   ← 컬럼은 돌아오지만 데이터는 비어 있다
```
- 되돌릴 수 있는 변경(expand)은 굳이 되돌릴 필요가 없고
- 되돌려야 하는 변경(contract)은 down 으로도 데이터를 살리지 못한다
- → 그래서 **되돌릴 필요가 없게 단계를 나눈다**가 정답

## 카나리와 DB
- 카나리는 **트래픽**을 나눌 뿐, DB는 하나다 → 스키마는 항상 v1, v2 모두와 호환되어야 한다
- v2가 새로 쓴 데이터를 v1이 읽는다 : 카나리 사용자 A가 v2로 저장 → 다음 요청이 v1로 가서 조회 → v1 이 깨지면 안 된다
  - 그래서 dual write, 그리고 새 필드는 nullable 또는 기본값
- 사용자가 v1, v2를 오가지 않게 sticky routing (Istio 헤더/쿠키 기반 분기)을 쓰기도 한다
- 카나리 실패 판단 지표에 **DB 지표**도 넣는다 : 쿼리 에러율, slow query, lock wait
- 메시지 큐 이벤트 포맷도 같은 문제 : v2가 발행한 이벤트를 v1 consumer가 읽을 수 있어야 한다

## 운영 DB에서 위험한 DDL
스키마가 맞아도, **바꾸는 순간** 서비스가 멈출 수 있다

| 작업 | 위험 | 대안 |
|---|---|---|
| 큰 테이블에 `ALTER TABLE` | 테이블 lock → 그동안 쿼리 대기 | PostgreSQL : `lock_timeout` 설정 / MySQL : gh-ost, pt-online-schema-change |
| 인덱스 생성 | 쓰기 lock | PostgreSQL : `CREATE INDEX CONCURRENTLY` / MySQL : `ALGORITHM=INPLACE` |
| 대량 UPDATE (backfill) | 긴 트랜잭션, replica lag | id 범위로 나눠 배치 실행 |
| NOT NULL + DEFAULT 추가 | 오래된 버전에서 테이블 재작성 | PostgreSQL 11+ 는 즉시. 버전 확인 |

## Strangler Fig 전환과의 연결
레거시 → 신규 시스템 전환도 같은 문제를 **DB 두 개**로 푸는 것

| 단계 | 방법 |
|---|---|
| 데이터 동기화 | dual write (앱이 양쪽에 씀) 또는 CDC (Debezium 으로 레거시 DB 변경을 신규 DB 로 복제) |
| 정합성 검증 | 같은 요청을 양쪽에 보내 응답 비교 (shadow), 배치로 건수/합계 대사 |
| 원본(source of truth) 전환 | 레거시가 원본 → 신규가 원본으로 바꾸고, 역방향 동기화로 레거시도 유지 (롤백 대비) |
| 레거시 제거 | contract 와 같다. 이후 롤백 불가 |

- 롤백 계획의 핵심 = **"원본을 신규로 바꾼 뒤에도 레거시 데이터가 최신인가?"** (역방향 동기화)

## 실습
[labs/db-migration](../labs/db-migration/README.md) : helm 훅 + flyway 로 expand-contract 를 단계별로 배포하고, contract 후 롤백하면 앱이 깨지는 것을 확인
