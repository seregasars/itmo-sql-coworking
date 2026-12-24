-- schema.sql — полная схема БД «Коворкинг» (практика 2).
--
-- Применение вручную:  psql -v ON_ERROR_STOP=1 -U app -d coworking -f schema.sql
-- В Docker применяется автоматически: init.sql подключает этот файл при первом старте.
--
-- Соглашения:
--   * у каждой «самостоятельной» сущности суррогатный PK (IDENTITY) + альтернативный ключ (UNIQUE);
--   * интервал брони полуоткрытый [starts_at, ends_at): 10:00–12:00 и 12:00–13:00 не пересекаются;
--   * ON DELETE у каждого FK обоснован комментарием рядом.

-- btree_gist нужен, чтобы в одном GiST-индексе сочетать "=" по room_id и "&&" по интервалу (EXCLUDE).
CREATE EXTENSION IF NOT EXISTS btree_gist;


-- =====================================================================
-- Пользователи
-- =====================================================================
CREATE TABLE app_user (
    user_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email       TEXT        NOT NULL CHECK (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    full_name   TEXT        NOT NULL CHECK (btrim(full_name) <> ''),
    phone       TEXT        CHECK (phone ~ '^\+[0-9]{10,15}$'),          -- необязателен; формат E.164
    role        TEXT        NOT NULL DEFAULT 'member'
                            CHECK (role IN ('member', 'manager', 'admin')),
    -- Рекурсивная связь «кто пригласил». ON DELETE SET NULL: если пригласившего обезличили/удалили,
    -- приглашённый пользователь остаётся, просто теряется ссылка на реферера.
    referred_by BIGINT      REFERENCES app_user (user_id) ON DELETE SET NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT app_user_no_self_referral_chk CHECK (referred_by <> user_id)
);
-- Альтернативный (естественный) ключ: email уникален без учёта регистра.
CREATE UNIQUE INDEX app_user_email_uq ON app_user (lower(email));
CREATE INDEX app_user_referred_by_idx ON app_user (referred_by);


-- =====================================================================
-- Локации и комнаты
-- =====================================================================
CREATE TABLE location (
    location_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name        TEXT NOT NULL UNIQUE,              -- альтернативный ключ
    address     TEXT NOT NULL
);

CREATE TABLE room (
    room_id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    -- ON DELETE RESTRICT: удаление локации не должно молча стирать комнаты вместе с историей броней.
    location_id    BIGINT        NOT NULL REFERENCES location (location_id) ON DELETE RESTRICT,
    code           TEXT          NOT NULL,
    kind           TEXT          NOT NULL DEFAULT 'meeting'
                                 CHECK (kind IN ('desk', 'meeting', 'office')),
    capacity       INT           NOT NULL CHECK (capacity > 0),
    price_per_hour NUMERIC(10,2) NOT NULL CHECK (price_per_hour >= 0),
    is_active      BOOLEAN       NOT NULL DEFAULT true,   -- вместо удаления комнату деактивируют
    -- Альтернативный ключ: код комнаты уникален в пределах локации (A101 может быть в каждой локации).
    CONSTRAINT room_location_code_uq UNIQUE (location_id, code),
    -- Рабочее место (desk) — строго на одного человека.
    CONSTRAINT room_desk_capacity_chk CHECK (kind <> 'desk' OR capacity = 1)
);


-- =====================================================================
-- Оснащение комнат: многозначный атрибут «оснащение» вынесен в связь M:N
-- =====================================================================
CREATE TABLE amenity (
    amenity_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       TEXT NOT NULL UNIQUE                -- альтернативный ключ
);

CREATE TABLE room_amenity (
    -- ON DELETE CASCADE: строка связи не имеет смысла без комнаты.
    room_id    BIGINT NOT NULL REFERENCES room (room_id) ON DELETE CASCADE,
    -- ON DELETE RESTRICT: нельзя удалить из справочника оснащение, которое ещё стоит в комнатах,
    -- иначе оно молча пропадёт из описания комнат.
    amenity_id BIGINT NOT NULL REFERENCES amenity (amenity_id) ON DELETE RESTRICT,
    quantity   INT    NOT NULL DEFAULT 1 CHECK (quantity > 0),
    PRIMARY KEY (room_id, amenity_id)
);
CREATE INDEX room_amenity_amenity_idx ON room_amenity (amenity_id);


-- =====================================================================
-- Брони
-- =====================================================================
CREATE TABLE booking (
    booking_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    -- ON DELETE RESTRICT: брони — история и основание для платежей; комнату с бронями деактивируют.
    room_id      BIGINT        NOT NULL REFERENCES room (room_id) ON DELETE RESTRICT,
    -- ON DELETE RESTRICT: пользователя с бронями не удаляют, а обезличивают (152-ФЗ + учёт).
    user_id      BIGINT        NOT NULL REFERENCES app_user (user_id) ON DELETE RESTRICT,
    starts_at    TIMESTAMPTZ   NOT NULL,
    ends_at      TIMESTAMPTZ   NOT NULL,
    attendees    INT           NOT NULL DEFAULT 1 CHECK (attendees > 0),
    status       TEXT          NOT NULL DEFAULT 'pending'
                               CHECK (status IN ('pending', 'confirmed', 'cancelled', 'expired', 'completed')),
    total_price  NUMERIC(10,2) NOT NULL CHECK (total_price >= 0),  -- цена фиксируется на момент брони
    created_at   TIMESTAMPTZ   NOT NULL DEFAULT now(),
    cancelled_at TIMESTAMPTZ,
    -- BR-2: от 30 минут до 12 часов (заодно гарантирует ends_at > starts_at).
    CONSTRAINT booking_duration_chk
        CHECK (ends_at - starts_at BETWEEN interval '30 minutes' AND interval '12 hours'),
    -- BR-7: статус «отменена» тогда и только тогда, когда заполнено время отмены.
    CONSTRAINT booking_cancelled_at_chk
        CHECK ((status = 'cancelled') = (cancelled_at IS NOT NULL)),
    -- BR-1: на одну комнату нет двух активных броней с пересечением по времени.
    -- Отменённые/просроченные/завершённые брони слот не держат.
    CONSTRAINT booking_no_overlap EXCLUDE USING gist (
        room_id WITH =,
        tstzrange(starts_at, ends_at, '[)') WITH &&
    ) WHERE (status IN ('pending', 'confirmed'))
);
CREATE INDEX booking_room_starts_idx ON booking (room_id, starts_at);
CREATE INDEX booking_user_idx        ON booking (user_id);
-- Практика 6: поиск по периоду, по статусу + периоду и агрегат по комнатам (docs/optimization.md).
CREATE INDEX booking_starts_status_idx ON booking (starts_at, status);


-- =====================================================================
-- Платежи
-- =====================================================================
CREATE TABLE payment (
    payment_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    -- ON DELETE RESTRICT: финансовые записи не удаляются вместе с бронью (бухучёт, споры с клиентом).
    booking_id      BIGINT        NOT NULL REFERENCES booking (booking_id) ON DELETE RESTRICT,
    amount          NUMERIC(10,2) NOT NULL CHECK (amount > 0),
    status          TEXT          NOT NULL DEFAULT 'pending'
                                  CHECK (status IN ('pending', 'succeeded', 'failed', 'refunded')),
    provider_txn_id TEXT          UNIQUE,          -- альтернативный ключ; NULL, пока провайдер не ответил
    created_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
    paid_at         TIMESTAMPTZ,
    -- Время оплаты есть ровно у тех платежей, деньги по которым реально прошли.
    CONSTRAINT payment_paid_at_chk
        CHECK ((status IN ('succeeded', 'refunded')) = (paid_at IS NOT NULL))
);
-- BR-6: не более одного успешного платежа на бронь (частичный уникальный индекс).
CREATE UNIQUE INDEX payment_one_success_per_booking ON payment (booking_id) WHERE status = 'succeeded';
CREATE INDEX payment_booking_idx ON payment (booking_id);


-- =====================================================================
-- Журнал событий брони — слабая сущность: идентифицируется через бронь + порядковый номер
-- =====================================================================
CREATE TABLE booking_event (
    -- ON DELETE CASCADE: событие не существует без брони (идентифицирующая связь).
    booking_id BIGINT      NOT NULL REFERENCES booking (booking_id) ON DELETE CASCADE,
    event_no   INT         NOT NULL CHECK (event_no > 0),
    event_type TEXT        NOT NULL CHECK (event_type IN
                   ('created', 'confirmed', 'paid', 'cancelled', 'expired', 'completed', 'refunded')),
    payload    JSONB       NOT NULL DEFAULT '{}'::jsonb,  -- детали: причина отмены, провайдер и т.п.
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (booking_id, event_no)
);


-- =====================================================================
-- Комментарии к объектам схемы
-- =====================================================================
COMMENT ON TABLE  app_user                IS 'Пользователи: участники коворкинга, менеджеры локаций, администраторы';
COMMENT ON COLUMN app_user.email          IS 'Альтернативный ключ, уникален без учёта регистра (индекс app_user_email_uq)';
COMMENT ON COLUMN app_user.referred_by    IS 'Кто пригласил пользователя (рекурсивная связь), NULL — пришёл сам';
COMMENT ON TABLE  room                    IS 'Бронируемые помещения: рабочие места (desk), переговорные, офисы';
COMMENT ON COLUMN room.is_active          IS 'false — комната выведена из оборота; вместо удаления, чтобы сохранить историю броней';
COMMENT ON TABLE  room_amenity            IS 'Оснащение комнаты (M:N room–amenity): многозначный атрибут вынесен в отдельную таблицу';
COMMENT ON TABLE  booking                 IS 'Бронь комнаты на полуоткрытый интервал [starts_at, ends_at)';
COMMENT ON COLUMN booking.total_price     IS 'Цена, зафиксированная в момент брони; не пересчитывается при смене тарифа';
COMMENT ON CONSTRAINT booking_no_overlap ON booking
                                          IS 'BR-1: нет двух активных (pending/confirmed) броней одной комнаты с пересечением';
COMMENT ON TABLE  payment                 IS 'Попытки оплаты брони; успешная — не более одной на бронь';
COMMENT ON TABLE  booking_event           IS 'Журнал событий брони (слабая сущность, PK = booking_id + event_no)';
