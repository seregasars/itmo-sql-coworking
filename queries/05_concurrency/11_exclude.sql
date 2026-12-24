-- Подход 2: EXCLUDE constraint. Проверки в приложении нет, второй INSERT отклоняет сама БД
-- expect: READ COMMITTED=error 23P01
-- anomaly: doubles != 0 | двойная бронь

-- [setup]
DELETE FROM booking;

-- [A] A просто вставляет бронь
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);

-- [B] B вставляет пересекающуюся и ждёт: зафиксирует ли A свою?
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 2, '2027-03-01 11:00', '2027-03-01 13:00', 2000);

-- [A] A фиксирует — B получает ошибку 23P01
COMMIT;

-- [B]
ROLLBACK;

-- [check:doubles] пар пересекающихся броней
SELECT count(*) FROM double_bookings WHERE source = 'booking';
