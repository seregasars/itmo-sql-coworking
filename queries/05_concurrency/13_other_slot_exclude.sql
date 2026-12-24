-- Гранулярность блокировки, подход 2: B бронирует ДРУГОЕ время той же комнаты и не ждёт
-- expect: READ COMMITTED=no
-- blocked: no

-- [setup]
DELETE FROM booking;

-- [A] A бронирует 10:00–12:00, транзакция ещё открыта
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);

-- [B] B бронирует 18:00–20:00 и сразу фиксирует, не дожидаясь A
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 2, '2027-03-01 18:00', '2027-03-01 20:00', 2000);
COMMIT;

-- [A]
COMMIT;
