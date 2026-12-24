-- Фантомное чтение: то же условие WHERE вернуло новый набор строк
-- expect: READ UNCOMMITTED=yes; READ COMMITTED=yes; REPEATABLE READ=no; SERIALIZABLE=no
-- anomaly: read1 != read2 | в выборке появилась новая строка

-- [setup]
DELETE FROM booking;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, status, total_price)
VALUES (1, 1, '2027-03-01 09:00', '2027-03-01 10:00', 'confirmed', 1000);

-- [A:read1] A считает брони и выручку комнаты за день
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT count(*) AS bookings, sum(total_price) AS revenue FROM booking
WHERE room_id = 1 AND starts_at >= '2027-03-01' AND starts_at < '2027-03-02';

-- [B] B добавляет бронь на тот же день и фиксирует
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
INSERT INTO booking (room_id, user_id, starts_at, ends_at, status, total_price)
VALUES (1, 2, '2027-03-01 14:00', '2027-03-01 16:00', 'confirmed', 2000);
COMMIT;

-- [A:read2] A повторяет тот же запрос
SELECT count(*) AS bookings, sum(total_price) AS revenue FROM booking
WHERE room_id = 1 AND starts_at >= '2027-03-01' AND starts_at < '2027-03-02';

-- [A]
COMMIT;
