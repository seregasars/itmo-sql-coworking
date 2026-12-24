-- Подход 1, НЕПРАВИЛЬНО: FOR UPDATE по самим броням. Пока слот свободен, блокировать нечего
-- expect: READ COMMITTED=yes
-- anomaly: doubles != 0 | двойная бронь

-- [setup]
DELETE FROM booking_plain;

-- [A] A ищет пересекающиеся брони FOR UPDATE: 0 строк, то есть 0 блокировок
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT booking_id FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 10:00', '2027-03-01 12:00')
FOR UPDATE;

-- [B] B делает то же самое и НЕ ждёт
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT booking_id FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 11:00', '2027-03-01 13:00')
FOR UPDATE;

-- [A]
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);
COMMIT;

-- [B]
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 2, '2027-03-01 11:00', '2027-03-01 13:00', 2000);
COMMIT;

-- [check:doubles] пар пересекающихся броней
SELECT count(*) FROM double_bookings;
