-- Deadlock: две транзакции меняют цены комнат 1 и 2 в разном порядке
-- expect: READ COMMITTED=error 40P01
-- server-log: yes

-- [setup]
UPDATE room SET price_per_hour = 1000 WHERE room_id IN (1, 2);

-- [A] A меняет комнату 1
SET log_lock_waits = on;
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
UPDATE room SET price_per_hour = price_per_hour + 100 WHERE room_id = 1;

-- [B] B меняет комнату 2
SET log_lock_waits = on;
BEGIN; SET TRANSACTION ISOLATION LEVEL :level;
UPDATE room SET price_per_hour = price_per_hour + 200 WHERE room_id = 2;

-- [A] A хочет комнату 2 — её держит B
UPDATE room SET price_per_hour = price_per_hour + 100 WHERE room_id = 2;

-- [B] B хочет комнату 1 — её держит A: круг замкнулся
UPDATE room SET price_per_hour = price_per_hour + 200 WHERE room_id = 1;

-- [A]
COMMIT;

-- [B]
COMMIT;

-- [check] прошли изменения только одной из транзакций
SELECT room_id, price_per_hour FROM room WHERE room_id IN (1, 2) ORDER BY room_id;
