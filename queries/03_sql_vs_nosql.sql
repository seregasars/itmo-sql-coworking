-- queries/03_sql_vs_nosql.sql — живое сравнение реляционной и документной модели (практика 3).
--
-- Сценарий: журнал событий бронирования.
--   * реляционная модель — таблицы booking / room / location / booking_event из schema.sql;
--   * документная модель — эмулируем коллекцию MongoDB временной таблицей booking_doc(doc JSONB):
--     одна строка = один документ брони с вложенным массивом событий и копиями полей комнаты/локации.
-- На одних и тех же данных выполняем одни и те же запросы в обеих моделях и смотрим на разницу.
--
-- Запуск:  docker compose exec -T db psql -U app -d coworking -a < queries/03_sql_vs_nosql.sql
-- Всё в одной транзакции с ROLLBACK в конце — БД остаётся чистой.

\set ON_ERROR_ROLLBACK on
BEGIN;

-- ######################################################################
-- 0. Демо-данные: 2 локации, 3 комнаты, 3 пользователя, 93 брони за март 2027
-- ######################################################################
INSERT INTO location (name, address) VALUES
    ('Демо-Центр', 'Москва, Тверская ул., 7'),
    ('Демо-Сити',  'Москва, Пресненская наб., 12');

INSERT INTO room (location_id, code, capacity, price_per_hour)
SELECT l.location_id, v.code, v.capacity, v.price
FROM location l
JOIN (VALUES ('Демо-Центр', 'A101', 6, 1500),
             ('Демо-Центр', 'A102', 4, 1200),
             ('Демо-Сити',  'S201', 10, 2500)) AS v (loc, code, capacity, price) ON v.loc = l.name;

INSERT INTO app_user (email, full_name) VALUES
    ('demo1@test.local', 'Анна'), ('demo2@test.local', 'Борис'), ('demo3@test.local', 'Вера');

-- Каждый день марта в каждой комнате бронь 10:00–12:00 (пересечений нет).
-- Каждая 5-я бронь отменена, каждая 7-я — просрочена (не оплачена), остальные завершены.
WITH u AS (
    SELECT array_agg(user_id ORDER BY user_id) AS ids FROM app_user WHERE email LIKE 'demo_@test.local'
), s AS (
    SELECT r.room_id, r.price_per_hour, g.d::date AS d,
           row_number() OVER (ORDER BY r.room_id, g.d) AS n
    FROM room r
    JOIN location l USING (location_id)
    CROSS JOIN generate_series(timestamp '2027-03-01', timestamp '2027-03-31', interval '1 day') AS g (d)
    WHERE l.name LIKE 'Демо-%'
)
INSERT INTO booking (room_id, user_id, starts_at, ends_at, status, total_price, created_at, cancelled_at)
SELECT s.room_id,
       u.ids[s.n % 3 + 1],
       (s.d + time '10:00') AT TIME ZONE 'Europe/Moscow',
       (s.d + time '12:00') AT TIME ZONE 'Europe/Moscow',
       CASE WHEN s.n % 5 = 0 THEN 'cancelled' WHEN s.n % 7 = 0 THEN 'expired' ELSE 'completed' END,
       s.price_per_hour * 2,
       ((s.d - 3) + time '09:00') AT TIME ZONE 'Europe/Moscow',
       CASE WHEN s.n % 5 = 0 THEN ((s.d - 1) + time '18:00') AT TIME ZONE 'Europe/Moscow' END
FROM s, u;

CREATE TEMP VIEW demo_booking AS
SELECT b.* FROM booking b JOIN room r USING (room_id) JOIN location l USING (location_id)
WHERE l.name LIKE 'Демо-%';

-- События: created → paid → cancelled | completed;  у просроченных: created → expired.
INSERT INTO booking_event (booking_id, event_no, event_type, payload, created_at)
SELECT booking_id, 1, 'created', '{}', created_at FROM demo_booking
UNION ALL
SELECT booking_id, 2, 'paid', jsonb_build_object('provider', 'yookassa', 'amount', total_price),
       created_at + interval '5 minutes'
FROM demo_booking WHERE status <> 'expired'
UNION ALL
SELECT booking_id, 2, 'expired', '{}', created_at + interval '15 minutes'
FROM demo_booking WHERE status = 'expired'
UNION ALL
SELECT booking_id, 3, 'cancelled', jsonb_build_object('reason', 'планы изменились', 'by', 'user'), cancelled_at
FROM demo_booking WHERE status = 'cancelled'
UNION ALL
SELECT booking_id, 3, 'completed', '{}', ends_at
FROM demo_booking WHERE status = 'completed';

-- Аномалия для запроса 4: оплата пришла уже после того, как бронь просрочилась.
INSERT INTO booking_event (booking_id, event_no, event_type, payload, created_at)
SELECT booking_id, 3, 'paid', '{"provider": "yookassa", "note": "оплата после истечения"}',
       created_at + interval '20 minutes'
FROM demo_booking WHERE status = 'expired' ORDER BY booking_id LIMIT 1;

SELECT status, count(*) FROM demo_booking GROUP BY status ORDER BY status;
SELECT count(*) AS events FROM booking_event JOIN demo_booking USING (booking_id);


-- ######################################################################
-- Документная модель: те же данные как «коллекция» документов брони
-- ######################################################################
CREATE TEMP TABLE booking_doc (doc JSONB NOT NULL);

INSERT INTO booking_doc (doc)
SELECT jsonb_build_object(
           '_id',    b.booking_id,
           'user',   jsonb_build_object('id', u.user_id, 'email', u.email),
           'room',   jsonb_build_object('id', r.room_id, 'code', r.code, 'location', l.name),
           'period', jsonb_build_object('from', b.starts_at, 'to', b.ends_at),
           'status', b.status,
           'events', (SELECT jsonb_agg(jsonb_build_object('no', e.event_no, 'type', e.event_type,
                                                          'at', e.created_at) || e.payload
                                       ORDER BY e.event_no)
                      FROM booking_event e WHERE e.booking_id = b.booking_id))
FROM demo_booking b
JOIN room r USING (room_id)
JOIN location l USING (location_id)
JOIN app_user u USING (user_id);

-- Так выглядит один документ (отменённая бронь):
SELECT (doc ->> '_id')::bigint AS demo_id FROM booking_doc
WHERE doc ->> 'status' = 'cancelled' ORDER BY 1 LIMIT 1 \gset
SELECT jsonb_pretty(doc) AS document FROM booking_doc WHERE (doc ->> '_id')::bigint = :demo_id;


-- ######################################################################
-- Запрос 1. История конкретной брони
-- ######################################################################
-- SQL: чтение по первичному ключу (booking_id, event_no), без JOIN
SELECT event_no, event_type, created_at, payload
FROM booking_event WHERE booking_id = :demo_id ORDER BY event_no;

-- Документ: один документ, разворачиваем массив events
-- (MongoDB: db.bookings.findOne({ _id: <id> }, { events: 1 }))
SELECT e ->> 'no' AS event_no, e ->> 'type' AS event_type, e ->> 'at' AS created_at
FROM booking_doc d, jsonb_array_elements(d.doc -> 'events') AS e
WHERE (d.doc ->> '_id')::bigint = :demo_id;


-- ######################################################################
-- Запрос 2. Последние 5 событий по броням пользователя
-- ######################################################################
-- SQL: нужен JOIN с booking, чтобы узнать владельца
SELECT e.booking_id, e.event_type, e.created_at
FROM booking_event e
JOIN booking b USING (booking_id)
JOIN app_user u USING (user_id)
WHERE u.email = 'demo1@test.local'
ORDER BY e.created_at DESC, e.booking_id DESC
LIMIT 5;

-- Документ: владелец лежит в самом документе — JOIN не нужен
SELECT (d.doc ->> '_id')::bigint AS booking_id, e ->> 'type' AS event_type, (e ->> 'at')::timestamptz AS created_at
FROM booking_doc d, jsonb_array_elements(d.doc -> 'events') AS e
WHERE d.doc -> 'user' ->> 'email' = 'demo1@test.local'
ORDER BY 3 DESC, 1 DESC
LIMIT 5;


-- ######################################################################
-- Запрос 3. Отчёт: отмены и просрочки по локациям за март 2027
-- ######################################################################
-- SQL: три JOIN (событие → бронь → комната → локация) + GROUP BY
SELECT l.name AS location,
       count(DISTINCT e.booking_id)                       AS bookings,
       count(*) FILTER (WHERE e.event_type = 'cancelled') AS cancelled,
       count(*) FILTER (WHERE e.event_type = 'expired')   AS expired
FROM booking_event e
JOIN booking b  USING (booking_id)
JOIN room r     USING (room_id)
JOIN location l USING (location_id)
WHERE b.starts_at >= '2027-03-01 00:00+03' AND b.starts_at < '2027-04-01 00:00+03'
GROUP BY l.name ORDER BY l.name;

-- Документ: без JOIN, но только потому, что название локации скопировано в каждый документ
-- (MongoDB: $match по period.from → $unwind: "$events" → $group по "$room.location")
SELECT d.doc -> 'room' ->> 'location'                AS location,
       count(DISTINCT d.doc ->> '_id')               AS bookings,
       count(*) FILTER (WHERE e ->> 'type' = 'cancelled') AS cancelled,
       count(*) FILTER (WHERE e ->> 'type' = 'expired')   AS expired
FROM booking_doc d, jsonb_array_elements(d.doc -> 'events') AS e
WHERE (d.doc -> 'period' ->> 'from')::timestamptz >= '2027-03-01 00:00+03'
  AND (d.doc -> 'period' ->> 'from')::timestamptz <  '2027-04-01 00:00+03'
GROUP BY 1 ORDER BY 1;


-- ######################################################################
-- Запрос 4. Аномалия: оплата после того, как бронь просрочилась
-- ######################################################################
-- SQL: самосоединение журнала
SELECT x.booking_id, x.created_at AS expired_at, p.created_at AS paid_at
FROM booking_event x
JOIN booking_event p ON p.booking_id = x.booking_id AND p.event_type = 'paid' AND p.event_no > x.event_no
WHERE x.event_type = 'expired';

-- Документ: всё внутри одного документа
-- (MongoDB: db.bookings.find({ "events.type": { $all: ["expired", "paid"] } }))
SELECT (d.doc ->> '_id')::bigint AS booking_id
FROM booking_doc d
WHERE d.doc -> 'events' @> '[{"type": "expired"}]'
  AND d.doc -> 'events' @> '[{"type": "paid"}]';


-- ######################################################################
-- Аномалия обновления: переименовываем локацию
-- ######################################################################
-- SQL: одна строка, все отчёты сразу видят новое имя
UPDATE location SET name = 'Демо-Центр на Тверской' WHERE name = 'Демо-Центр';

-- Документ: старое имя лежит копией в каждом документе — пока их не обновили, отчёт врёт
SELECT DISTINCT d.doc -> 'room' ->> 'location' AS location_in_documents FROM booking_doc d ORDER BY 1;

-- Обновлять приходится каждый документ брони этой локации
UPDATE booking_doc
SET doc = jsonb_set(doc, '{room,location}', to_jsonb('Демо-Центр на Тверской'::text))
WHERE doc -> 'room' ->> 'location' = 'Демо-Центр';


-- ######################################################################
-- Целостность: кривое событие для несуществующей брони
-- ######################################################################
-- [NEG] SQL: CHECK на тип события (и FK на бронь) не пускают мусор
-- ожидается: ERROR:  new row for relation "booking_event" violates check constraint "booking_event_event_type_check"
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (999999, 1, 'teleported');

-- Документ: без валидатора схемы то же самое молча сохраняется
INSERT INTO booking_doc (doc)
VALUES ('{"_id": 999999, "status": "whatever", "events": [{"no": 1, "type": "teleported"}]}');


ROLLBACK;
