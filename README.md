# Коворкинг: бронирование рабочих мест и переговорных

Учебный проект по курсу баз данных: схема БД для сети коворкингов
(локации, комнаты, брони, оплаты) на PostgreSQL 16 в Docker.

| Практика | Тема | Ветка | Что сдаётся |
|---|---|---|---|
| 1 | Требования, выбор СУБД, окружение | `lab-1` | `docs/requirements.md`, README (выбор СУБД, SQL vs NoSQL, smoke-тест), `docker-compose.yml`, `init.sql`, `queries/01_smoke.sql` |
| 2 | ER-диаграмма и схема с ограничениями | `lab-2` | `docs/er.md`, `schema.sql`, `queries/02_constraints.sql`, README (ключи) |
| 3–4 | SQL vs NoSQL; настройка окружения PostgreSQL | `lab-3-4` | `docs/sql-vs-nosql.md`, `queries/03_sql_vs_nosql.sql`, `scripts/check_env.sh`, `docs/logs/04_env.log` |
| 5 | Транзакции и конкурентный доступ | `lab-5` | `docs/concurrency.md`, `queries/05_concurrency/`, `scripts/two_sessions.py`, `app/` |
| 6 | Индексы и EXPLAIN ANALYZE | `lab-6` | `docs/optimization.md`, `queries/06_optimization/` |

Ветки идут друг за другом: `lab-2` продолжает `lab-1`, `lab-3-4` — `lab-2`, `lab-5` — `lab-3-4`, `lab-6` — `lab-5`; `main` — актуальное состояние.

## Структура репозитория

```
.
├── README.md               — выбор СУБД, SQL vs NoSQL, smoke-тест
├── docker-compose.yml      — PostgreSQL 16 + Adminer
├── .env.example            — параметры подключения (скопировать в .env)
├── init.sql                — точка входа initdb: подключает schema.sql при первом старте
├── schema.sql              — полная схема с ограничениями (практика 2)
├── queries/
│   ├── 01_smoke.sql        — smoke-запросы + негативный тест FK
│   ├── 02_constraints.sql  — позитивные и негативные тесты всех ограничений
│   ├── 03_sql_vs_nosql.sql — одни и те же запросы в реляционной и документной модели
│   ├── 05_concurrency/     — сценарии для двух сессий: аномалии, deadlock, двойная бронь
│   └── 06_optimization/    — 1 млн броней, сравнение индексов, партиционирование
├── app/                    — создание брони из приложения (Python) и нагрузочный тест
├── scripts/
│   ├── check_env.sh        — проверка окружения: compose, healthy, схема, psql, Adminer
│   ├── two_sessions.py     — проигрывает сценарии практики 5 в двух сессиях psql
│   └── er_diagram.py       — генерирует docs/er.svg
└── docs/
    ├── requirements.md     — анализ требований
    ├── er.md, er.svg       — ER-диаграмма (crow's foot) и как её читать
    ├── sql-vs-nosql.md     — подробное сравнение SQL и документной модели
    ├── concurrency.md      — аномалии изоляции, deadlock, защита от двойной брони
    ├── optimization.md     — замеры до/после, выбор индекса, партиции
    └── logs/               — логи выполнения скриптов
```

## Быстрый старт

```bash
cp .env.example .env
docker compose up -d
docker compose ps            # дождаться статуса healthy
```

Или одной командой, с проверкой всех критериев приёмки окружения:

```bash
./scripts/check_env.sh            # --fresh — пересоздать БД с нуля (удалит данные)
```

Подключение:

- psql: `docker compose exec db psql -U app -d coworking`
- Adminer: <http://localhost:8080> → система PostgreSQL, сервер `db`, пользователь/пароль/БД `app`/`app`/`coworking`.

Если порт 5432 занят — поменять `POSTGRES_PORT` в `.env`.
`init.sql` выполняется только при первом старте с пустым томом. Если схема поменялась —
`docker compose down -v && docker compose up -d` (удаляет том с данными).

## Требования

Полный анализ — в [docs/requirements.md](docs/requirements.md): 4 роли, 8 сценариев
(из них 4 граничных), 8 сущностей, связи, 9 проверяемых бизнес-правил,
профиль нагрузки и нефункциональные требования.

## Выбор СУБД

| Критерий | PostgreSQL 16 | MySQL 8 (InnoDB) | SQL Server 2022 |
|---|---|---|---|
| **Модель данных и JSON** | Реляционная + `JSONB` (бинарный, индексируется GIN), массивы, диапазонные типы (`tstzrange`) | Реляционная + `JSON` (бинарный); индексы только через генерируемые столбцы / multi-valued index; диапазонных типов нет | Реляционная; JSON хранится в `NVARCHAR` + функции `JSON_VALUE`/`OPENJSON`, индексы через вычисляемые столбцы |
| **Транзакции и изоляция (MVCC)** | MVCC «из коробки», по умолчанию Read Committed; Repeatable Read и настоящий Serializable (SSI) | MVCC, по умолчанию Repeatable Read с gap-блокировками; Serializable на блокировках | По умолчанию блокировки; версионирование (RCSI/Snapshot) включается отдельно и хранит версии в tempdb |
| **Ограничения целостности** | PK, FK, UNIQUE, CHECK, частичные уникальные индексы, **EXCLUDE** (запрет пересечения интервалов декларативно) | PK, FK, UNIQUE, CHECK (с 8.0.16); частичных индексов и EXCLUDE нет → пересечения только триггером/в приложении | PK, FK, UNIQUE, CHECK, фильтрованные индексы; EXCLUDE нет → триггер или блокировки |
| **RLS и безопасность** | Встроенный Row-Level Security (`CREATE POLICY`), роли, SSL, `pgcrypto` | RLS нет — только представления и права на объекты | RLS через security policy + функции-предикаты, Dynamic Data Masking, Always Encrypted |
| **Экосистема и инструменты** | `EXPLAIN (ANALYZE, BUFFERS)`, `pg_stat_statements`, `auto_explain`, psql, pgAdmin, DBeaver, расширения (PostGIS, TimescaleDB) | `EXPLAIN ANALYZE`, performance_schema, sys schema, MySQL Workbench | Планы выполнения, Query Store, DMV, SSMS — сильные, но Windows-ориентированные инструменты |
| **Стоимость / облако** | Бесплатно (PostgreSQL License); managed везде: Yandex Managed PostgreSQL, VK Cloud, AWS RDS, Cloud SQL | Community бесплатна (GPL), Enterprise платная; managed везде | Коммерческая лицензия по ядрам (Express бесплатна, но ≤ 10 ГБ на БД); покупка лицензий в РФ затруднена |

### Вывод

Выбираем **PostgreSQL 16**. Ключевое правило предметной области — «нет двух активных
броней одной комнаты с пересечением по времени» (BR-1) — в PostgreSQL выражается
одним декларативным `EXCLUDE`-ограничением и защищает от гонки двух одновременных
броней (сценарий 4); в MySQL и SQL Server то же самое пришлось бы делать триггером
с явными блокировками. Частичный уникальный индекс закрывает правило «не более одного
успешного платежа» (BR-6), встроенный RLS — изоляцию участников и менеджеров
по данным (раздел «Безопасность»), а `JSONB` — гибкий `payload` событий брони.
Объёмы — до миллионов строк в год при OLTP-нагрузке с отчётами на реплике —
комфортны для одной инстанции PostgreSQL; СУБД бесплатна и есть в managed-виде
у российских облаков.

## SQL vs NoSQL

> Подробная версия с живым прогоном обеих моделей на одних данных —
> [docs/sql-vs-nosql.md](docs/sql-vs-nosql.md) (практика 3).

**Сценарий:** журнал событий бронирования — каждое изменение брони (`created`, `paid`,
`cancelled`, `expired`, …) записывается как событие с произвольными деталями
(способ оплаты, причина отмены, кто отменил).

**Какие запросы нужны:**

1. История конкретной брони по времени (экран «детали брони», разбор жалоб).
2. Последние события по броням конкретного пользователя.
3. Отчёт: сколько отмен и просроченных оплат по каждой локации за месяц.
4. Поиск аномалий: оплата пришла после того, как бронь перешла в `expired`.

**Нужны ли JOIN и транзакции:**

- Запросы 1–2 читают события одной брони/пользователя — JOIN не нужен, если владелец
  и бронь лежат рядом.
- Запросы 3–4 — JOIN событий с бронями, комнатами и локациями (событие само не знает
  локацию) или с платежами.
- Транзакции **обязательны**: «создать бронь + записать событие `created`» и
  «пометить платёж успешным + подтвердить бронь + записать `paid`» должны пройти
  целиком или не пройти вовсе. Иначе возможна оплаченная, но не подтверждённая бронь.

**Как выглядит схема:**

Реляционный вариант — отдельная таблица, связанная с бронью внешним ключом;
изменчивые детали — в `JSONB`:

```sql
CREATE TABLE booking_event (
    booking_id BIGINT      NOT NULL REFERENCES booking (booking_id) ON DELETE CASCADE,
    event_no   INT         NOT NULL,
    event_type TEXT        NOT NULL CHECK (event_type IN ('created', 'paid', 'cancelled', 'expired')),
    payload    JSONB       NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (booking_id, event_no)
);
```

Документный вариант (MongoDB) — события вложены в документ брони, вместе с копией
нужных полей комнаты и локации:

```json
{
  "_id": 1042,
  "user":  { "id": 7, "email": "alice@example.com" },
  "room":  { "id": 3, "code": "A101", "location": "Центр" },
  "period": { "from": "2027-03-01T10:00:00+03:00", "to": "2027-03-01T12:00:00+03:00" },
  "status": "cancelled",
  "events": [
    { "type": "created",   "at": "2027-02-20T09:00:00Z" },
    { "type": "paid",      "at": "2027-02-20T09:03:00Z", "provider": "yookassa", "amount": 3000 },
    { "type": "cancelled", "at": "2027-02-25T18:00:00Z", "reason": "заболел", "by": "user" }
  ]
}
```

| | Реляционная модель (PostgreSQL) | Документная модель (MongoDB) |
|---|---|---|
| Запрос 1 (история брони) | `WHERE booking_id = ?` по PK | чтение одного документа — проще всего |
| Запрос 3 (отчёт по локациям) | JOIN `booking_event → booking → room → location` + `GROUP BY` | `$unwind` + `$group` по копии `room.location`; при переименовании локации надо обновлять все документы |
| Целостность | FK: событие без брони невозможно, `CHECK` на тип события, EXCLUDE на брони | на стороне приложения; схема документа не проверяется (или JSON Schema validator) |
| Транзакции | ACID для нескольких таблиц | атомарно в пределах одного документа; мультидокументные транзакции есть, но дороже |
| Гибкость деталей события | `JSONB` в колонке `payload` | естественная |
| Рост данных | миллионы строк — обычная таблица с индексами | массив `events` растёт внутри документа (лимит 16 МБ на документ) |

**Вывод:** берём **реляционную модель в PostgreSQL**, а изменчивые детали события
храним в `JSONB`. Бронь, платёж и событие связаны (FK) и меняются в одной транзакции —
это и есть сильная сторона SQL. Отчёты по локациям требуют JOIN, которые в
документной модели пришлось бы заменять денормализацией. Объёмы (миллионы событий
в год) не требуют горизонтального шардирования, ради которого обычно берут MongoDB.
Гибкость схемы, ради которой выбрали бы документы, даёт колонка `JSONB` —
без второй СУБД в проекте.

## Smoke-тест

Запуск:

```bash
docker compose exec -T db psql -U app -d coworking -a < queries/01_smoke.sql
```

Пункты 1–3 выполняются успешно, пункт 4 (бронь на несуществующие комнату и
пользователя) падает с ошибкой нарушения внешнего ключа. Полный лог —
[docs/logs/01_smoke.log](docs/logs/01_smoke.log):

```
-- queries/01_smoke.sql — smoke-тест окружения (практика 1, обновлён под схему практики 2).
-- Запуск: docker compose exec -T db psql -U app -d coworking -a < queries/01_smoke.sql
-- Скрипт можно запускать повторно: вставки идемпотентны (ON CONFLICT DO NOTHING).
-- 1. Версия
SELECT version();
                                                          version                                                           
----------------------------------------------------------------------------------------------------------------------------
 PostgreSQL 16.16 (Debian 16.16-1.pgdg13+1) on aarch64-unknown-linux-gnu, compiled by gcc (Debian 14.2.0-19) 14.2.0, 64-bit
(1 row)

-- 2. Вставка корректных данных
INSERT INTO location (name, address) VALUES ('Центр', 'Москва, Тверская ул., 1')
ON CONFLICT (name) DO NOTHING;
INSERT 0 1
INSERT INTO room (location_id, code, capacity, price_per_hour)
SELECT location_id, v.code, v.capacity, v.price
FROM location, (VALUES ('A101', 4, 1500.00), ('A102', 6, 2000.00)) AS v (code, capacity, price)
WHERE location.name = 'Центр'
ON CONFLICT (location_id, code) DO NOTHING;
INSERT 0 2
INSERT INTO app_user (email, full_name) VALUES ('a@example.com', 'Alice')
ON CONFLICT DO NOTHING;
INSERT 0 1
-- 3. Чтение
SELECT r.room_id, l.name AS location, r.code, r.kind, r.capacity, r.price_per_hour
FROM room r JOIN location l USING (location_id);
 room_id | location | code |  kind   | capacity | price_per_hour 
---------+----------+------+---------+----------+----------------
       1 | Центр    | A101 | meeting |        4 |        1500.00
       2 | Центр    | A102 | meeting |        6 |        2000.00
(2 rows)

SELECT user_id, email, full_name, role FROM app_user;
 user_id |     email     | full_name |  role  
---------+---------------+-----------+--------
       1 | a@example.com | Alice     | member
(1 row)

-- 4. Негативный тест FK: бронь на несуществующие комнату и пользователя.
-- Ожидается: ERROR: insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (999999, 999999, '2027-03-01 10:00+03', '2027-03-01 12:00+03', 3000);
ERROR:  insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
DETAIL:  Key (room_id)=(999999) is not present in table "room".
```

## ER-диаграмма и схема

- ER-диаграмма в нотации crow's foot — [docs/er.md](docs/er.md): 8 сущностей, связь M:N
  (`room` — `amenity` через `room_amenity`), рекурсивная связь (`app_user.referred_by`),
  слабая сущность (`booking_event`), отмечены ключи и многозначные атрибуты.
- DDL — [schema.sql](schema.sql). Чек-лист практики 2:

| Требование | Где в схеме |
|---|---|
| Суррогатный PK + альтернативный ключ | `*_id GENERATED ALWAYS AS IDENTITY`; `app_user.email` (уникален без учёта регистра), `location.name`, `room (location_id, code)`, `amenity.name`, `payment.provider_txn_id` |
| NOT NULL по требованиям | все обязательные поля; необязательны только `phone`, `referred_by`, `cancelled_at`, `paid_at`, `provider_txn_id` |
| FK с обоснованным ON DELETE | `RESTRICT` для истории и денег (брони, платежи, комнаты, локации), `CASCADE` для зависимых по смыслу (`room_amenity`, `booking_event`), `SET NULL` для `referred_by` — обоснование комментарием у каждого FK |
| ≥ 2 CHECK | 20+ штук: вместимость, цены, статусы, длительность брони, «отменена ⇔ есть время отмены», desk на 1 человека… |
| ≥ 1 DEFAULT | `role`, `kind`, `is_active`, `status`, `attendees`, `quantity`, `payload`, `created_at` |
| Exclusion constraint | `booking_no_overlap`: `EXCLUDE USING gist (room_id WITH =, tstzrange(starts_at, ends_at, '[)') WITH &&) WHERE (status IN ('pending','confirmed'))` |
| ≥ 3 COMMENT ON | 11 комментариев к таблицам, колонкам и ограничению |

## Проверка ограничений

[queries/02_constraints.sql](queries/02_constraints.sql) — на каждое ограничение есть
позитивный тест `[POS]` и негативный `[NEG]` с ожидаемой ошибкой в комментарии.
Скрипт работает в одной транзакции с `ON_ERROR_ROLLBACK` и в конце делает `ROLLBACK`,
поэтому его можно запускать повторно.

```bash
docker compose exec -T db psql -U app -d coworking -a < queries/02_constraints.sql
```

Результат ([docs/logs/02_constraints.log](docs/logs/02_constraints.log)): **45 негативных
тестов — все упали ровно с ожидаемой ошибкой, 15 позитивных — прошли.** Например, двойная бронь:

```
-- [NEG] EXCLUDE (BR-1): пересечение 11:00–13:00 с активной бронью той же комнаты — «двойная бронь»
-- ожидается: ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
VALUES (:a101, :bob, '2027-03-01 11:00+03', '2027-03-01 13:00+03', 3000);
ERROR:  conflicting key value violates exclusion constraint "booking_no_overlap"
DETAIL:  Key (room_id, tstzrange(starts_at, ends_at, '[)'::text))=(3, ["2027-03-01 08:00:00+00","2027-03-01 10:00:00+00")) conflicts with existing key (room_id, tstzrange(starts_at, ends_at, '[)'::text))=(3, ["2027-03-01 07:00:00+00","2027-03-01 09:00:00+00")).
```

## Ключи

**Аргументы «за» суррогатный ключ:**
1. Стабильность — не меняется, когда меняются бизнес-данные (email, код комнаты),
   поэтому не нужно каскадно переписывать внешние ключи.
2. Компактность и единообразие — `BIGINT` в 8 байт: дешёвые FK, индексы и JOIN,
   одинаковый тип ключа во всей схеме.

**Аргументы «за» естественный ключ:**
1. Несёт смысл и уникальность сам по себе — не нужен лишний столбец и индекс,
   часть запросов обходится без JOIN (код комнаты виден прямо в брони).
2. Защищает от дублей «по смыслу»: с одним суррогатным ключом легко завести двух
   пользователей с одинаковым email. Поэтому естественный ключ мы всё равно
   держим как альтернативный (`UNIQUE`).

### Пример 1. Пользователь: `user_id` vs `email`

- **Выбрали:** PK — суррогатный `user_id`; `email` — альтернативный ключ
  (`UNIQUE INDEX app_user_email_uq ON app_user (lower(email))`).
- **Почему:** email меняется (сменил почту, обезличивание по 152-ФЗ), это длинный текст
  с регистронезависимым сравнением, и это персональные данные, которые не хочется
  копировать во все таблицы со ссылками на пользователя.
- **Что будет при изменении естественного ключа.** Если бы PK был `email`, смена почты
  означала бы `ON UPDATE CASCADE` во все брони пользователя: переписываются сотни строк
  `booking` (и в будущем `payment`, логи), они блокируются на время транзакции, в каждой
  меняется запись в индексе `booking_user_idx`, растёт WAL и «мёртвые» версии строк (MVCC).
  Без `ON UPDATE CASCADE` смена email была бы просто запрещена. С суррогатным ключом
  меняется одна строка `app_user` и одна запись в `app_user_email_uq`.
- **Влияние на FK и индексы:** FK `booking.user_id` — `BIGINT` (8 байт) вместо текста
  на 20–40 байт, индекс по FK меньше, JOIN по целому быстрее.

### Пример 2. Комната: `room_id` vs `(location_id, code)`

- **Выбрали:** PK — суррогатный `room_id`; естественный ключ составной —
  `UNIQUE (location_id, code)`, потому что код `A101` уникален только внутри локации.
- **Что будет при изменении естественного ключа.** При перепланировке комнату
  переименовывают (`A101` → `A101-big`) или переносят в другую локацию. Если бы PK был
  `(location_id, code)`, пришлось бы переписать все брони комнаты и всё её оснащение,
  а для активных броней — ещё и пересчитать exclusion-индекс. С суррогатным ключом —
  одна строка в `room`.
- **Влияние на FK и индексы:** FK `booking.room_id` и `room_amenity.room_id` — одна
  колонка вместо двух; exclusion-индекс `booking_no_overlap` строится по
  `(room_id, интервал)`, а не по `(location_id, code, интервал)`. Уникальный индекс
  `room_location_code_uq` начинается с `location_id` и заодно служит индексом для
  FK `room.location_id`.

### Где естественный ключ — правильный выбор

`booking_event` — слабая сущность с составным PK `(booking_id, event_no)`, `room_amenity` —
PK из двух FK. Эти ключи никогда не меняются (события только дописываются, связь
либо есть, либо нет), поэтому проблем каскадного изменения нет, а суррогатный `id`
был бы лишним столбцом и лишним индексом.

**Вывод:** для сущностей, на которые ссылаются другие таблицы и чей естественный
идентификатор может меняться, — суррогатный PK + `UNIQUE` на естественный ключ.
Для таблиц-связей и слабых сущностей с неизменяемыми идентификаторами — составной
естественный PK.

## Вопросы к практике 2

**Какое ограничение оказалось сложнее всего сформулировать?**
Запрет пересечения броней `booking_no_overlap`. Понадобилось: расширение `btree_gist`
(чтобы сравнивать `room_id` через `=` в GiST-индексе); полуоткрытый интервал `'[)'`,
иначе брони 10–12 и 12–13 конфликтовали бы; условие `WHERE status IN ('pending','confirmed')`,
чтобы отменённые и просроченные брони не держали слот. И нужно помнить, что ограничение
срабатывает и на `UPDATE`: «оживить» отменённую бронь нельзя, если слот уже заняли.

**Где пришлось выбирать между «строго» и «гибко»?**
- *Участников не больше вместимости (BR-3)* — гибко. `CHECK` не может заглянуть в другую
  таблицу, а триггер проверял бы только момент вставки: вместимость комнаты может
  уменьшиться после ремонта, и старые брони стали бы «невалидными». Проверяем в приложении
  и контрольным запросом.
- *Email* — `CHECK` по простой регулярке, а не по полному RFC 5322: строгая проверка
  отрезала бы валидные адреса, настоящая проверка — письмо с подтверждением.
- *Телефон* — гибко (необязателен), но если указан — строго в формате E.164.
- *Статусы* — `TEXT + CHECK`, а не `ENUM`: новый статус добавляется заменой `CHECK`,
  без `ALTER TYPE`.
- *Удаление* — строго: везде `RESTRICT` и деактивация (`is_active`) вместо удаления;
  `CASCADE` только там, где зависимая строка без родителя бессмысленна.

## Практики 3–4

Задания практик 3 и 4 дословно повторяют задания 3 и 4 практики 1 (SQL vs NoSQL и
настройка окружения), поэтому базовые версии уже есть в ветке `lab-1`. В рамках
практик 3–4 они доведены до проверяемого состояния:

**Практика 3 — SQL vs NoSQL.** Сравнение больше не только «на словах»:
[queries/03_sql_vs_nosql.sql](queries/03_sql_vs_nosql.sql) загружает 93 брони и 269 событий,
собирает из них «коллекцию» документов (`JSONB`, как в MongoDB) и выполняет одни и те же
4 запроса в обеих моделях. Результаты совпадают, а разница видна на деле: переименование
локации — `UPDATE 1` против `UPDATE 62`, событие для несуществующей брони — ошибка `CHECK`/FK
против молча сохранённого мусора. Разбор и вывод — [docs/sql-vs-nosql.md](docs/sql-vs-nosql.md).

```bash
docker compose exec -T db psql -U app -d coworking -a < queries/03_sql_vs_nosql.sql
```

**Практика 4 — окружение PostgreSQL.** Файлы `.env.example`, `.gitignore`,
`docker-compose.yml` — по шаблону; `init.sql` применяется автоматически при первом
старте (с практики 2 он подключает `schema.sql`). Все критерии приёмки проверяет
[scripts/check_env.sh](scripts/check_env.sh): контейнер `healthy`, схема на месте
(8 таблиц, `btree_gist`, 20 CHECK, 8 FK, 1 EXCLUDE), psql подключается, Adminer отвечает
HTTP 200. Лог прогона с нуля (`--fresh`) — [docs/logs/04_env.log](docs/logs/04_env.log):

```
$ docker compose ps
NAME            IMAGE            COMMAND                  SERVICE   CREATED         STATUS                   PORTS
course_db       postgres:16      "docker-entrypoint.s…"   db        6 seconds ago   Up 6 seconds (healthy)   0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp
sql-adminer-1   adminer:latest   "entrypoint.sh docke…"   adminer   6 seconds ago   Up Less than a second    0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp
...
Adminer http://localhost:8080 -> HTTP 200

OK: окружение готово (БД coworking на порту 5432, Adminer на 8080)
```

Если порт 5432 занят — `POSTGRES_PORT=5433` в `.env` и `docker compose up -d`.

## Практика 5

Аномалии изоляции, deadlock и защита от двойной брони воспроизведены в двух сессиях psql.
Отчёт с шагами, логами и выводами — [docs/concurrency.md](docs/concurrency.md).

```bash
docker compose exec -T db psql -X -U app -d coworking < queries/05_concurrency/00_setup.sql
python3 scripts/two_sessions.py     # 27 прогонов: сценарии × уровни изоляции
uv run app/bench.py race            # 20 клиентов бронируют один слот
uv run app/bench.py load            # FOR UPDATE против EXCLUDE под нагрузкой, около 5 минут
```

Опыты идут в отдельной базе `coworking_lab5`, основная не затрагивается. `bench.py` нужен
[uv](https://docs.astral.sh/uv/) либо `pip install "psycopg[binary]"`.

## Практика 6

Миллион броней, три медленных запроса, сравнение шести индексов и партиционирование по месяцам.
Отчёт с замерами и планами — [docs/optimization.md](docs/optimization.md).

```bash
docker compose exec -T db psql -X -U app -d coworking         < queries/06_optimization/01_generate.sql
docker compose exec -T db psql -X -a -U app -d coworking_lab6 < queries/06_optimization/02_indexes.sql
docker compose exec -T db psql -X -a -U app -d coworking_lab6 < queries/06_optimization/03_partitioning.sql
```

Все три скрипта вместе выполняются меньше минуты, опыты идут в отдельной базе `coworking_lab6`.
