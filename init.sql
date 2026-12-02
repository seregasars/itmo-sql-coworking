-- init.sql — точка входа для docker-entrypoint-initdb.d.
-- Выполняется автоматически один раз, при первом старте контейнера с пустым томом pgdata.
--
-- Практика 1: здесь был каркас из трёх таблиц (app_user, room, booking) — см. ветку lab-1.
-- Практика 2: полная схема с ограничениями переехала в schema.sql;
--             docker-compose монтирует её в контейнер как /sql/schema.sql, здесь мы её подключаем.

\set ON_ERROR_STOP on
\i /sql/schema.sql
