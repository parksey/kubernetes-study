-- [migrate] 기존 데이터를 새 컬럼으로 복사
-- 실제 대용량 테이블이면 한 번에 UPDATE 하지 말고 id 범위로 나눠서 (lock, replication lag 방지)
UPDATE users SET full_name = name WHERE full_name IS NULL;
