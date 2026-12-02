#!/usr/bin/env bash
# scripts/check_env.sh — проверка окружения PostgreSQL (практика 4).
#
# Проверяет критерии приёмки:
#   1) docker compose up -d поднимает БД без ошибок и контейнер становится healthy;
#   2) init.sql применился автоматически (схема на месте);
#   3) подключение работает: psql внутри контейнера и HTTP-ответ Adminer.
#
# Запуск из корня репозитория:  ./scripts/check_env.sh
# Чистая переинициализация БД (удалит данные!):  ./scripts/check_env.sh --fresh

set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] || { echo '.env не найден — копирую из .env.example'; cp .env.example .env; }
set -a; . ./.env; set +a

psql_c() { docker compose exec -T db psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"; }

if [ "${1:-}" = "--fresh" ]; then
    echo '$ docker compose down -v'
    docker compose down -v
fi

echo '$ docker compose up -d --wait'
docker compose up -d --wait

echo
echo '$ docker compose ps'
docker compose ps

echo
echo '# 1. Подключение через psql и версия сервера'
psql_c -c 'SELECT version();'

echo '# 2. init.sql применился: таблицы схемы'
psql_c -c '\dt'

echo '# 3. Расширение btree_gist (нужно для exclusion constraint) и число ограничений по типам'
psql_c -c "SELECT extname, extversion FROM pg_extension WHERE extname = 'btree_gist';"
psql_c -c "SELECT CASE contype WHEN 'p' THEN 'PRIMARY KEY' WHEN 'f' THEN 'FOREIGN KEY'
                               WHEN 'u' THEN 'UNIQUE'      WHEN 'c' THEN 'CHECK'
                               WHEN 'x' THEN 'EXCLUDE'     ELSE contype::text END AS constraint_type,
                  count(*)
           FROM pg_constraint
           WHERE connamespace = 'public'::regnamespace
           GROUP BY 1 ORDER BY 1;"

echo '# 4. Adminer отвечает'
code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080)
echo "Adminer http://localhost:8080 -> HTTP $code"
[ "$code" = "200" ] || { echo 'FAIL: Adminer не отвечает'; exit 1; }

echo
echo "OK: окружение готово (БД ${POSTGRES_DB} на порту ${POSTGRES_PORT}, Adminer на 8080)"
