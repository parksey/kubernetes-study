-- [expand] 새 컬럼 추가. 기존 v1 앱은 full_name 을 모르니 nullable 이어야 한다
ALTER TABLE users ADD COLUMN full_name TEXT;
-- v3 앱은 name 을 안 쓰므로 NOT NULL 을 미리 풀어둔다 (안 풀면 v3 의 INSERT 가 실패)
ALTER TABLE users ALTER COLUMN name DROP NOT NULL;
