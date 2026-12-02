# ER-диаграмма: коворкинг

Нотация — crow's foot (Mermaid `erDiagram`, GitHub рисует её прямо в браузере).

| Обозначение | Смысл |
|---|---|
| `\|\|` | ровно один (обязательно) |
| `o\|` | ноль или один (необязательно) |
| `o{` | ноль или много |
| `\|{` | один или много |
| `PK` / `FK` / `UK` | первичный / внешний / альтернативный (уникальный) ключ |

```mermaid
erDiagram
    app_user |o--o{ app_user      : "пригласил (referred_by)"
    app_user ||--o{ booking       : "делает"
    location ||--o{ room          : "содержит"
    room     ||--o{ booking       : "бронируется"
    room     ||--o{ room_amenity  : "оснащена"
    amenity  ||--o{ room_amenity  : "стоит в"
    booking  ||--o{ payment       : "оплачивается"
    booking  ||--o{ booking_event : "журнал (идентифицирующая)"

    app_user {
        bigint      user_id     PK
        text        email       UK "уникален без учёта регистра"
        text        full_name
        text        phone          "необязателен, один основной"
        text        role           "member | manager | admin"
        bigint      referred_by FK "рекурсивная связь, NULL = пришёл сам"
        timestamptz created_at
    }
    location {
        bigint location_id PK
        text   name        UK
        text   address
    }
    room {
        bigint  room_id        PK
        bigint  location_id    FK "UK вместе с code"
        text    code              "UK вместе с location_id"
        text    kind              "desk | meeting | office"
        int     capacity          "> 0; у desk = 1"
        numeric price_per_hour    ">= 0"
        boolean is_active
    }
    amenity {
        bigint amenity_id PK
        text   name       UK
    }
    room_amenity {
        bigint room_id    PK, FK
        bigint amenity_id PK, FK
        int    quantity      "> 0"
    }
    booking {
        bigint      booking_id   PK
        bigint      room_id      FK
        bigint      user_id      FK
        timestamptz starts_at       "интервал [starts_at, ends_at)"
        timestamptz ends_at
        int         attendees       "> 0"
        text        status          "pending | confirmed | cancelled | expired | completed"
        numeric     total_price
        timestamptz created_at
        timestamptz cancelled_at    "заполнено <=> status = cancelled"
    }
    payment {
        bigint      payment_id      PK
        bigint      booking_id      FK
        numeric     amount             "> 0"
        text        status             "pending | succeeded | failed | refunded"
        text        provider_txn_id UK
        timestamptz created_at
        timestamptz paid_at
    }
    booking_event {
        bigint      booking_id PK, FK
        int         event_no   PK     "номер события внутри брони"
        text        event_type
        jsonb       payload           "детали события"
        timestamptz created_at
    }
```

## Связи: кардинальность и обязательность

| Связь | Кардинальность | Обязательность | Реализация |
|---|---|---|---|
| `location` — `room` | 1:N | комната обязана быть в локации; локация может быть пустой | `room.location_id NOT NULL` FK |
| `room` — `amenity` | **M:N** | необязательна с обеих сторон | промежуточная таблица `room_amenity` |
| `app_user` — `booking` | 1:N | у брони ровно один владелец; у пользователя может не быть броней | `booking.user_id NOT NULL` FK |
| `room` — `booking` | 1:N | у брони ровно одна комната; комната может быть без броней | `booking.room_id NOT NULL` FK |
| `booking` — `payment` | 1:N | платёж всегда по брони; у брони 0..N попыток, успешная — максимум одна | FK + частичный уникальный индекс |
| `booking` — `booking_event` | 1:N, **идентифицирующая** | событие без брони не существует | PK `(booking_id, event_no)`, FK `ON DELETE CASCADE` |
| `app_user` — `app_user` | 1:N, **рекурсивная** | необязательна с обеих сторон | `app_user.referred_by` FK, NULL — пришёл сам |

## Особые элементы модели

- **Связь M:N** — комнаты и оснащение. Разрешается промежуточной таблицей `room_amenity`
  с составным PK `(room_id, amenity_id)` и собственным атрибутом `quantity` (две доски в одной комнате).
- **Рекурсивная связь** — `app_user.referred_by → app_user.user_id` (реферальная программа:
  кто кого пригласил).
- **Слабая сущность** — `booking_event`. У события нет собственного идентификатора:
  «событие №2 брони 1042» имеет смысл только вместе с бронью, поэтому PK составной
  `(booking_id, event_no)`, а удаление брони каскадно удаляет её события.
- **Многозначные атрибуты:**
  - «оснащение комнаты» (проектор, доска, ТВ…) — многозначный, **вынесен** в `amenity` + `room_amenity`;
  - «телефоны пользователя» — потенциально многозначный; **сознательно храним один** основной
    телефон в `app_user.phone` (по требованиям второй номер не нужен);
  - «детали события» — набор полей разный для разных типов событий, хранится в `booking_event.payload` (`JSONB`).
- **Ключевые атрибуты:** у каждой самостоятельной сущности суррогатный PK (`*_id`, IDENTITY)
  и альтернативный ключ: `app_user.email`, `location.name`, `room (location_id, code)`,
  `amenity.name`, `payment.provider_txn_id`.
