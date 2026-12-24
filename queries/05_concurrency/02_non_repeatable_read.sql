-- Неповторяемое чтение: одна и та же строка прочитана дважды и дала разные значения
-- expect: READ UNCOMMITTED=yes; READ COMMITTED=yes; REPEATABLE READ=no; SERIALIZABLE=no
-- anomaly: read1 != read2 | цена изменилась внутри одной транзакции

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id = 1;

-- [A:read1] A показывает клиенту цену комнаты
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [B] менеджер B поднимает цену и фиксирует
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
UPDATE room SET price_per_hour = 1500 WHERE room_id = 1;
COMMIT;

-- [A:read2] A перечитывает цену, чтобы посчитать total_price
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [A]
COMMIT;
