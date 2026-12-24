# Транзакции и конкурентный доступ (практика 5)

Все опыты сделаны в двух настоящих сессиях psql на PostgreSQL 16. Полный лог с командами
и ответами обеих сессий — [logs/05_two_sessions.log](logs/05_two_sessions.log).

**Коротко:**

- на `READ COMMITTED` (уровень по умолчанию) воспроизводятся все три аномалии из задания;
- неповторяемое чтение, фантомы и потерянное обновление исчезают на `REPEATABLE READ`;
- двойная бронь по схеме «проверил — вставил» проходит даже на `REPEATABLE READ`, её ловит только `SERIALIZABLE`;
- для броней выбираем `EXCLUDE` и вставку с `ON CONFLICT DO NOTHING`: на одной популярной комнате
  это в 4,9 раза быстрее, чем `SELECT … FOR UPDATE`, и правило нельзя обойти.

## Как повторить

```bash
# отдельная база coworking_lab5, основная не затрагивается
docker compose exec -T db psql -X -U app -d coworking < queries/05_concurrency/00_setup.sql

# все сценарии автоматически: скрипт держит две сессии psql и чередует шаги
python3 scripts/two_sessions.py
```

Руками — открыть два окна, в каждом выполнить

```bash
docker compose exec -e PGTZ=Europe/Moscow db psql -U app -d coworking_lab5
```

и копировать шаги из файла сценария: `-- [A]` в первое окно, `-- [B]` во второе. Уровень изоляции
задаётся один раз в каждом окне: `\set level 'REPEATABLE READ'`.

## Часть 1. Аномалии в двух сессиях

| Аномалия | READ UNCOMMITTED | READ COMMITTED | REPEATABLE READ | SERIALIZABLE | Где исчезает |
|---|---|---|---|---|---|
| Грязное чтение | нет | нет | — | — | в PostgreSQL его нет ни на одном уровне |
| Неповторяемое чтение | **есть** | **есть** | нет | нет | `REPEATABLE READ` |
| Фантомное чтение | **есть** | **есть** | нет | нет | `REPEATABLE READ` (стандарт требует только на `SERIALIZABLE`) |
| Потерянное обновление | **есть** | **есть** | нет, ошибка `40001` | нет, ошибка `40001` | `REPEATABLE READ` |
| Аномалия сериализации (двойная бронь) | **есть** | **есть** | **есть** | нет, ошибка `40001` | `SERIALIZABLE` |

«—» — не проверялось: грязного чтения нет уже на более слабом уровне.

`READ UNCOMMITTED` в PostgreSQL работает как `READ COMMITTED`: чтение идёт по снимку (MVCC),
а в снимок незафиксированные изменения не попадают. Поэтому первые два столбца совпадают.

Причина остальных различий в том, **когда берётся снимок**: на `READ COMMITTED` — заново для каждого
запроса, на `REPEATABLE READ` и `SERIALIZABLE` — один раз, на первом запросе транзакции.

### Неповторяемое чтение

Сценарий: [02_non_repeatable_read.sql](../queries/05_concurrency/02_non_repeatable_read.sql).
Клиенту показали цену, менеджер её поднял, а `total_price` посчитался уже по новой.

| Шаг | Сессия A | Сессия B |
|---|---|---|
| 1 | `BEGIN; SET TRANSACTION ISOLATION LEVEL …;` | |
| 2 | `SELECT price_per_hour …` → **1000** | |
| 3 | | `BEGIN; SET TRANSACTION ISOLATION LEVEL …;` |
| 4 | | `UPDATE room SET price_per_hour = 1500 …; COMMIT;` |
| 5 | `SELECT price_per_hour …` → **1500** на `READ COMMITTED`, **1000** на `REPEATABLE READ` и `SERIALIZABLE` | |

### Фантомное чтение

Сценарий: [03_phantom_read.sql](../queries/05_concurrency/03_phantom_read.sql).
Отчёт по комнате за день: один и тот же `WHERE`, но набор строк изменился.

| Шаг | Сессия A | Сессия B |
|---|---|---|
| 1 | `SELECT count(*), sum(total_price) …` → **1 бронь, 1000** | |
| 2 | | `INSERT INTO booking …; COMMIT;` |
| 3 | тот же запрос → **2 брони, 3000** на `READ COMMITTED`, **1 и 1000** на `REPEATABLE READ` и выше | |

От неповторяемого чтения отличается тем, что изменилась не прочитанная строка, а состав выборки.

### Потерянное обновление

Сценарий: [04_lost_update.sql](../queries/05_concurrency/04_lost_update.sql).
Оба менеджера прочитали 1000. Один прибавляет 100, второй — 200, должно получиться 1300.

| Шаг | Сессия A | Сессия B |
|---|---|---|
| 1 | `SELECT price_per_hour` → 1000 | |
| 2 | | `SELECT price_per_hour` → 1000 |
| 3 | `UPDATE … SET price_per_hour = 1100` | |
| 4 | | `UPDATE … SET price_per_hour = 1200` → **ждёт A** |
| 5 | `COMMIT` | |
| 6 | | `READ COMMITTED`: `UPDATE 1`, итог **1200**, прибавка A пропала без следа |
| 6′ | | `REPEATABLE READ`: `ERROR: could not serialize access due to concurrent update` (`40001`) |

На `REPEATABLE READ` вторая транзакция не проходит, но это не потеря: приложение получило ошибку,
повторяет транзакцию целиком, читает уже 1100 и записывает 1300.

Как лечить, не повышая уровень:

1. `UPDATE room SET price_per_hour = price_per_hour + 200` — считать в самой БД, а не в приложении.
   Самый простой способ, если формула это позволяет.
2. `SELECT … FOR UPDATE` — заблокировать строку уже при чтении. Проверено в
   [05_lost_update_fix.sql](../queries/05_concurrency/05_lost_update_fix.sql): B ждёт, видит 1100, итог 1300.

### Аномалия сериализации: двойная бронь

Сценарий: [06_write_skew.sql](../queries/05_concurrency/06_write_skew.sql). В задании её нет, но именно
она стоит за двойной бронью. Обе транзакции проверили, что комната свободна, и обе вставили бронь:
A на 10:00–12:00, B на 11:00–13:00. Они пишут **разные** строки, поэтому на `REPEATABLE READ`
конфликта записи нет, и обе фиксируются. `SERIALIZABLE` следит ещё и за тем, что транзакции читали,
и отменяет вторую:

```
B> COMMIT;
   ERROR:  could not serialize access due to read/write dependencies among transactions
   (SQLSTATE 40001)
```

Ошибка может прийти уже на `COMMIT`, поэтому приложение на `SERIALIZABLE` обязано уметь повторять
транзакцию целиком.

## Часть 2. Deadlock

Сценарий: [07_deadlock.sql](../queries/05_concurrency/07_deadlock.sql). Две транзакции меняют цены
комнат 1 и 2 в разном порядке.

| Шаг | Сессия A | Сессия B |
|---|---|---|
| 1 | `UPDATE room … WHERE room_id = 1` | |
| 2 | | `UPDATE room … WHERE room_id = 2` |
| 3 | `UPDATE room … WHERE room_id = 2` → ждёт B | |
| 4 | | `UPDATE room … WHERE room_id = 1` → ждёт A, круг замкнулся |
| 5 | через 1 с: `ERROR: deadlock detected` (`40P01`), транзакция отменена | `UPDATE 1`, `COMMIT` проходит |

Лог сервера (`docker compose logs db`, время и повторы убраны):

```
[6294] LOG:  process 6294 detected deadlock while waiting for ShareLock on transaction 1707864 after 1005.729 ms
[6294] ERROR:  deadlock detected
[6294] DETAIL:  Process 6294 waits for ShareLock on transaction 1707864; blocked by process 6301.
        Process 6301 waits for ShareLock on transaction 1707863; blocked by process 6294.
        Process 6294: UPDATE room SET price_per_hour = price_per_hour + 100 WHERE room_id = 2;
        Process 6301: UPDATE room SET price_per_hour = price_per_hour + 200 WHERE room_id = 1;
[6294] CONTEXT:  while updating tuple (0,108) in relation "room"
```

Как читать:

- `6294` — сессия A, `6301` — сессия B. В `DETAIL` видно круг: A ждёт транзакцию B, B ждёт транзакцию A;
- ниже — на каких запросах они стоят. Комнаты в них идут в обратном порядке, это и есть причина;
- `after 1005 ms` — PostgreSQL ищет deadlock не сразу, а после `deadlock_timeout` (1 с по умолчанию);
- отменяется та транзакция, которая первой обнаружила круг, здесь это A. Рассчитывать на то, что
  выживет какая-то определённая, нельзя;
- строка `LOG` с временем ожидания появилась из-за `SET log_lock_waits = on`, сама ошибка пишется в лог всегда.

**Фикс** — брать блокировки в одном порядке. Обе транзакции начинают с

```sql
SELECT room_id FROM room WHERE room_id IN (1, 2) ORDER BY room_id FOR UPDATE;
```

После этого порядок самих `UPDATE` неважен: вторая транзакция ждёт на первой же комнате, и круг
невозможен. Проверено в [08_deadlock_fix.sql](../queries/05_concurrency/08_deadlock_fix.sql): ошибок нет,
обе прибавки на месте (1300 и 1300).

Дополнительно: держать транзакции короткими и уметь повторять их по `40P01`, потому что порядок
блокировок не всегда виден заранее (внешние ключи, триггеры).

## Часть 3. Защита от двойной брони

### Подход 1. `SELECT … FOR UPDATE` и проверка пересечения

Сценарий: [10_for_update.sql](../queries/05_concurrency/10_for_update.sql),
код: `book_with_lock` в [app/booking_service.py](../app/booking_service.py).

```sql
BEGIN;
SELECT price_per_hour FROM room WHERE room_id = 1 FOR UPDATE;   -- очередь на комнату
SELECT EXISTS (SELECT 1 FROM booking_plain WHERE room_id = 1 AND … пересекается …);
INSERT INTO booking_plain …;                                    -- если свободно
COMMIT;
```

Две ошибки, на которых этот подход ломается:

1. **Блокировать надо комнату, а не брони.** `SELECT … FROM booking … FOR UPDATE` на свободном слоте
   возвращает 0 строк, значит, и блокирует 0 строк. Вторая сессия не ждёт, итог — двойная бронь
   ([09_for_update_wrong.sql](../queries/05_concurrency/09_for_update_wrong.sql)).
2. **Работает только на `READ COMMITTED`.** На `REPEATABLE READ` вторая сессия дожидается блокировки,
   но проверяет пересечение по старому снимку и видит 0 броней вместо одной
   (второй прогон [10_for_update.sql](../queries/05_concurrency/10_for_update.sql)).

### Подход 2. `EXCLUDE` constraint и обработка ошибки

Сценарий: [11_exclude.sql](../queries/05_concurrency/11_exclude.sql),
код: `book_with_exclude` там же. Проверки в приложении нет: `INSERT`, а пересечение отклоняет
ограничение `booking_no_overlap` из практики 2:

```
B> INSERT INTO booking … 11:00–13:00 …;
   ... ждёт: B заблокирован сессией A
A> COMMIT;
   ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
   (SQLSTATE 23P01)
```

Приложение превращает ошибки БД в ответ пользователю, остальные ошибки не прячет:

```python
except (errors.ExclusionViolation, errors.CheckViolation) as e:      # 23P01, 23514
    if e.diag.constraint_name not in MESSAGES:
        raise
    kind, text = MESSAGES[e.diag.constraint_name]                    # «Комната на это время уже занята…»
    raise kind(text) from e
except errors.DeadlockDetected as e:                                 # 40P01
    raise SlotTaken("Это время прямо сейчас бронирует кто-то другой…") from e
```

### Гонка: 20 клиентов на один слот

`uv run app/bench.py race`, 10 раундов, лог — [logs/05_race.log](logs/05_race.log).

| Подход | Броней на слот | Последний ответ, медиана | Худший раунд | Раундов с deadlock |
|---|---|---|---|---|
| Без защиты | от 13 до 20 | 48 мс | 59 мс | 0 |
| `FOR UPDATE` | 1 | 57 мс | 66 мс | 0 |
| `EXCLUDE`, обычный `INSERT` | 1 | 8 559 мс | **19 076 мс** | 5 из 10 |
| `EXCLUDE` + `ON CONFLICT DO NOTHING` | 1 | 55 мс | 63 мс | 0 |

Двойную бронь все три защищённых варианта исключают. Но у обычного `INSERT` нашлась ловушка: если
вставки попали в один момент, каждая успевает положить свою строку, видит чужую незафиксированную
и ждёт её. Получается deadlock, а СУБД разбирает круг по одной транзакции в секунду
(`deadlock_timeout`), поэтому последний из 20 клиентов ждал 19 секунд.

`INSERT … ON CONFLICT ON CONSTRAINT booking_no_overlap DO NOTHING` вставляет строку предварительно
и при конфликте сам её убирает, поэтому круга не возникает. Вместо ошибки приложение получает 0 строк
и отвечает «слот занят».

Обработка `23P01` всё равно нужна: `ON CONFLICT` есть только у `INSERT`, а перенос брони — это `UPDATE`.

### Нагрузка: 16 клиентов, 32 000 запросов

`uv run app/bench.py load`, лог — [logs/05_load.log](logs/05_load.log). Все подходы получают один и тот же
поток запросов, в таблице — запросов в секунду (медианный из трёх прогонов) и p95.

| Профиль | Отказов | `FOR UPDATE` | `EXCLUDE` | `EXCLUDE` + `ON CONFLICT` |
|---|---|---|---|---|
| 200 комнат, конфликтов мало | 3,1 % | 5 492/с, p95 4,3 мс | 8 646/с, p95 2,3 мс | 8 251/с, p95 2,7 мс |
| одна комната, конфликтов мало | 6,1 % | **1 742/с**, p95 9,9 мс | 8 523/с, p95 2,5 мс | **8 547/с**, p95 2,4 мс |
| одна комната, почти всё занято | 97,1 % | 2 898/с, p95 6,8 мс | 9 395/с, p95 2,3 мс | 8 216/с, p95 2,5 мс |

Без защиты под той же нагрузкой появились двойные брони: 0, 1 и 10 пар по профилям. То есть гонка
случается редко, и на тестах её легко не заметить.

Абсолютные числа зависят от машины (ноутбук, БД в Docker, сеть 0,14 мс), сравнивать стоит отношения.

### Сравнение

| | `SELECT … FOR UPDATE` | `EXCLUDE` |
|---|---|---|
| **Что блокируется** | вся комната до конца транзакции: бронь на 18:00 ждёт бронь на 10:00 ([12](../queries/05_concurrency/12_other_slot_for_update.sql)) | ждут только брони, которые пересекаются по времени ([13](../queries/05_concurrency/13_other_slot_exclude.sql)) |
| **Пропускная способность** | на разных комнатах в 1,5 раза ниже, на одной популярной — в 4,9 раза: запросы к ней идут строго по одному | не зависит от того, одна комната или двести |
| **Запросов к БД на бронь** | 5 (`BEGIN`, блокировка, проверка, `INSERT`, `COMMIT`); чем дальше приложение от БД, тем дольше держится блокировка | 3 (`BEGIN`, `INSERT`, `COMMIT`) |
| **Сложность в приложении** | проверка, порядок блокировок и нужный уровень изоляции — на разработчике | один `INSERT` и разбор ответа |
| **Что если забыть** | любой код, который вставил бронь без блокировки (скрипт, админка), ломает правило | обойти нельзя, правило в схеме |
| **Цена** | дополнительных индексов не нужно | GiST-индекс и расширение `btree_gist`; обычный `INSERT` при отказе оставляет мёртвую строку (31 084 за прогон), с `ON CONFLICT` — 0 |
| **Когда уместнее** | условие не выразить ограничением: лимит броней на пользователя, вместимость, остаток на счёте | пересечение интервалов |

**Вывод.** Для коворкинга берём `EXCLUDE` + `ON CONFLICT DO NOTHING`, а ошибку `23P01` обрабатываем для
переноса броней. `FOR UPDATE` оставляем для правил, которые ограничением не выразить.
