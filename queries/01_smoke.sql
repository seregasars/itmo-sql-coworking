-- queries/01_smoke.sql — smoke-тест окружения (практика 1).
-- Запуск: docker compose exec -T db psql -U app -d coworking -a < queries/01_smoke.sql
-- Скрипт можно запускать повторно: вставки идемпотентны (ON CONFLICT DO NOTHING).

-- 1. Версия
SELECT version();

-- 2. Вставка корректных данных
INSERT INTO room (code, capacity) VALUES ('A101', 4), ('A102', 6)
ON CONFLICT (code) DO NOTHING;
INSERT INTO app_user (email, full_name) VALUES ('a@example.com', 'Alice')
ON CONFLICT (email) DO NOTHING;

-- 3. Чтение
SELECT * FROM room;
SELECT user_id, email, full_name FROM app_user;

-- 4. Негативный тест FK: бронь на несуществующие комнату и пользователя.
-- Ожидается: ERROR: insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
INSERT INTO booking (room_id, user_id, starts_at, ends_at)
VALUES (999999, 999999, '2027-03-01 10:00+03', '2027-03-01 12:00+03');
