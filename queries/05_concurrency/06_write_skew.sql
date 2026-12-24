-- Аномалия сериализации (write skew): «проверил, что свободно, — вставил» без блокировок
-- expect: READ UNCOMMITTED=yes; READ COMMITTED=yes; REPEATABLE READ=yes; SERIALIZABLE=no
-- anomaly: doubles != 0 | двойная бронь

-- [setup]
DELETE FROM booking_plain;

-- [A] A проверяет, свободна ли комната 10:00–12:00
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT count(*) AS conflicts FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 10:00', '2027-03-01 12:00');

-- [B] B проверяет 11:00–13:00: брони A ещё нет
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT count(*) AS conflicts FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 11:00', '2027-03-01 13:00');

-- [A] «свободно» → вставляет
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);

-- [B] «свободно» → вставляет
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 2, '2027-03-01 11:00', '2027-03-01 13:00', 2000);

-- [A]
COMMIT;

-- [B]
COMMIT;

-- [check:doubles] пар пересекающихся броней
SELECT count(*) FROM double_bookings;
