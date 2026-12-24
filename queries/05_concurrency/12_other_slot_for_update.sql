-- Гранулярность блокировки, подход 1: B бронирует ДРУГОЕ время той же комнаты и всё равно ждёт
-- expect: READ COMMITTED=no
-- blocked: yes

-- [setup]
DELETE FROM booking_plain;

-- [A] A бронирует 10:00–12:00, транзакция ещё открыта
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id = 1 FOR UPDATE;
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);

-- [B] B бронирует 18:00–20:00: конфликта нет, но комната заблокирована целиком
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id = 1 FOR UPDATE;

-- [A]
COMMIT;

-- [B]
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 2, '2027-03-01 18:00', '2027-03-01 20:00', 2000);
COMMIT;
