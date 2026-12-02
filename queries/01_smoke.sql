-- queries/01_smoke.sql — smoke-тест окружения (практика 1, обновлён под схему практики 2).
-- Запуск: docker compose exec -T db psql -U app -d coworking -a < queries/01_smoke.sql
-- Скрипт можно запускать повторно: вставки идемпотентны (ON CONFLICT DO NOTHING).

-- 1. Версия
SELECT version();

-- 2. Вставка корректных данных
INSERT INTO location (name, address) VALUES ('Центр', 'Москва, Тверская ул., 1')
ON CONFLICT (name) DO NOTHING;
INSERT INTO room (location_id, code, capacity, price_per_hour)
SELECT location_id, v.code, v.capacity, v.price
FROM location, (VALUES ('A101', 4, 1500.00), ('A102', 6, 2000.00)) AS v (code, capacity, price)
WHERE location.name = 'Центр'
ON CONFLICT (location_id, code) DO NOTHING;
INSERT INTO app_user (email, full_name) VALUES ('a@example.com', 'Alice')
ON CONFLICT DO NOTHING;

-- 3. Чтение
SELECT r.room_id, l.name AS location, r.code, r.kind, r.capacity, r.price_per_hour
FROM room r JOIN location l USING (location_id);
SELECT user_id, email, full_name, role FROM app_user;

-- 4. Негативный тест FK: бронь на несуществующие комнату и пользователя.
-- Ожидается: ERROR: insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (999999, 999999, '2027-03-01 10:00+03', '2027-03-01 12:00+03', 3000);
