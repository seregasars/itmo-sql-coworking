-- 00_setup.sql — отдельная БД coworking_lab5 для опытов с конкурентным доступом (практика 5).
--
-- Опыты требуют COMMIT в двух сессиях, поэтому «всё в одной транзакции + ROLLBACK», как в практиках
-- 1–3, не подходит. Чтобы не засорять основную БД, схема разворачивается во второй базе.
--
-- Запуск:  docker compose exec -T db psql -X -U app -d coworking < queries/05_concurrency/00_setup.sql
-- Убрать:  docker compose exec db psql -U app -d coworking -c 'DROP DATABASE coworking_lab5 WITH (FORCE)'

\set ON_ERROR_STOP on
DROP DATABASE IF EXISTS coworking_lab5 WITH (FORCE);
CREATE DATABASE coworking_lab5;
\connect coworking_lab5
\set QUIET on
\i /sql/schema.sql

-- booking_plain — та же бронь, но БЕЗ exclusion constraint: на ней видно, что происходит,
-- когда пересечения проверяет только приложение (и как это чинит SELECT ... FOR UPDATE).
-- LIKE ... INCLUDING CONSTRAINTS копирует CHECK-и; EXCLUDE пришёл бы только с INCLUDING INDEXES.
CREATE TABLE booking_plain (
    LIKE booking INCLUDING DEFAULTS INCLUDING IDENTITY INCLUDING CONSTRAINTS,
    PRIMARY KEY (booking_id),
    FOREIGN KEY (room_id) REFERENCES room (room_id)     ON DELETE RESTRICT,
    FOREIGN KEY (user_id) REFERENCES app_user (user_id) ON DELETE RESTRICT
);
CREATE INDEX booking_plain_room_starts_idx ON booking_plain (room_id, starts_at);
CREATE INDEX booking_plain_user_idx        ON booking_plain (user_id);

INSERT INTO location (name, address) VALUES ('Центр', 'ул. Ломоносова, 9');
-- Комнаты 1 (A101) и 2 (A102) используются в сценариях, остальные нужны нагрузочному тесту.
INSERT INTO room (location_id, code, kind, capacity, price_per_hour)
SELECT 1, 'A' || (100 + n), 'meeting', 8, 1000
FROM generate_series(1, 200) AS n;
-- Пользователи 1 (Алиса) и 2 (Боб) — участники сценариев, остальные — для нагрузочного теста.
INSERT INTO app_user (email, full_name) VALUES ('alice@test.local', 'Алиса'), ('bob@test.local', 'Боб');
INSERT INTO app_user (email, full_name)
SELECT 'user' || n || '@test.local', 'Пользователь ' || n
FROM generate_series(3, 100) AS n;

-- Пары активных броней одной комнаты, пересекающиеся по времени (должно быть пусто — BR-1).
-- b начинается не раньше a, но до её окончания; такое условие, в отличие от tstzrange && tstzrange,
-- использует индекс (room_id, starts_at) и не сравнивает все брони комнаты попарно.
CREATE VIEW double_bookings AS
SELECT 'booking_plain' AS source, a.booking_id AS first_id, b.booking_id AS second_id, a.room_id
FROM booking_plain a
JOIN booking_plain b ON b.room_id = a.room_id
                    AND (b.starts_at, b.booking_id) > (a.starts_at, a.booking_id)
                    AND b.starts_at < a.ends_at
WHERE a.status IN ('pending', 'confirmed') AND b.status IN ('pending', 'confirmed')
UNION ALL
SELECT 'booking', a.booking_id, b.booking_id, a.room_id
FROM booking a
JOIN booking b ON b.room_id = a.room_id
              AND (b.starts_at, b.booking_id) > (a.starts_at, a.booking_id)
              AND b.starts_at < a.ends_at
WHERE a.status IN ('pending', 'confirmed') AND b.status IN ('pending', 'confirmed');

ANALYZE;
\echo 'coworking_lab5 готова'
SELECT (SELECT count(*) FROM room) AS rooms, (SELECT count(*) FROM app_user) AS users;
