# Коворкинг: бронирование рабочих мест и переговорных

Учебный проект по курсу баз данных: схема БД для сети коворкингов
(локации, комнаты, брони, оплаты) на PostgreSQL 16 в Docker.

## Структура репозитория

```
.
├── README.md               — выбор СУБД, SQL vs NoSQL, smoke-тест
├── docker-compose.yml      — PostgreSQL 16 + Adminer
├── .env.example            — параметры подключения (скопировать в .env)
├── init.sql                — каркас схемы, применяется автоматически при первом старте
├── queries/
│   └── 01_smoke.sql        — smoke-запросы + негативный тест FK
└── docs/
    ├── requirements.md     — анализ требований
    └── logs/               — логи: окружение (01_env.log) и smoke-тест (01_smoke.log)
```

## Быстрый старт

```bash
cp .env.example .env
docker compose up -d
docker compose ps            # дождаться статуса healthy
```

Подключение:

- psql: `docker compose exec db psql -U app -d coworking`
- Adminer: <http://localhost:8080> → система PostgreSQL, сервер `db`, пользователь/пароль/БД `app`/`app`/`coworking`.

Если порт 5432 занят — поменять `POSTGRES_PORT` в `.env`.
Если `init.sql` поменялся, а схема старая — `docker compose down -v && docker compose up -d`
(удаляет том с данными).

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
-- queries/01_smoke.sql — smoke-тест окружения (практика 1).
-- Запуск: docker compose exec -T db psql -U app -d coworking -a < queries/01_smoke.sql
-- Скрипт можно запускать повторно: вставки идемпотентны (ON CONFLICT DO NOTHING).
-- 1. Версия
SELECT version();
                                                          version                                                           
----------------------------------------------------------------------------------------------------------------------------
 PostgreSQL 16.16 (Debian 16.16-1.pgdg13+1) on aarch64-unknown-linux-gnu, compiled by gcc (Debian 14.2.0-19) 14.2.0, 64-bit
(1 row)

-- 2. Вставка корректных данных
INSERT INTO room (code, capacity) VALUES ('A101', 4), ('A102', 6)
ON CONFLICT (code) DO NOTHING;
INSERT 0 2
INSERT INTO app_user (email, full_name) VALUES ('a@example.com', 'Alice')
ON CONFLICT (email) DO NOTHING;
INSERT 0 1
-- 3. Чтение
SELECT * FROM room;
 room_id | code | capacity 
---------+------+----------
       1 | A101 |        4
       2 | A102 |        6
(2 rows)

SELECT user_id, email, full_name FROM app_user;
 user_id |     email     | full_name 
---------+---------------+-----------
       1 | a@example.com | Alice
(1 row)

-- 4. Негативный тест FK: бронь на несуществующие комнату и пользователя.
-- Ожидается: ERROR: insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
INSERT INTO booking (room_id, user_id, starts_at, ends_at)
VALUES (999999, 999999, '2027-03-01 10:00+03', '2027-03-01 12:00+03');
ERROR:  insert or update on table "booking" violates foreign key constraint "booking_room_id_fkey"
DETAIL:  Key (room_id)=(999999) is not present in table "room".
```
