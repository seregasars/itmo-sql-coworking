# /// script
# requires-python = ">=3.10"
# dependencies = ["psycopg[binary]>=3.2"]
# ///
"""Гонка и нагрузочное сравнение двух подходов к защите от двойной брони (практика 5, часть 3).

    uv run app/bench.py race     # 20 клиентов одновременно бронируют один и тот же слот
    uv run app/bench.py load     # пропускная способность и задержки под нагрузкой

Нужна БД coworking_lab5 (queries/05_concurrency/00_setup.sql).
Без uv:  pip install "psycopg[binary]" && python app/bench.py race
"""
import argparse
import multiprocessing as mp
import os
import random
import statistics
import time
from collections import Counter
from datetime import datetime, timedelta, timezone
from functools import partial
from pathlib import Path

import psycopg

from booking_service import InvalidBooking, SlotTaken, book_with_exclude, book_with_lock

MSK = timezone(timedelta(hours=3))
DAY0 = datetime(2027, 1, 1, tzinfo=MSK)

STRATEGIES = {                       # название: (функция, таблица)
    "без защиты": (partial(book_with_lock, lock=False), "booking_plain"),
    "FOR UPDATE": (book_with_lock, "booking_plain"),
    "EXCLUDE": (partial(book_with_exclude, on_conflict=False), "booking"),
    "EXCLUDE + ON CONFLICT": (book_with_exclude, "booking"),
}
PROFILES = {                         # название: (сколько комнат, на сколько дней вперёд бронируют)
    "Обычная нагрузка: 200 комнат, конфликтов мало": (200, 365),
    "Одна комната, конфликтов мало (календарь на 100 лет)": (1, 36500),
    "Одна комната, почти всё занято (календарь на 3 месяца)": (1, 90),
}


def dsn():
    env = dict(line.split("=", 1) for line in (Path(__file__).parent.parent / ".env").read_text().split() if "=" in line)
    get = lambda key, default: os.environ.get(key, env.get(key, default))
    return (f"host=localhost port={get('POSTGRES_PORT', '5432')} dbname=coworking_lab5 "
            f"user={get('POSTGRES_USER', 'app')} password={get('POSTGRES_PASSWORD', 'app')}")


def connect():
    return psycopg.connect(dsn(), autocommit=True)     # транзакциями управляет booking_service


def reset(conn):
    conn.execute("TRUNCATE booking_plain; TRUNCATE booking CASCADE")
    conn.execute("CHECKPOINT")


def doubles(conn, table):
    conn.execute(f"ANALYZE {table}")
    return conn.execute("SELECT count(*) FROM double_bookings WHERE source = %s", (table,)).fetchone()[0]


# --- гонка за один слот ------------------------------------------------------------------------------
def racer(name, user_id, barrier, results):
    book, _ = STRATEGIES[name]
    with connect() as conn:
        barrier.wait()
        start = time.perf_counter()
        try:
            book(conn, 1, user_id, DAY0.replace(hour=10), DAY0.replace(hour=12))
            answer = "бронь создана"
        except SlotTaken as e:
            answer = f"отказ: {e}"
        results.put((answer, (time.perf_counter() - start) * 1000))


def race(clients, rounds):
    print(f"{clients} клиентов одновременно бронируют комнату 1 на 10:00–12:00, раундов: {rounds}\n"
          "«последний ответ» — через сколько ответ получил самый невезучий клиент раунда")
    with connect() as conn:
        for name, (_, table) in STRATEGIES.items():
            answers, waits, booked, pairs, locked = Counter(), [], [], 0, 0
            for _ in range(rounds):
                reset(conn)
                barrier, results = mp.Barrier(clients), mp.Queue()
                procs = [mp.Process(target=racer, args=(name, u, barrier, results)) for u in range(1, clients + 1)]
                for p in procs:
                    p.start()
                got = [results.get(timeout=120) for _ in procs]
                for p in procs:
                    p.join()
                answers.update(answer for answer, _ in got)
                waits.append(max(ms for _, ms in got))
                locked += any("прямо сейчас" in answer for answer, _ in got)
                booked.append(conn.execute(f"SELECT count(*) FROM {table}").fetchone()[0])
                pairs += doubles(conn, table)
            print(f"\n{name}")
            for answer, n in answers.most_common():
                print(f"  {n:>4} x {answer}")
            print(f"  броней на слот в раундах: от {min(booked)} до {max(booked)}, пар двойных броней всего: {pairs}")
            print(f"  последний ответ: медиана {statistics.median(waits):.0f} мс, худший раунд {max(waits):.0f} мс; "
                  f"раундов с deadlock: {locked} из {rounds}")
        # Ошибка другого ограничения тоже превращается в понятный текст, а не в traceback.
        try:
            book_with_exclude(conn, 1, 1, DAY0, DAY0 + timedelta(minutes=10))
        except InvalidBooking as e:
            print(f"\nбронь на 10 минут -> отказ: {e}")
        reset(conn)


# --- нагрузка ----------------------------------------------------------------------------------------
def client(name, rooms, days, requests, barrier, results, seed):
    """Один клиент. Зерно фиксировано, поэтому все подходы получают один и тот же поток запросов."""
    book, _ = STRATEGIES[name]
    rnd, latencies, taken = random.Random(seed), [], 0
    with connect() as conn:
        barrier.wait()
        for _ in range(requests):
            begin = DAY0 + timedelta(days=rnd.randrange(days), hours=rnd.randrange(8, 21))
            end = begin + timedelta(hours=rnd.choice((1, 2)))
            start = time.perf_counter()
            try:
                book(conn, rnd.randint(1, rooms), rnd.randint(1, 100), begin, end)
            except SlotTaken:
                taken += 1
            latencies.append((time.perf_counter() - start) * 1000)
    results.put((taken, latencies))


def counters(conn, table):
    return conn.execute("""SELECT (SELECT deadlocks FROM pg_stat_database WHERE datname = current_database()),
                                  (SELECT n_tup_ins FROM pg_stat_user_tables WHERE relname = %s)""", (table,)).fetchone()


def measure(conn, name, rooms, days, clients, requests):
    table = STRATEGIES[name][1]
    reset(conn)
    time.sleep(1.2)                                             # статистика доезжает с задержкой до 1 с
    before = counters(conn, table)
    barrier, results = mp.Barrier(clients + 1), mp.Queue()
    procs = [mp.Process(target=client, args=(name, rooms, days, requests, barrier, results, s)) for s in range(clients)]
    for p in procs:
        p.start()
    barrier.wait()
    start = time.perf_counter()
    got = [results.get() for _ in procs]
    elapsed = time.perf_counter() - start
    for p in procs:
        p.join()
    time.sleep(1.2)
    after = counters(conn, table)
    latencies = [x for _, xs in got for x in xs]
    q = statistics.quantiles(latencies, n=100)
    rows = conn.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
    return {"rps": len(latencies) / elapsed, "p50": q[49], "p95": q[94], "p99": q[98],
            "taken": sum(t for t, _ in got) / len(latencies), "deadlocks": after[0] - before[0],
            "garbage": after[1] - before[1] - rows, "doubles": doubles(conn, table)}


def load(clients, requests, repeats):
    with connect() as conn:
        t = time.perf_counter()
        for _ in range(200):
            conn.execute("SELECT 1")
        print(f"клиентов: {clients}, запросов на клиента: {requests}, повторов: {repeats} (в таблице — прогон "
              f"с медианным числом запросов/с), сеть до БД: {(time.perf_counter() - t) * 5:.2f} мс на запрос")
        for profile, (rooms, days) in PROFILES.items():
            print(f"\n{profile}")
            print(f"  {'подход':<23}{'запросов/с':>11}{'p50, мс':>9}{'p95, мс':>9}{'p99, мс':>9}"
                  f"{'отказов':>9}{'deadlock':>10}{'мёртвых строк':>15}{'двойных':>9}")
            for name in STRATEGIES:
                runs = sorted((measure(conn, name, rooms, days, clients, requests) for _ in range(repeats)),
                              key=lambda r: r["rps"])
                r = runs[len(runs) // 2]
                print(f"  {name:<23}{r['rps']:>11.0f}{r['p50']:>9.1f}{r['p95']:>9.1f}{r['p99']:>9.1f}"
                      f"{r['taken']:>9.1%}{r['deadlocks']:>10}{r['garbage']:>15}{r['doubles']:>9}")
        reset(conn)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=("race", "load"))
    ap.add_argument("--clients", type=int, help="по умолчанию 20 для race и 16 для load")
    ap.add_argument("--rounds", type=int, default=10, help="раундов гонки в race")
    ap.add_argument("--requests", type=int, default=2000, help="запросов на клиента в load")
    ap.add_argument("--repeats", type=int, default=3)
    a = ap.parse_args()
    if a.mode == "race":
        race(a.clients or 20, a.rounds)
    else:
        load(a.clients or 16, a.requests, a.repeats)
