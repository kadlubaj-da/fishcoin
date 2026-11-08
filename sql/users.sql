SET search_path TO mydb, public;

----------------------------
-- 1. Представление афиши --
----------------------------
CREATE OR REPLACE VIEW view_public_films AS
SELECT title, rating, age_limit, duration, genre
FROM films
ORDER BY rating DESC;


-------------------------------------
-- 2. Представление для расписания --
-------------------------------------
CREATE OR REPLACE VIEW view_upcoming_sessions AS
SELECT 
    d.display_id, 
    f.title, 
    h.hall_name, 
    d.start_time, 
    d.base_price,
    (h.capacity - d.sold_tickets_count) AS remaining_seats
FROM displays d
JOIN films f ON d.fk_film_display = f.film_id
JOIN halls h ON d.fk_hall_display = h.hall_id
WHERE d.start_time >= CURRENT_TIMESTAMP;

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
CREATE OR REPLACE VIEW view_cashier_report AS
SELECT 
    f.title, 
    d.start_time, 
    SUM(t.price) as total_revenue,
    COUNT(t.ticket_id) as tickets_sold
FROM tickets t
JOIN displays d ON t.fk_display_ticket = d.display_id
JOIN films f ON d.fk_film_display = f.film_id
GROUP BY f.title, d.start_time;

GRANT SELECT ON view_cashier_report TO cashier_role;