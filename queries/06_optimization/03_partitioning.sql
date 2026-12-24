-- 03_partitioning.sql — booking, разбитая по месяцам, и отсечение партиций (практика 6, часть 4).
--
-- Запуск:  docker compose exec -T db psql -X -a -U app -d coworking_lab6 < queries/06_optimization/03_partitioning.sql

\set ON_ERROR_STOP on
SET client_min_messages = warning;
DROP TABLE IF EXISTS booking_part;

-- Ключ партиционирования обязан входить в PRIMARY KEY, поэтому (booking_id, starts_at), а не booking_id.
CREATE TABLE booking_part (
    LIKE booking INCLUDING DEFAULTS INCLUDING CONSTRAINTS,
    PRIMARY KEY (booking_id, starts_at)
) PARTITION BY RANGE (starts_at);

-- По партиции на месяц: booking_part_2026_02 ... booking_part_2026_12.
-- EXCLUDE в PostgreSQL 16 нельзя объявить на всей секционированной таблице, только на каждой партиции.
DO $$
DECLARE m timestamptz; part text;
BEGIN
    FOR m IN SELECT generate_series(timestamptz '2026-02-01', '2026-12-01', '1 month') LOOP
        part := 'booking_part_' || to_char(m, 'YYYY_MM');
        EXECUTE format('CREATE TABLE %I PARTITION OF booking_part FOR VALUES FROM (%L) TO (%L)', part, m, m + interval '1 month');
        EXECUTE format('ALTER TABLE %I ADD EXCLUDE USING gist (room_id WITH =, tstzrange(starts_at, ends_at) WITH &&)
                        WHERE (status IN (''pending'', ''confirmed''))', part);
    END LOOP;
END $$;
CREATE TABLE booking_part_default PARTITION OF booking_part DEFAULT;   -- всё, что не попало в месяцы

INSERT INTO booking_part SELECT * FROM booking;
VACUUM ANALYZE booking_part;

SELECT c.relname AS partition, pg_get_expr(c.relpartbound, c.oid) AS bounds, c.reltuples::int AS rows
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'booking_part'::regclass ORDER BY 1;

-- 1. Pruning: условие на один месяц — читается одна партиция из двенадцати
EXPLAIN (ANALYZE, BUFFERS)
SELECT room_id, count(*) AS bookings, sum(total_price) AS total FROM booking_part
WHERE starts_at >= '2026-10-01' AND starts_at < '2026-11-01'
GROUP BY room_id;

-- 2. То же самое с выключенным отсечением — для сравнения
SET enable_partition_pruning = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT room_id, count(*) AS bookings, sum(total_price) AS total FROM booking_part
WHERE starts_at >= '2026-10-01' AND starts_at < '2026-11-01'
GROUP BY room_id;
RESET enable_partition_pruning;

-- 3. Условия на starts_at нет — отсекать нечего, читаются все партиции
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, starts_at, status FROM booking_part WHERE booking_id = 500000;

-- 4. Удаление старого месяца: DELETE против DROP партиции (оба откатываем)
\timing on
BEGIN;
DELETE FROM booking_part WHERE starts_at < '2026-03-01';
ROLLBACK;
BEGIN;
DROP TABLE booking_part_2026_02;
ROLLBACK;
\timing off
