-- init.sql — минимальный каркас схемы «Коворкинг» (практика 1).
-- Выполняется автоматически при первом старте контейнера
-- (docker-entrypoint-initdb.d, только если том pgdata пустой).

-- Пользователь системы (участник коворкинга, менеджер, администратор).
CREATE TABLE app_user (
    user_id    BIGSERIAL PRIMARY KEY,
    email      TEXT        NOT NULL UNIQUE CHECK (position('@' in email) > 1),
    full_name  TEXT        NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Бронируемое помещение: переговорная, рабочее место, офис.
CREATE TABLE room (
    room_id  BIGSERIAL PRIMARY KEY,
    code     TEXT NOT NULL UNIQUE,
    capacity INT  NOT NULL CHECK (capacity > 0)   -- в комнате должно помещаться хотя бы 1 человек
);

-- Бронь комнаты пользователем на интервал времени.
CREATE TABLE booking (
    booking_id BIGSERIAL PRIMARY KEY,
    room_id    BIGINT      NOT NULL REFERENCES room (room_id) ON DELETE RESTRICT,
    user_id    BIGINT      NOT NULL REFERENCES app_user (user_id) ON DELETE RESTRICT,
    starts_at  TIMESTAMPTZ NOT NULL,
    ends_at    TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (ends_at > starts_at)                     -- бронь не может закончиться раньше, чем началась
);
