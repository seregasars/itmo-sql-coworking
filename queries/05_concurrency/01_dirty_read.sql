-- Грязное чтение: видно ли чужое НЕзакоммиченное изменение
-- expect: READ UNCOMMITTED=no; READ COMMITTED=no
-- anomaly: read1 != read2 | прочитаны незакоммиченные данные

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id = 1;

-- [A:read1] A читает цену комнаты
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [B] B меняет цену, но ещё не фиксирует
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
UPDATE room SET price_per_hour = 1500 WHERE room_id = 1;

-- [A:read2] A читает снова: видит ли 1500?
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [B] B передумал
ROLLBACK;

-- [A]
COMMIT;
