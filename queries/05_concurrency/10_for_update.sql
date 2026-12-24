-- Подход 1: SELECT ... FOR UPDATE по строке комнаты, затем проверка пересечения
-- expect: READ COMMITTED=no; REPEATABLE READ=yes
-- anomaly: b_sees != 1 | B не увидел бронь A и вставил бы двойную

-- [setup]
DELETE FROM booking_plain;

-- [A] A блокирует комнату, проверяет, вставляет
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id = 1 FOR UPDATE;
SELECT count(*) AS conflicts FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 10:00', '2027-03-01 12:00');
INSERT INTO booking_plain (room_id, user_id, starts_at, ends_at, total_price)
VALUES (1, 1, '2027-03-01 10:00', '2027-03-01 12:00', 2000);

-- [B] B хочет ту же комнату и встаёт в очередь
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id = 1 FOR UPDATE;

-- [A] A фиксирует и отпускает комнату
COMMIT;

-- [B:b_sees] B проверяет пересечение: на READ COMMITTED новый запрос видит бронь A (1), приложение отказывает
SELECT count(*) AS conflicts FROM booking_plain
WHERE room_id = 1 AND status IN ('pending', 'confirmed')
  AND tstzrange(starts_at, ends_at) && tstzrange('2027-03-01 11:00', '2027-03-01 13:00');

-- [B]
ROLLBACK;
