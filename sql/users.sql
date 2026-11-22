SET search_path TO mydb, public;

----------------------------
-- 1. Представление афиши --
----------------------------
CREATE OR REPLACE VIEW view_public_films AS
SELECT 
    d.display_id, 
    f.film_id,    
    f.title, 
    h.hall_name, 
    d.start_time, 
    d.base_price,
    (h.capacity - d.sold_tickets_count) AS remaining_seats
FROM displays d
JOIN films f ON d.fk_film_display = f.film_id
JOIN halls h ON d.fk_hall_display = h.hall_id
WHERE d.start_time >= CURRENT_TIMESTAMP;


-------------------------------------
-- 2. Представление для расписания --
-------------------------------------
CREATE OR REPLACE VIEW view_upcoming_sessions AS
SELECT 
    d.display_id, 
    f.film_id,    -- БЕЗ ЭТОГО FLASK ПАДАЕТ
    f.title, 
    h.hall_name, 
    d.start_time, 
    d.base_price,
    (h.capacity - d.sold_tickets_count) AS remaining_seats
FROM displays d
JOIN films f ON d.fk_film_display = f.film_id
JOIN halls h ON d.fk_hall_display = h.hall_id
WHERE d.start_time >= CURRENT_TIMESTAMP;


DROP ROLE IF EXISTS guest_role, customer_role, cashier_role, admin_role;
--------------
-- 1. гость --
--------------
CREATE ROLE guest_role;
GRANT USAGE ON SCHEMA mydb TO guest_role;
GRANT SELECT ON view_public_films TO guest_role;
GRANT SELECT ON view_upcoming_sessions TO guest_role;

---------------
-- 2. клиент --
---------------
CREATE ROLE customer_role;
GRANT guest_role TO customer_role; -- Наследует всё от гостя
GRANT INSERT ON mydb.tickets TO customer_role; -- Может покупать
GRANT USAGE, SELECT ON SEQUENCE mydb.tickets_ticket_id_seq TO customer_role; -- Чтобы работал ID билета

---------------
-- 3. кассир --
---------------
CREATE ROLE cashier_role;
GRANT USAGE ON SCHEMA mydb TO cashier_role;
GRANT SELECT ON ALL TABLES IN SCHEMA mydb TO cashier_role; -- Видит всё для отчетов
GRANT INSERT, DELETE ON mydb.tickets TO cashier_role; -- Продает и делает возврат
GRANT SELECT ON mydb.users TO cashier_role; -- Видит клиентов (без права менять пароли)
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA mydb TO cashier_role;

--------------
-- 4. админ --
--------------
CREATE ROLE admin_role WITH SUPERUSER;

-----------
-- фласк --
-----------
DROP USER IF EXISTS cinema_app_admin;
CREATE USER cinema_app_admin WITH PASSWORD 'top_secret_pass';
GRANT admin_role TO cinema_app_admin;

-------------------
-- Отчет кассир --
-------------------
CREATE OR REPLACE VIEW mydb.view_cashier_report AS
SELECT
    f.title,
    d.start_time,
    COALESCE(SUM(t.price), 0.00) AS total_revenue,
    COUNT(t.ticket_id) AS tickets_sold
FROM mydb.tickets t
JOIN mydb.displays d ON t.fk_display_ticket = d.display_id
JOIN mydb.films f ON d.fk_film_display = f.film_id
WHERE t.status = 'paid'
GROUP BY f.title, d.start_time;