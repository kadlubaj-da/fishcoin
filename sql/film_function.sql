SET search_path TO mydb;

---------------------------------
---- 1. Получение расписания ----
---------------------------------
CREATE OR REPLACE FUNCTION get_displays(p_film_id INT)
RETURNS TABLE (
    display_id INT, start_time TIMESTAMP,
    hall_name VARCHAR, base_price NUMERIC,
    remaining_seats INT
) AS $$
BEGIN
    RETURN QUERY
    SELECT 
        d.display_id, d.start_time, 
        h.hall_name, d.base_price,
        (h.capacity - d.sold_tickets_count)::INT 
    FROM displays d
    JOIN halls h ON d.fk_hall_display = h.hall_id
    WHERE d.fk_film_display = p_film_id 
      AND d.start_time >= CURRENT_TIMESTAMP
    ORDER BY d.start_time ASC;
END;
$$ LANGUAGE plpgsql;

---------------------------------
----- 2. Карта мест в зале ------
---------------------------------
CREATE OR REPLACE FUNCTION mydb.get_availabel_places(arg_display_id INT)
RETURNS TABLE (
    place_id INT,
    row_num INT,
    place_num INT,
    seat_type VARCHAR,
    is_available BOOLEAN
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.place_id,
        p.row_num,
        p.place_num,
        p.seat_type,
        (
            p.seat_type <> 'broken'
            AND NOT EXISTS (
                SELECT 1
                FROM mydb.tickets t
                LEFT JOIN mydb.orders o ON t.fk_order_intent = o.order_id
                WHERE t.fk_place_ticket = p.place_id
                  AND t.fk_display_ticket = arg_display_id
                  AND (
                      t.status = 'paid'
                      OR (t.status = 'held' AND (o.expires_at IS NULL OR o.expires_at > CURRENT_TIMESTAMP))
                  )
            )
        )::BOOLEAN
    FROM mydb.places p
    WHERE p.fk_hall_place = (
        SELECT d.fk_hall_display
        FROM mydb.displays d
        WHERE d.display_id = arg_display_id
    )
    ORDER BY p.row_num, p.place_num;
END;
$$ LANGUAGE plpgsql;


---------------------------------
-------- 3. Расчет цены ---------
---------------------------------
CREATE OR REPLACE FUNCTION calculate_ticket_price(p_display_id INT, p_place_id INT) RETURNS NUMERIC(8,2) 
                                 AS $$
DECLARE
    v_price NUMERIC(8,2);
BEGIN
	SELECT CASE 
				WHEN p.seat_type = 'vip' THEN d.base_price * 1.25
				ELSE d.base_price
			END INTO v_price
		FROM displays d
		JOIN places p ON p.fk_hall_place = d.fk_hall_display 
		WHERE d.display_id = p_display_id AND p.place_id = p_place_id;
		RETURN v_price;
END;
$$ LANGUAGE plpgsql;


---------------------------------
------- 4. Отчет продаж ---------
---------------------------------
CREATE OR REPLACE FUNCTION mydb.get_sales_report(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL
) RETURNS TABLE (
    display_id INT,
    film_title VARCHAR,
    hall_name VARCHAR,
    start_time TIMESTAMP WITHOUT TIME ZONE,
    total_tickets_sold BIGINT,
    total_revenue NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        d.display_id,
        f.title AS film_title,
        h.hall_name,
        d.start_time,
        COUNT(t.ticket_id) AS total_tickets_sold,
        COALESCE(SUM(t.price), 0.00) AS total_revenue
    FROM mydb.displays d
    JOIN mydb.films f ON d.fk_film_display = f.film_id
    JOIN mydb.halls h ON d.fk_hall_display = h.hall_id
    LEFT JOIN mydb.tickets t
        ON d.display_id = t.fk_display_ticket
       AND t.status = 'paid'
    WHERE
        (p_start_date IS NULL OR d.start_time::DATE >= p_start_date)
        AND (p_end_date IS NULL OR d.start_time::DATE <= p_end_date)
    GROUP BY d.display_id, f.title, h.hall_name, d.start_time
    ORDER BY d.start_time DESC;
END;
$$ LANGUAGE plpgsql;


---------------------------------
------ 5. Поиск фильмов ---------
---------------------------------
-- 1. Поиск по названию
CREATE OR REPLACE FUNCTION search_by_title(p_query TEXT) 
RETURNS TABLE (display_id INT, film_id INT, start_time TIMESTAMP, film_title VARCHAR, duration INT, hall_name VARCHAR, base_price NUMERIC, available_places INT) AS $$
BEGIN
    RETURN QUERY
    SELECT d.display_id, f.film_id, d.start_time, f.title, d.display_time, h.hall_name, d.base_price, (h.capacity - d.sold_tickets_count)
    FROM films f JOIN displays d ON f.film_id = d.fk_film_display JOIN halls h ON d.fk_hall_display = h.hall_id
    WHERE f.title ILIKE '%' || p_query || '%' AND d.start_time >= CURRENT_TIMESTAMP;
END; $$ LANGUAGE plpgsql;

-- 2. Поиск по описанию
CREATE OR REPLACE FUNCTION search_by_description(p_query TEXT) 
RETURNS TABLE (display_id INT, film_id INT, start_time TIMESTAMP, film_title VARCHAR, duration INT, hall_name VARCHAR, base_price NUMERIC, available_places INT) AS $$
BEGIN
    RETURN QUERY
    SELECT d.display_id, f.film_id, d.start_time, f.title, d.display_time, h.hall_name, d.base_price, (h.capacity - d.sold_tickets_count)
    FROM films f JOIN displays d ON f.film_id = d.fk_film_display JOIN halls h ON d.fk_hall_display = h.hall_id
    WHERE f.description ILIKE '%' || p_query || '%' AND d.start_time >= CURRENT_TIMESTAMP;
END; $$ LANGUAGE plpgsql;

-- 3. Поиск по жанру
CREATE OR REPLACE FUNCTION search_by_genre(p_query TEXT) 
RETURNS TABLE (display_id INT, film_id INT, start_time TIMESTAMP, film_title VARCHAR, duration INT, hall_name VARCHAR, base_price NUMERIC, available_places INT) 
AS $$
BEGIN
    RETURN QUERY
    SELECT DISTINCT
        d.display_id, f.film_id, d.start_time, 
        f.title, d.display_time, h.hall_name, 
        d.base_price, (h.capacity - d.sold_tickets_count)
    FROM films f
    JOIN displays d ON f.film_id = d.fk_film_display
    JOIN halls h ON d.fk_hall_display = h.hall_id
    JOIN genre_has_film gcf ON f.film_id = gcf.film_film_id
    JOIN genres g ON gcf.genre_genre_id = g.genre_id
    WHERE g.genre_name ILIKE '%' || p_query || '%' 
      AND d.start_time >= CURRENT_TIMESTAMP;
END; $$ LANGUAGE plpgsql;


-------------------------------------------
------ 6. Возврат билетов клинета ---------
-------------------------------------------
CREATE OR REPLACE FUNCTION mydb.get_user_tickets(p_user_id INT)
RETURNS TABLE (
    ticket_id INT,
    qr_code VARCHAR,
    buy_time TIMESTAMP WITHOUT TIME ZONE,
    film_title VARCHAR,
    hall_name VARCHAR,
    start_time TIMESTAMP WITHOUT TIME ZONE,
    row_num INT,
    place_num INT,
    seat_type VARCHAR
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        t.ticket_id,
        t.qr,
        t.buy_time,
        f.title AS film_title,
        h.hall_name,
        d.start_time,
        p.row_num,
        p.place_num,
        p.seat_type
    FROM mydb.tickets t
    JOIN mydb.displays d ON t.fk_display_ticket = d.display_id
    JOIN mydb.films f ON d.fk_film_display = f.film_id
    JOIN mydb.places p ON t.fk_place_ticket = p.place_id
    JOIN mydb.halls h ON d.fk_hall_display = h.hall_id
    WHERE t.fk_user_ticket = p_user_id
      AND t.status = 'paid'
    ORDER BY d.start_time DESC, t.buy_time DESC;
END;
$$ LANGUAGE plpgsql;


-------------------------------------------
------- 7. Возврат мест в залах -----------
-------------------------------------------
CREATE OR REPLACE FUNCTION mydb.get_seats_for_display(p_display_id INT)
RETURNS TABLE (
    place_id INT,
    row_num INT,
    place_num INT,
    is_taken BOOLEAN,
    seat_type VARCHAR
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.place_id,
        p.row_num,
        p.place_num,
        EXISTS (
            SELECT 1
            FROM mydb.tickets t
            LEFT JOIN mydb.orders o ON t.fk_order_intent = o.order_id
            WHERE t.fk_display_ticket = p_display_id
              AND t.fk_place_ticket = p.place_id
              AND (
                  t.status = 'paid'
                  OR (t.status = 'held' AND (o.expires_at IS NULL OR o.expires_at > CURRENT_TIMESTAMP))
              )
        ) AS is_taken,
        p.seat_type
    FROM mydb.places p
    JOIN mydb.displays d ON d.fk_hall_display = p.fk_hall_place
    WHERE d.display_id = p_display_id
    ORDER BY p.row_num, p.place_num;
END;
$$ LANGUAGE plpgsql;