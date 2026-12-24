"""Создание брони двумя способами защиты от двойного бронирования (практика 5, часть 3).

book_with_lock     — подход 1: SELECT ... FOR UPDATE по комнате + проверка пересечения в приложении.
book_with_exclude  — подход 2: просто INSERT, пересечение ловит EXCLUDE constraint booking_no_overlap,
                     а приложение переводит ошибку БД в понятный пользователю отказ.

Обе функции возвращают booking_id либо бросают SlotTaken / InvalidBooking.
"""
from psycopg import errors

ACTIVE = "status IN ('pending', 'confirmed')"


class SlotTaken(Exception):
    """Комната на это время уже занята — нормальный бизнес-отказ, а не сбой."""


class InvalidBooking(Exception):
    """Данные брони нарушают правила (длительность, комната не найдена и т.п.)."""


# Имя ограничения в БД -> что показать пользователю.
MESSAGES = {
    "booking_no_overlap": (SlotTaken, "Комната на это время уже занята, выберите другой слот"),
    "booking_duration_chk": (InvalidBooking, "Бронь должна длиться от 30 минут до 12 часов"),
}


def book_with_lock(conn, room_id, user_id, starts_at, ends_at, table="booking_plain", lock=True):
    """Подход 1. Таблице EXCLUDE не нужен: целостность держится на том, что ВСЕ бронируют через эту функцию.

    Блокируем строку комнаты, а не брони: пока слот свободен, броней ещё нет и блокировать нечего.
    Уровень изоляции должен быть READ COMMITTED: на REPEATABLE READ проверка после ожидания
    смотрела бы в старый снимок и не увидела бы только что созданную бронь.
    lock=False — намеренно сломанный вариант без блокировки, только для демонстрации гонки.
    """
    with conn.transaction():
        room = conn.execute(
            f"SELECT price_per_hour FROM room WHERE room_id = %s AND is_active {'FOR UPDATE' if lock else ''}",
            (room_id,)).fetchone()
        if room is None:
            raise InvalidBooking("Комната не найдена или закрыта")
        busy = conn.execute(
            f"""SELECT EXISTS (SELECT 1 FROM {table}
                               WHERE room_id = %s AND {ACTIVE}
                                 AND starts_at < %s AND ends_at > %s
                                 AND starts_at > %s::timestamptz - interval '12 hours')""",   # BR-2: дольше не бывает
            (room_id, ends_at, starts_at, starts_at)).fetchone()[0]
        if busy:
            raise SlotTaken(MESSAGES["booking_no_overlap"][1])
        hours = (ends_at - starts_at).total_seconds() / 3600
        return conn.execute(
            f"""INSERT INTO {table} (room_id, user_id, starts_at, ends_at, total_price)
                VALUES (%s, %s, %s, %s, round(%s * %s::numeric, 2)) RETURNING booking_id""",
            (room_id, user_id, starts_at, ends_at, room[0], hours)).fetchone()[0]


def book_with_exclude(conn, room_id, user_id, starts_at, ends_at, on_conflict=True):
    """Подход 2. Один INSERT: пересечение невозможно, каким бы путём бронь ни попала в таблицу.

    on_conflict=True  — INSERT ... ON CONFLICT DO NOTHING: вместо ошибки вернётся 0 строк. Рабочий вариант.
    on_conflict=False — обычный INSERT: отказ приходит ошибкой 23P01, а при точном совпадении
                        по времени — ошибкой 40P01, причём через секунды ожидания (см. docs/concurrency.md).
    """
    try:
        with conn.transaction():
            row = conn.execute(
                f"""INSERT INTO booking (room_id, user_id, starts_at, ends_at, total_price)
                    SELECT room_id, %s, %s, %s,
                           round(price_per_hour * extract(epoch FROM %s::timestamptz - %s::timestamptz) / 3600, 2)
                    FROM room WHERE room_id = %s AND is_active
                    {'ON CONFLICT ON CONSTRAINT booking_no_overlap DO NOTHING' if on_conflict else ''}
                    RETURNING booking_id""",
                (user_id, starts_at, ends_at, ends_at, starts_at, room_id)).fetchone()
    except (errors.ExclusionViolation, errors.CheckViolation) as e:      # 23P01, 23514
        if e.diag.constraint_name not in MESSAGES:
            raise                                                       # неизвестное ограничение не прячем
        kind, text = MESSAGES[e.diag.constraint_name]
        raise kind(text) from e
    except errors.DeadlockDetected as e:                                # 40P01
        # Две вставки на один слот в один момент: каждая уже положила свою строку, увидела чужую
        # незакоммиченную и ждёт её. СУБД снимает одну из них; последняя оставшаяся проходит,
        # поэтому для проигравшей это такой же отказ. Повторять INSERT нельзя: повтор
        # снова встаёт в тот же круг, и гонка не заканчивается.
        raise SlotTaken("Это время прямо сейчас бронирует кто-то другой, выберите другой слот") from e

    if row:
        return row[0]
    # 0 строк: либо сработал ON CONFLICT, либо нет такой комнаты.
    if conn.execute("SELECT 1 FROM room WHERE room_id = %s AND is_active", (room_id,)).fetchone():
        raise SlotTaken(MESSAGES["booking_no_overlap"][1])
    raise InvalidBooking("Комната не найдена или закрыта")
