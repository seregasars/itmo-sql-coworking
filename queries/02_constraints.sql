-- queries/02_constraints.sql — позитивные и негативные тесты ограничений схемы (практика 2).
--
-- Запуск:  docker compose exec -T db psql -U app -d coworking -a < queries/02_constraints.sql
--
-- Как устроено:
--   * [POS] — должно выполниться успешно, [NEG] — должно упасть; ожидаемая ошибка указана в комментарии;
--   * всё идёт в одной транзакции и в конце откатывается (ROLLBACK): БД остаётся чистой,
--     скрипт можно запускать повторно;
--   * ON_ERROR_ROLLBACK: psql ставит неявный SAVEPOINT перед каждым оператором, поэтому ошибка
--     в негативном тесте откатывает только этот оператор, а транзакция продолжается;
--   * \gset сохраняет id из RETURNING в переменные psql (:alice, :a101, :b1 ...).

\set ON_ERROR_ROLLBACK on
BEGIN;

-- ######################################################################
-- app_user
-- ######################################################################

-- [POS] корректные пользователи; role не указан → DEFAULT 'member', created_at → DEFAULT now()
INSERT INTO app_user (email, full_name, phone) VALUES ('alice@test.local', 'Алиса', '+79991234567')
RETURNING user_id AS alice \gset
INSERT INTO app_user (email, full_name, referred_by) VALUES ('bob@test.local', 'Боб', :alice)
RETURNING user_id AS bob \gset
SELECT email, role, referred_by IS NOT NULL AS referred, created_at IS NOT NULL AS has_created_at
FROM app_user WHERE user_id IN (:alice, :bob) ORDER BY user_id;

-- [NEG] NOT NULL email
-- ожидается: ERROR:  null value in column "email" of relation "app_user" violates not-null constraint
INSERT INTO app_user (full_name) VALUES ('Без почты');

-- [NEG] CHECK формат email
-- ожидается: ERROR:  new row for relation "app_user" violates check constraint "app_user_email_check"
INSERT INTO app_user (email, full_name) VALUES ('not-an-email', 'Кривой email');

-- [NEG] альтернативный ключ: email уникален без учёта регистра
-- ожидается: ERROR:  duplicate key value violates unique constraint "app_user_email_uq"
INSERT INTO app_user (email, full_name) VALUES ('ALICE@test.local', 'Алиса-клон');

-- [NEG] CHECK формат телефона (E.164)
-- ожидается: ERROR:  new row for relation "app_user" violates check constraint "app_user_phone_check"
INSERT INTO app_user (email, full_name, phone) VALUES ('carol@test.local', 'Кэрол', '8-999-123');

-- [NEG] CHECK роль из списка
-- ожидается: ERROR:  new row for relation "app_user" violates check constraint "app_user_role_check"
INSERT INTO app_user (email, full_name, role) VALUES ('dave@test.local', 'Дейв', 'superuser');

-- [NEG] CHECK имя не пустое
-- ожидается: ERROR:  new row for relation "app_user" violates check constraint "app_user_full_name_check"
INSERT INTO app_user (email, full_name) VALUES ('eve@test.local', '   ');

-- [NEG] CHECK нельзя пригласить самого себя
-- ожидается: ERROR:  new row for relation "app_user" violates check constraint "app_user_no_self_referral_chk"
UPDATE app_user SET referred_by = user_id WHERE user_id = :alice;

-- [NEG] FK referred_by на несуществующего пользователя
-- ожидается: ERROR:  insert or update on table "app_user" violates foreign key constraint "app_user_referred_by_fkey"
INSERT INTO app_user (email, full_name, referred_by) VALUES ('frank@test.local', 'Фрэнк', 999999);

-- [POS] ON DELETE SET NULL: удаляем пригласившего — у приглашённого referred_by становится NULL
INSERT INTO app_user (email, full_name) VALUES ('referrer@test.local', 'Реферер')
RETURNING user_id AS referrer \gset
INSERT INTO app_user (email, full_name, referred_by) VALUES ('invited@test.local', 'Приглашённый', :referrer)
RETURNING user_id AS invited \gset
DELETE FROM app_user WHERE user_id = :referrer;
SELECT email, referred_by FROM app_user WHERE user_id = :invited;   -- referred_by пустой


-- ######################################################################
-- location
-- ######################################################################

-- [POS] корректные локации
INSERT INTO location (name, address) VALUES ('Тест-Север', 'Москва, Ленинградский пр., 10')
RETURNING location_id AS loc1 \gset
INSERT INTO location (name, address) VALUES ('Тест-Юг', 'Москва, Варшавское ш., 5')
RETURNING location_id AS loc2 \gset

-- [NEG] альтернативный ключ: имя локации уникально
-- ожидается: ERROR:  duplicate key value violates unique constraint "location_name_key"
INSERT INTO location (name, address) VALUES ('Тест-Север', 'Другой адрес');

-- [NEG] NOT NULL адрес
-- ожидается: ERROR:  null value in column "address" of relation "location" violates not-null constraint
INSERT INTO location (name) VALUES ('Без адреса');


-- ######################################################################
-- room
-- ######################################################################

-- [POS] комнаты; kind не указан → DEFAULT 'meeting', is_active → DEFAULT true
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (:loc1, 'A101', 6, 1500)
RETURNING room_id AS a101 \gset
INSERT INTO room (location_id, code, kind, capacity, price_per_hour) VALUES (:loc1, 'D01', 'desk', 1, 300)
RETURNING room_id AS d01 \gset
-- [POS] тот же код A101 в другой локации — можно: ключ (location_id, code)
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (:loc2, 'A101', 4, 1200)
RETURNING room_id AS a101_south \gset
SELECT room_id, location_id, code, kind, capacity, is_active
FROM room WHERE location_id IN (:loc1, :loc2) ORDER BY room_id;

-- [NEG] CHECK вместимость > 0
-- ожидается: ERROR:  new row for relation "room" violates check constraint "room_capacity_check"
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (:loc1, 'Z0', 0, 1000);

-- [NEG] CHECK цена ≥ 0
-- ожидается: ERROR:  new row for relation "room" violates check constraint "room_price_per_hour_check"
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (:loc1, 'Z1', 4, -1);

-- [NEG] CHECK тип комнаты из списка
-- ожидается: ERROR:  new row for relation "room" violates check constraint "room_kind_check"
INSERT INTO room (location_id, code, kind, capacity, price_per_hour) VALUES (:loc1, 'Z2', 'kitchen', 4, 0);

-- [NEG] CHECK рабочее место (desk) — только на одного
-- ожидается: ERROR:  new row for relation "room" violates check constraint "room_desk_capacity_chk"
INSERT INTO room (location_id, code, kind, capacity, price_per_hour) VALUES (:loc1, 'D02', 'desk', 4, 300);

-- [NEG] альтернативный ключ (location_id, code)
-- ожидается: ERROR:  duplicate key value violates unique constraint "room_location_code_uq"
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (:loc1, 'A101', 2, 900);

-- [NEG] FK на несуществующую локацию
-- ожидается: ERROR:  insert or update on table "room" violates foreign key constraint "room_location_id_fkey"
INSERT INTO room (location_id, code, capacity, price_per_hour) VALUES (999999, 'X1', 2, 900);

-- [NEG] ON DELETE RESTRICT: нельзя удалить локацию, в которой есть комнаты
-- ожидается: ERROR:  update or delete on table "location" violates foreign key constraint "room_location_id_fkey" on table "room"
DELETE FROM location WHERE location_id = :loc1;


-- ######################################################################
-- amenity, room_amenity (M:N)
-- ######################################################################

-- [POS] справочник и оснащение комнат; quantity не указан → DEFAULT 1
INSERT INTO amenity (name) VALUES ('Проектор') RETURNING amenity_id AS projector \gset
INSERT INTO amenity (name) VALUES ('Маркерная доска') RETURNING amenity_id AS board \gset
INSERT INTO room_amenity (room_id, amenity_id) VALUES (:a101, :projector);
INSERT INTO room_amenity (room_id, amenity_id, quantity)
VALUES (:a101, :board, 2), (:a101_south, :projector, 1);
SELECT r.room_id, r.code, a.name AS amenity, ra.quantity
FROM room_amenity ra JOIN room r USING (room_id) JOIN amenity a USING (amenity_id)
WHERE r.location_id IN (:loc1, :loc2) ORDER BY r.room_id, a.name;

-- [NEG] альтернативный ключ: имя оснащения уникально
-- ожидается: ERROR:  duplicate key value violates unique constraint "amenity_name_key"
INSERT INTO amenity (name) VALUES ('Проектор');

-- [NEG] PK связи (room_id, amenity_id): одно оснащение у комнаты дважды
-- ожидается: ERROR:  duplicate key value violates unique constraint "room_amenity_pkey"
INSERT INTO room_amenity (room_id, amenity_id) VALUES (:a101, :projector);

-- [NEG] CHECK количество > 0
-- ожидается: ERROR:  new row for relation "room_amenity" violates check constraint "room_amenity_quantity_check"
INSERT INTO room_amenity (room_id, amenity_id, quantity) VALUES (:d01, :board, 0);

-- [NEG] ON DELETE RESTRICT: нельзя удалить оснащение, которое стоит в комнатах
-- ожидается: ERROR:  update or delete on table "amenity" violates foreign key constraint "room_amenity_amenity_id_fkey" on table "room_amenity"
DELETE FROM amenity WHERE amenity_id = :projector;

-- [POS] ON DELETE CASCADE: удаляем комнату без броней — её строки оснащения удаляются вместе с ней
DELETE FROM room WHERE room_id = :a101_south;
SELECT count(*) AS amenity_rows_left FROM room_amenity WHERE room_id = :a101_south;   -- 0


-- ######################################################################
-- booking
-- ######################################################################

-- [POS] бронь 10:00–12:00; status не указан → DEFAULT 'pending'
INSERT INTO booking (room_id, user_id, starts_at, ends_at, attendees, total_price)
VALUES (:a101, :alice, '2027-03-01 10:00+03', '2027-03-01 12:00+03', 4, 3000)
RETURNING booking_id AS b1 \gset
SELECT booking_id, status, cancelled_at FROM booking WHERE booking_id = :b1;

-- [NEG] EXCLUDE (BR-1): пересечение 11:00–13:00 с активной бронью той же комнаты — «двойная бронь»
-- ожидается: ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :bob, '2027-03-01 11:00+03', '2027-03-01 13:00+03', 3000);

-- [POS] EXCLUDE: 12:00–13:00 встык — не пересечение, интервал полуоткрытый [)
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :bob, '2027-03-01 12:00+03', '2027-03-01 13:00+03', 1500)
RETURNING booking_id AS b2 \gset

-- [POS] EXCLUDE: то же время, но другая комната — можно
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:d01, :bob, '2027-03-01 10:00+03', '2027-03-01 12:00+03', 600);

-- [POS] EXCLUDE: отменённая бронь слот не держит — отменяем b1 и бронируем 10:00–12:00 заново
UPDATE booking SET status = 'cancelled', cancelled_at = now() WHERE booking_id = :b1;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :bob, '2027-03-01 10:00+03', '2027-03-01 12:00+03', 3000)
RETURNING booking_id AS b3 \gset

-- [NEG] EXCLUDE срабатывает и на UPDATE: «оживить» отменённую b1 нельзя, слот уже занят b3
-- ожидается: ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
UPDATE booking SET status = 'pending', cancelled_at = NULL WHERE booking_id = :b1;

-- [NEG] CHECK (BR-2) длительность меньше 30 минут
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_duration_chk"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :alice, '2027-03-02 10:00+03', '2027-03-02 10:15+03', 375);

-- [NEG] CHECK (BR-2) длительность больше 12 часов
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_duration_chk"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :alice, '2027-03-02 08:00+03', '2027-03-02 21:00+03', 19500);

-- [NEG] CHECK (BR-2) конец раньше начала
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_duration_chk"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :alice, '2027-03-02 12:00+03', '2027-03-02 10:00+03', 3000);

-- [NEG] CHECK участников > 0
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_attendees_check"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, attendees, total_price)
VALUES (:a101, :alice, '2027-03-02 10:00+03', '2027-03-02 12:00+03', 0, 3000);

-- [NEG] CHECK статус из списка
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_status_check"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, status, total_price)
VALUES (:a101, :alice, '2027-03-02 10:00+03', '2027-03-02 12:00+03', 'paid', 3000);

-- [NEG] CHECK цена ≥ 0
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_total_price_check"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :alice, '2027-03-02 10:00+03', '2027-03-02 12:00+03', -100);

-- [NEG] CHECK (BR-7) статус cancelled без времени отмены
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_cancelled_at_chk"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, status, total_price)
VALUES (:a101, :alice, '2027-03-02 10:00+03', '2027-03-02 12:00+03', 'cancelled', 3000);

-- [NEG] CHECK (BR-7) время отмены у неотменённой брони
-- ожидается: ERROR:  new row for relation "booking" violates check constraint "booking_cancelled_at_chk"
UPDATE booking SET cancelled_at = now() WHERE booking_id = :b2;

-- [NEG] FK на несуществующего пользователя
-- ожидается: ERROR:  insert or update on table "booking" violates foreign key constraint "booking_user_id_fkey"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, 999999, '2027-03-02 10:00+03', '2027-03-02 12:00+03', 3000);

-- [NEG] ON DELETE RESTRICT (BR-8): нельзя удалить пользователя, у которого есть брони
-- ожидается: ERROR:  update or delete on table "app_user" violates foreign key constraint "booking_user_id_fkey" on table "booking"
DELETE FROM app_user WHERE user_id = :bob;

-- [NEG] ON DELETE RESTRICT (BR-8): нельзя удалить комнату, по которой есть брони
-- ожидается: ERROR:  update or delete on table "room" violates foreign key constraint "booking_room_id_fkey" on table "booking"
DELETE FROM room WHERE room_id = :a101;

-- [POS] BR-3 (участников не больше вместимости) проверяется запросом: должно быть 0 строк
SELECT b.booking_id, b.attendees, r.capacity
FROM booking b JOIN room r USING (room_id)
WHERE b.attendees > r.capacity;


-- ######################################################################
-- payment
-- ######################################################################

-- [POS] неуспешная попытка оплаты, затем успешная; бронь подтверждается
INSERT INTO payment (booking_id, amount, status, provider_txn_id)
VALUES (:b3, 3000, 'failed', 'txn-001');
INSERT INTO payment (booking_id, amount, status, provider_txn_id, paid_at)
VALUES (:b3, 3000, 'succeeded', 'txn-002', now());
UPDATE booking SET status = 'confirmed' WHERE booking_id = :b3;
SELECT payment_id, booking_id, amount, status, provider_txn_id FROM payment WHERE booking_id = :b3 ORDER BY payment_id;

-- [NEG] (BR-6) второй успешный платёж по той же брони
-- ожидается: ERROR:  duplicate key value violates unique constraint "payment_one_success_per_booking"
INSERT INTO payment (booking_id, amount, status, provider_txn_id, paid_at)
VALUES (:b3, 3000, 'succeeded', 'txn-003', now());

-- [NEG] альтернативный ключ: повтор id транзакции провайдера
-- ожидается: ERROR:  duplicate key value violates unique constraint "payment_provider_txn_id_key"
INSERT INTO payment (booking_id, amount, provider_txn_id) VALUES (:b2, 1500, 'txn-001');

-- [NEG] CHECK сумма > 0
-- ожидается: ERROR:  new row for relation "payment" violates check constraint "payment_amount_check"
INSERT INTO payment (booking_id, amount) VALUES (:b2, 0);

-- [NEG] CHECK статус из списка
-- ожидается: ERROR:  new row for relation "payment" violates check constraint "payment_status_check"
INSERT INTO payment (booking_id, amount, status) VALUES (:b2, 1500, 'ok');

-- [NEG] CHECK успешный платёж без времени оплаты
-- ожидается: ERROR:  new row for relation "payment" violates check constraint "payment_paid_at_chk"
INSERT INTO payment (booking_id, amount, status) VALUES (:b2, 1500, 'succeeded');

-- [NEG] FK на несуществующую бронь
-- ожидается: ERROR:  insert or update on table "payment" violates foreign key constraint "payment_booking_id_fkey"
INSERT INTO payment (booking_id, amount) VALUES (999999, 1500);

-- [NEG] ON DELETE RESTRICT (BR-8): нельзя удалить бронь, по которой есть платежи
-- ожидается: ERROR:  update or delete on table "booking" violates foreign key constraint "payment_booking_id_fkey" on table "payment"
DELETE FROM booking WHERE booking_id = :b3;


-- ######################################################################
-- booking_event (слабая сущность)
-- ######################################################################

-- [POS] события; payload не указан → DEFAULT '{}'
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (:b2, 1, 'created');
INSERT INTO booking_event (booking_id, event_no, event_type, payload)
VALUES (:b3, 1, 'created', '{}'),
       (:b3, 2, 'paid', '{"provider": "yookassa", "amount": 3000}');
SELECT booking_id, event_no, event_type, payload FROM booking_event
WHERE booking_id IN (:b2, :b3) ORDER BY booking_id, event_no;

-- [NEG] PK (booking_id, event_no): номер события в пределах брони уникален
-- ожидается: ERROR:  duplicate key value violates unique constraint "booking_event_pkey"
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (:b3, 2, 'cancelled');

-- [NEG] CHECK тип события из списка
-- ожидается: ERROR:  new row for relation "booking_event" violates check constraint "booking_event_event_type_check"
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (:b3, 3, 'deleted');

-- [NEG] CHECK номер события > 0
-- ожидается: ERROR:  new row for relation "booking_event" violates check constraint "booking_event_event_no_check"
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (:b3, 0, 'confirmed');

-- [NEG] FK на несуществующую бронь
-- ожидается: ERROR:  insert or update on table "booking_event" violates foreign key constraint "booking_event_booking_id_fkey"
INSERT INTO booking_event (booking_id, event_no, event_type) VALUES (999999, 1, 'created');

-- [POS] ON DELETE CASCADE: удаляем бронь b2 без платежей — её события удаляются вместе с ней
DELETE FROM booking WHERE booking_id = :b2;
SELECT count(*) AS events_left_for_b2 FROM booking_event WHERE booking_id = :b2;   -- 0


-- Всё откатываем: тестовые данные в БД не остаются.
ROLLBACK;
