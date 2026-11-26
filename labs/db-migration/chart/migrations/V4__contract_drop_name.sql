-- [contract] 옛 컬럼 삭제. 이 시점 이후로는 name 을 쓰는 v1, v2 로 롤백할 수 없다
ALTER TABLE users DROP COLUMN name;
ALTER TABLE users ALTER COLUMN full_name SET NOT NULL;
