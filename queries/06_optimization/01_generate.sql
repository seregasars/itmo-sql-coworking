-- 01_generate.sql — отдельная БД coworking_lab6 и 1 000 000 броней (практика 6, часть 1).
--
-- Запуск:  docker compose exec -T db psql -X -U app -d coworking < queries/06_optimization/01_generate.sql
-- Убрать:  docker compose exec db psql -U app -d coworking -c 'DROP DATABASE coworking_lab6 WITH (FORCE)'
--
-- Объём взят из требований: 20 локаций × 30 комнат × ~5 броней в день ≈ 1 млн броней в год.

\set ON_ERROR_STOP on
DROP DATABASE IF EXISTS coworking_lab6 WITH (FORCE);
CREATE DATABASE coworking_lab6;
ALTER DATABASE coworking_lab6 SET timezone = 'Europe/Moscow';
\connect coworking_lab6
\set QUIET on
\i /sql/schema.sql
\set QUIET off
\timing on

SELECT setseed(0.42);            -- одинаковые «случайные» данные при каждом запуске

INSERT INTO location (name, address)
SELECT 'Локация ' || n, 'ул. Примерная, ' || n FROM generate_series(1, 20) AS n;

INSERT INTO room (location_id, code, kind, capacity, price_per_hour)
SELECT (n - 1) / 30 + 1, 'R' || lpad(((n - 1) % 30 + 1)::text, 2, '0'), 'meeting', 2 + n % 10, 500 + 100 * (n % 16)
FROM generate_series(1, 600) AS n;

INSERT INTO app_user (email, full_name)
SELECT 'user' || n || '@test.local', 'Пользователь ' || n FROM generate_series(1, 20000) AS n;

-- n-я бронь: комната n % 600, слот n / 600. В дне 5 слотов по 2,5 часа (с 08:00), бронь занимает
-- 1–2,5 часа от начала слота, поэтому брони одной комнаты не пересекаются и EXCLUDE доволен.
-- «Сегодня» — 15.12.2026: прошлые брони завершены, отменены или просрочены, будущие активны.
-- Строки вставляются в порядке создания брони (за 0–14 дней до начала), как это было бы в жизни.
INSERT INTO booking (room_id, user_id, starts_at, ends_at, attendees, status, total_price, created_at, cancelled_at)
SELECT room_id, user_id, starts_at, starts_at + hours * interval '1 hour', attendees, status,
       hours * (500 + 100 * (room_id % 16)), created_at,
       CASE WHEN status = 'cancelled' THEN created_at + interval '1 hour' END
FROM (
    SELECT n, room_id, user_id, starts_at, hours, attendees, starts_at - lead AS created_at,
           CASE WHEN starts_at < '2026-12-15' THEN CASE WHEN r < 0.80 THEN 'completed' WHEN r < 0.92 THEN 'cancelled' ELSE 'expired' END
                                              ELSE CASE WHEN r < 0.75 THEN 'confirmed' WHEN r < 0.90 THEN 'pending' ELSE 'cancelled' END
           END AS status
    FROM (
        SELECT n,
               n % 600 + 1                                     AS room_id,
               1 + floor(random() * 20000)::int                AS user_id,
               timestamptz '2026-02-01 08:00+03' + (n / 600 / 5) * interval '1 day'
                                                 + (n / 600 % 5) * interval '150 minutes' AS starts_at,
               (2 + floor(random() * 4))::numeric / 2          AS hours,      -- 1; 1,5; 2; 2,5
               1 + floor(random() * 2)::int                    AS attendees,
               random() ^ 2 * interval '14 days'               AS lead,
               random()                                        AS r
        FROM generate_series(0, 999999) AS n
    ) AS raw
) AS b
ORDER BY created_at;

VACUUM ANALYZE;      -- ANALYZE — статистика для планировщика, VACUUM — карта видимости для Index Only Scan
\timing off

SELECT count(*) AS bookings, min(starts_at) AS first, max(starts_at) AS last,
       pg_size_pretty(pg_relation_size('booking')) AS table_size,
       pg_size_pretty(pg_indexes_size('booking'))  AS indexes_size
FROM booking;
SELECT status, count(*), round(count(*) * 100.0 / sum(count(*)) OVER (), 1) AS pct FROM booking GROUP BY status ORDER BY 2 DESC;
SELECT attname, n_distinct, round(correlation::numeric, 3) AS correlation
FROM pg_stats WHERE tablename = 'booking' AND attname IN ('starts_at', 'status', 'room_id') ORDER BY 1;
