#!/usr/bin/env python3
"""Проигрывает сценарии queries/05_concurrency/*.sql в двух настоящих сессиях psql (практика 5).

Сценарий — обычный SQL, разбитый на шаги комментариями:

    -- [setup]          подготовка данных
    -- [A] пояснение    шаг выполняется в первой сессии
    -- [B:имя] ...      шаг во второй сессии, результат запоминается под именем
    -- [check:имя] ...  проверка после завершения обеих транзакций

В заголовке файла:

    -- expect:  УРОВЕНЬ=yes|no|error КОД; ...   на каких уровнях гонять и чего ожидать
    -- anomaly: имя != значение | что это значит    когда считать, что аномалия проявилась
    -- blocked: yes|no                          должна ли одна сессия ждать другую
    -- server-log: yes                          показать, что записал в лог сервер

Шаги идут строго по порядку. Если команда не вернула управление, скрипт третьим подключением
спрашивает pg_blocking_pids(), кто кого держит, и продолжает со следующего шага — ровно так,
как это делал бы человек с двумя окнами psql.

Запуск из корня репозитория:
    python3 scripts/two_sessions.py                                  # все сценарии
    python3 scripts/two_sessions.py queries/05_concurrency/07*.sql   # выбранные
Код возврата 1 — результат хотя бы одного сценария не совпал с ожидаемым.
"""
import glob
import queue
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DB = "coworking_lab5"
DONE = "@@done@@"
BLOCK_AFTER = 0.5   # сек. без ответа, после которых проверяем, не ждёт ли сессия блокировку
TIMEOUT = 20        # сек., после которых считаем, что сценарий завис


class Psql:
    """Одна живая сессия psql внутри контейнера."""

    def __init__(self, name):
        self.name = name
        self.pending = None          # команда, которая ещё не вернула управление
        self.errors = []             # SQLSTATE всех ошибок сессии
        self.lines = queue.Queue()
        self.proc = subprocess.Popen(
            ["docker", "compose", "exec", "-T", "-e", "PGTZ=Europe/Moscow", "db",
             "sh", "-c", f'exec stdbuf -oL psql -X -U "$POSTGRES_USER" -d {DB} 2>&1'],
            cwd=ROOT, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        threading.Thread(target=self._read, daemon=True).start()
        self.pid = int(self.value("SELECT pg_backend_pid();"))

    def _read(self):
        for line in self.proc.stdout:
            self.lines.put(line.rstrip("\n"))
        self.lines.put(None)

    def send(self, sql):
        self.proc.stdin.write(f"{sql}\n\\echo {DONE} :SQLSTATE\n")
        self.proc.stdin.flush()
        self.pending = sql

    def wait(self, timeout):
        """Вывод команды, или None, если она не завершилась за timeout."""
        out, deadline = getattr(self, "_partial", []), time.monotonic() + timeout
        while True:
            try:
                line = self.lines.get(timeout=max(deadline - time.monotonic(), 0.001))
            except queue.Empty:
                self._partial = out
                return None
            if line is None:
                sys.exit(f"сессия {self.name} оборвалась: {' '.join(out)}")
            if line.startswith(DONE):
                code = line.split()[1]
                if code != "00000":
                    self.errors.append(code)
                    out.append(f"(SQLSTATE {code})")
                self.pending, self._partial = None, []
                return [x for x in out if x.strip()]
            out.append(line)

    def run(self, sql):
        self.send(sql)
        out = self.wait(TIMEOUT)
        if out is None:
            sys.exit(f"сессия {self.name} не ответила за {TIMEOUT} с: {sql}")
        return out

    def value(self, sql):
        return rows(self.run(sql))

    def close(self):
        self.proc.stdin.close()
        self.proc.wait()


def rows(out):
    """Данные из таблицы psql одной строкой: ячейки и строки через пробел."""
    if not any(re.fullmatch(r"-[-+]*", x) for x in out):
        return None
    start = max(i for i, x in enumerate(out) if re.fullmatch(r"-[-+]*", x)) + 1
    body = [x for x in out[start:] if not re.match(r"\(\d+ rows?\)|\(SQLSTATE", x)]
    return " ".join(" ".join(c.strip() for c in x.split("|")) for x in body)


def parse(path):
    text = Path(path).read_text(encoding="utf-8")
    head, *chunks = re.split(r"^-- \[", text, flags=re.M)
    meta = dict(re.findall(r"^-- (expect|anomaly|blocked|server-log): *(.+)$", head, flags=re.M))
    title = head.splitlines()[0].lstrip("- ")
    expect = dict(p.strip().split("=", 1) for p in meta["expect"].split(";"))
    steps = []
    for chunk in chunks:
        first, _, body = chunk.partition("\n")
        tag, _, note = first.partition("]")
        who, _, label = tag.partition(":")
        # одна команда = строки до строки, которая заканчивается на «;»
        commands = [c.strip() for c in re.findall(r".+?;[ \t]*(?:\n|$)", body, flags=re.S)]
        steps.append((who, label, note.strip(), commands))
    return title, meta, expect, steps


def show(indent, prompt, sql, out):
    for i, line in enumerate(sql.splitlines()):
        print(f"{indent}{prompt if i == 0 else ' ' * len(prompt)}{line}")
    for line in out or []:
        print(f"{indent}   {line}")


def server_log(since):
    out = subprocess.run(["docker", "compose", "logs", "--no-log-prefix", "--since", since, "db"],
                         cwd=ROOT, capture_output=True, text=True).stdout
    return [x for x in out.splitlines() if "checkpoint" not in x]


def play(path, level):
    title, meta, expect, steps = parse(path)
    print(f"\n{'=' * 100}\n{Path(path).name} — {title}\nУровень изоляции: {level}\n{'=' * 100}")
    ctl, sessions = Psql("контроль"), {"A": Psql("A"), "B": Psql("B")}
    by_pid = {s.pid: s.name for s in sessions.values()}
    since = ctl.value("SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"');")
    saved, blocked = {}, False
    indent = {"A": "", "B": " " * 12, "check": "", "setup": ""}

    def flush(s, timeout):
        """Допечатать результат команды, которая до этого ждала блокировку."""
        if s.pending:
            out = s.wait(timeout)
            if out is not None:
                print(f"{indent[s.name]}{s.name}: ожидание закончилось")
                show(indent[s.name], "", "", out)
                return out
        return None

    for who, label, note, commands in steps:
        if who == "setup":
            for sql in commands:
                out = ctl.run(sql)
                if ctl.errors:
                    sys.exit(f"{path}: ошибка в подготовке данных: {' '.join(out)}")
            continue
        if who == "check":
            for s in sessions.values():
                flush(s, TIMEOUT)
            session = ctl
        else:
            session = sessions[who]
            if session.pending and flush(session, TIMEOUT) is None:
                sys.exit(f"{path}: сессия {who} так и не дождалась блокировки")
        print()
        if note:
            print(f"{indent[who]}[{who}] {note}")
        for n, sql in enumerate(commands):
            sql = sql.replace(":level", level)
            session.send(sql)
            out = session.wait(BLOCK_AFTER)
            show(indent[who], f"{who}> " if who != "check" else "> ", sql, out)
            if out is None:
                row = ctl.value("SELECT coalesce(wait_event_type || '/' || wait_event, '-'), "
                                f"pg_blocking_pids(pid) FROM pg_stat_activity WHERE pid = {session.pid};")
                event, pids = row.split(" ", 1)
                holders = [by_pid.get(int(p), p) for p in re.findall(r"\d+", pids)]
                if holders:
                    blocked = True
                    print(f"{indent[who]}   ... ждёт: {who} (pid {session.pid}) заблокирован сессией "
                          f"{', '.join(holders)}, wait_event = {event}")
                    if n != len(commands) - 1:
                        sys.exit(f"{path}: ждущая команда должна быть последней в шаге")
                else:                                   # просто медленно, а не блокировка
                    out = session.wait(TIMEOUT)
                    show(indent[who], "", "", out)
            if label and out is not None:
                saved[label] = rows(out)
        for s in sessions.values():                     # кого этот шаг разбудил
            if s is not session:
                flush(s, 1.5 if s.pending and session.pending else BLOCK_AFTER)
        if session.pending and any(not s.pending for s in sessions.values() if s is not session):
            flush(session, 0.2)
    for s in sessions.values():
        flush(s, TIMEOUT)

    if meta.get("server-log") == "yes":
        time.sleep(0.5)
        print("\n--- лог сервера (docker compose logs db) ---")
        print("\n".join(server_log(since)))

    errors = [e for s in sessions.values() for e in s.errors if e != "25P02"]
    for s in (*sessions.values(), ctl):
        s.close()

    anomaly, meaning = False, ""
    if "anomaly" in meta:
        cond, _, meaning = (p.strip() for p in meta["anomaly"].partition("|"))
        left, right = (p.strip() for p in cond.split("!="))
        # ошибка сериализации — это не аномалия: изменение отклонено явно, приложение о нём знает
        anomaly = saved.get(left) != saved.get(right, right) and not errors
    if anomaly:
        verdict, got = f"АНОМАЛИЯ: {meaning}", "yes"
    else:
        parts = ["аномалии нет"] if "anomaly" in meta else []
        if errors:
            parts.append(f"СУБД вернула ошибку {', '.join(errors)}")
        verdict = ", ".join(parts) or "обе транзакции прошли"
        got = f"error {errors[0]}" if errors else "no"
    if "blocked" in meta:
        verdict += f"; B {'ждал' if blocked else 'не ждал'} A"

    want = expect[level]
    ok = got == want or (want == "no" and set(errors) == {"40001"})
    ok = ok and ("blocked" not in meta or (meta["blocked"] == "yes") == blocked)
    print(f"\nИтог: {verdict}{'' if ok else f'   <-- ОЖИДАЛОСЬ {want}'}")
    return ok, (Path(path).stem, level, verdict)


def main():
    paths = sys.argv[1:] or sorted(glob.glob(str(ROOT / "queries/05_concurrency/*.sql")))
    paths = [p for p in paths if not Path(p).name.startswith("00_")]
    results = [play(p, level) for p in paths for level in parse(p)[2]]
    print(f"\n{'=' * 100}\nСводка\n{'=' * 100}")
    for ok, (name, level, verdict) in results:
        print(f"{'OK  ' if ok else 'FAIL'} {name:<28} {level:<17} {verdict}")
    bad = sum(not ok for ok, _ in results)
    print(f"\nсценариев: {len(results)}, не совпало с ожиданием: {bad}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
