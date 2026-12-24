-- Потерянное обновление: оба прочитали 1000, A прибавил 100, B прибавил 200 — должно быть 1300
-- expect: READ UNCOMMITTED=yes; READ COMMITTED=yes; REPEATABLE READ=no; SERIALIZABLE=no
-- anomaly: final != 1300.00 | одно из двух изменений затёрто

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id = 1;

-- [A] A читает цену: 1000
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [B] B читает ту же цену: 1000
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1;

-- [A] приложение A посчитало 1000 + 100 и пишет готовое число
UPDATE room SET price_per_hour = 1100 WHERE room_id = 1;

-- [B] приложение B посчитало 1000 + 200 и пишет готовое число
UPDATE room SET price_per_hour = 1200 WHERE room_id = 1;

-- [A]
COMMIT;

-- [B]
COMMIT;

-- [check:final] итоговая цена
SELECT price_per_hour FROM room WHERE room_id = 1;
