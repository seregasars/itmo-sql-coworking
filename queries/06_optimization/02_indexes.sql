-- 02_indexes.sql — три медленных запроса: замер «до», сравнение шести индексов, замер «после»
-- (практика 6, части 2–3). Нужна БД из 01_generate.sql. Работает несколько секунд.
--
-- Запуск:  docker compose exec -T db psql -X -a -U app -d coworking_lab6 < queries/06_optimization/02_indexes.sql

\set ON_ERROR_STOP on
SET client_min_messages = warning;
DROP INDEX IF EXISTS booking_starts_status_idx;   -- индекс из этой практики; «до» меряем без него

-- ============ «ДО»: индексы только из практики 2 ============

-- Запрос 1. Поиск по периоду: все брони за неделю
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, room_id, user_id, starts_at, ends_at, status FROM booking
WHERE starts_at >= '2026-10-05' AND starts_at < '2026-10-12';

-- Запрос 2. Статус + период: отменённые брони за октябрь
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, room_id, user_id, starts_at, cancelled_at FROM booking
WHERE status = 'cancelled' AND starts_at >= '2026-10-01' AND starts_at < '2026-11-01';

-- Запрос 3. Агрегат по помещению: число броней и сумма по каждой комнате за октябрь
EXPLAIN (ANALYZE, BUFFERS)
SELECT room_id, count(*) AS bookings, sum(total_price) AS total FROM booking
WHERE starts_at >= '2026-10-01' AND starts_at < '2026-11-01'
GROUP BY room_id;

-- ============ Сравнение индексов ============
-- Каждый индекс создаётся один, на нём 5 раз выполняются все три запроса, затем он удаляется.

CREATE TEMP TABLE result (no int, index_def text, size text, query int, ms numeric, buffers int, scan text);

CREATE FUNCTION pg_temp.measure(p_no int, p_def text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    queries text[] := ARRAY[
        $q$SELECT booking_id, room_id, user_id, starts_at, ends_at, status FROM booking
           WHERE starts_at >= '2026-10-05' AND starts_at < '2026-10-12'$q$,
        $q$SELECT booking_id, room_id, user_id, starts_at, cancelled_at FROM booking
           WHERE status = 'cancelled' AND starts_at >= '2026-10-01' AND starts_at < '2026-11-01'$q$,
        $q$SELECT room_id, count(*), sum(total_price) FROM booking
           WHERE starts_at >= '2026-10-01' AND starts_at < '2026-11-01' GROUP BY room_id$q$];
    plan jsonb; times numeric[]; size text := '';
BEGIN
    IF p_def <> '' THEN
        EXECUTE 'CREATE INDEX candidate ON booking ' || p_def;
        size := pg_size_pretty(pg_relation_size('candidate'));
    END IF;
    FOR q IN 1..3 LOOP
        times := '{}';
        FOR i IN 1..5 LOOP
            EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || queries[q] INTO plan;
            times := times || (plan #>> '{0,Execution Time}')::numeric;
        END LOOP;
        INSERT INTO result
        SELECT p_no, p_def, size, q, (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY t) FROM unnest(times) AS t),
               (plan #>> '{0,Plan,Shared Hit Blocks}')::int + (plan #>> '{0,Plan,Shared Read Blocks}')::int,
               (SELECT x #>> '{}' FROM jsonb_path_query(plan, '$.**."Node Type"') AS x
                WHERE x #>> '{}' LIKE '%Scan' AND x #>> '{}' <> 'Bitmap Index Scan' LIMIT 1);
    END LOOP;
    IF p_def <> '' THEN DROP INDEX candidate; END IF;
END $$;

\o /dev/null
SELECT pg_temp.measure(0, '');
SELECT pg_temp.measure(1, '(starts_at)');
SELECT pg_temp.measure(2, '(status, starts_at)');
SELECT pg_temp.measure(3, '(starts_at, status)');
SELECT pg_temp.measure(4, '(starts_at) WHERE status = ''cancelled''');
SELECT pg_temp.measure(5, '(starts_at) INCLUDE (room_id, total_price)');
SELECT pg_temp.measure(6, 'USING brin (starts_at) WITH (pages_per_range = 32)');
\o

-- мс — медиана из 5 запусков, buffers — сколько страниц по 8 КБ прочитано
SELECT no, index_def, size,
       max(round(ms, 1)) FILTER (WHERE query = 1) AS q1_ms, max(buffers) FILTER (WHERE query = 1) AS q1_buf, max(scan) FILTER (WHERE query = 1) AS q1_scan,
       max(round(ms, 1)) FILTER (WHERE query = 2) AS q2_ms, max(buffers) FILTER (WHERE query = 2) AS q2_buf, max(scan) FILTER (WHERE query = 2) AS q2_scan,
       max(round(ms, 1)) FILTER (WHERE query = 3) AS q3_ms, max(buffers) FILTER (WHERE query = 3) AS q3_buf, max(scan) FILTER (WHERE query = 3) AS q3_scan
FROM result GROUP BY no, index_def, size ORDER BY no;

-- ============ «ПОСЛЕ»: оставляем индекс № 3, он ускоряет все три запроса ============

CREATE INDEX booking_starts_status_idx ON booking (starts_at, status);

-- Запрос 1
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, room_id, user_id, starts_at, ends_at, status FROM booking
WHERE starts_at >= '2026-10-05' AND starts_at < '2026-10-12';

-- Запрос 2
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, room_id, user_id, starts_at, cancelled_at FROM booking
WHERE status = 'cancelled' AND starts_at >= '2026-10-01' AND starts_at < '2026-11-01';

-- Запрос 3
EXPLAIN (ANALYZE, BUFFERS)
SELECT room_id, count(*) AS bookings, sum(total_price) AS total FROM booking
WHERE starts_at >= '2026-10-01' AND starts_at < '2026-11-01'
GROUP BY room_id;

-- Когда индекс не поможет: тот же запрос 1, но за 10 месяцев из 11 — планировщик сам выбирает Seq Scan
EXPLAIN (ANALYZE, BUFFERS)
SELECT booking_id, room_id, user_id, starts_at, ends_at, status FROM booking
WHERE starts_at >= '2026-02-01' AND starts_at < '2026-12-01';
