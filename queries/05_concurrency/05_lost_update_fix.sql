-- Потерянное обновление: лечение на READ COMMITTED через SELECT ... FOR UPDATE
-- expect: READ COMMITTED=no
-- anomaly: final != 1300.00 | одно из двух изменений затёрто

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id = 1;

-- [A] A читает цену и сразу блокирует строку
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1 FOR UPDATE;

-- [B] B хочет прочитать ту же строку FOR UPDATE — и ждёт A
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT price_per_hour FROM room WHERE room_id = 1 FOR UPDATE;

-- [A] 1000 + 100
UPDATE room SET price_per_hour = 1100 WHERE room_id = 1;
COMMIT;

-- [B] B дождался и увидел уже 1100, поэтому пишет 1100 + 200
UPDATE room SET price_per_hour = 1300 WHERE room_id = 1;
COMMIT;

-- [check:final] итоговая цена
SELECT price_per_hour FROM room WHERE room_id = 1;
