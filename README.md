# Cinema Booking & Payment Gateway

Учебный проект системы онлайн-бронирования билетов в кинотеатр с изолированным платёжным шлюзом.

## Архитектура и основные возможности
- **Мерчант (Python / Flask + PostgreSQL + Redis):** каталог фильмов, схема зала с кэшированием в Redis, конкурентное бронирование мест с защитой от race conditions (`Redis SET NX` + частичный уникальный индекс PostgreSQL) и таймер жизни брони (TTL).
- **Платёжный шлюз (C# / .NET 8 + SQLite + Redis):** двухстадийная оплата (`Hold → Capture / Void → Refund`), компенсационная разблокировка средств при истечении брони и двухуровневая идемпотентность (`Idempotency-Key` + SHA-256 хэш запроса).

## Структура проекта
- `PaymentGateway/` — сервис платёжного шлюза на C# (.NET 8 Minimal API)
- `flask/` — веб-приложение кинотеатра на Python (Flask)
- `sql/` — SQL-скрипты БД PostgreSQL (таблицы, функции, процедуры, триггеры, тестовые данные)
- `templates/` — HTML-шаблоны интерфейса
- `static/posters/` — статические файлы и постеры фильмов

## Порядок запуска

### 1. Redis (Docker)
```bash
docker run -d --name fishcoin -p 6379:6379 redis:7-alpine
```

### 2. PostgreSQL
Создать базу данных `film` и выполнить скрипты из папки `sql/` в таком порядке:
1. `film.sql`
2. `film_function.sql`
3. `film_procedure.sql`
4. `film_trigger.sql`
5. `film_data.sql`

### 3. Платёжный шлюз (.NET 8)
```bash
cd PaymentGateway
dotnet run
```

### 4. Сервис кинотеатра (Flask)
```bash
cd flask
pip install flask flask-sqlalchemy flask-admin psycopg2-binary redis requests
python app.py
```
Приложение откроется по адресу `http://localhost:5001`.

## Тестовые карты шлюза
- `card_ok` — баланс `500.00 BYN` (успешная оплата)
- `card_low` — баланс `5.00 BYN` (отказ `402 Insufficient funds`)
- `card_error` — имитация сбоя банка (`503`, разрешён повторный запрос)
