-- Deadlock: лечение — обе транзакции берут блокировки в одном порядке (по room_id)
-- expect: READ COMMITTED=no
-- anomaly: final != 1300.00 1300.00 | изменения потеряны

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id IN (1, 2);

-- [A] A сразу блокирует все нужные комнаты по возрастанию room_id
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id IN (1, 2) ORDER BY room_id FOR UPDATE;

-- [B] B перечислил комнаты в другом порядке, но ORDER BY выравнивает: ждёт на комнате 1
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
SELECT room_id FROM room WHERE room_id IN (2, 1) ORDER BY room_id FOR UPDATE;

-- [A] теперь порядок самих UPDATE не важен
UPDATE room SET price_per_hour = price_per_hour + 100 WHERE room_id = 1;
UPDATE room SET price_per_hour = price_per_hour + 100 WHERE room_id = 2;
COMMIT;

-- [B] B просто дождался своей очереди
UPDATE room SET price_per_hour = price_per_hour + 200 WHERE room_id = 2;
UPDATE room SET price_per_hour = price_per_hour + 200 WHERE room_id = 1;
COMMIT;

-- [check:final] оба изменения на месте в обеих комнатах
SELECT price_per_hour FROM room WHERE room_id IN (1, 2) ORDER BY room_id;
