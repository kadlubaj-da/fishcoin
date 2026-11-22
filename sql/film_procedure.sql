SET search_path TO mydb;

---------------------------------
----- 0. Тикающая чистка ------
---------------------------------
CREATE OR REPLACE PROCEDURE mydb.expire_pending_orders() AS $$
BEGIN
    WITH expired_orders AS (
        UPDATE mydb.orders
        SET status = 'expired'
        WHERE status = 'pending' AND expires_at <= CURRENT_TIMESTAMP
        RETURNING order_id
    )
    UPDATE mydb.tickets
    SET status = 'expired'
    WHERE fk_order_intent IN (SELECT order_id FROM expired_orders)
      AND status = 'held';
END;
$$ LANGUAGE plpgsql;


---------------------------------
----- 1. Добавление фильма ------
---------------------------------

CREATE OR REPLACE PROCEDURE create_new_film(
    p_title VARCHAR,
    p_rating NUMERIC,
    p_duration INT,
    p_description TEXT,
    p_age_limit VARCHAR,
    p_director_first_name VARCHAR,
    p_director_last_name VARCHAR,
    p_director_birthdate DATE,
    p_genres TEXT[], 
    p_actors TEXT[]  
) AS $$
DECLARE 
    v_film_id INT;
    v_director_id INT;
    v_genre_id INT;
    v_genre_name TEXT;
    v_actor_id INT;
    v_name_parts TEXT[];
    v_actor_name TEXT;
BEGIN 
    -- film
    INSERT INTO films(title, rating, duration, description, age_limit) 
    VALUES(p_title, p_rating, p_duration, p_description, p_age_limit)
    RETURNING film_id INTO v_film_id;

    -- director
    SELECT director_id INTO v_director_id FROM directors 
    WHERE first_name_director = p_director_first_name AND last_name_director = p_director_last_name; 
    
    IF v_director_id IS NULL THEN 
        INSERT INTO directors(first_name_director, last_name_director, birthdate_director)
        VALUES (p_director_first_name, p_director_last_name, p_director_birthdate)
        RETURNING director_id INTO v_director_id;
    END IF;

    -- director_has_film
    INSERT INTO directors_has_film (directors_director_id, film_film_id)
    VALUES (v_director_id, v_film_id);

    -- genre
    IF p_genres IS NOT NULL THEN
        FOREACH v_genre_name IN ARRAY p_genres
        LOOP
            SELECT genre_id INTO v_genre_id FROM genres WHERE genre_name = v_genre_name;

            IF v_genre_id IS NULL THEN
                INSERT INTO genres (genre_name) VALUES (v_genre_name)
                RETURNING genre_id INTO v_genre_id;
            END IF;

            INSERT INTO genre_has_film (genre_genre_id, film_film_id)
            VALUES (v_genre_id, v_film_id);
        END LOOP;
    END IF;

    -- actors
    IF p_actors IS NOT NULL THEN
        FOREACH v_actor_name IN ARRAY p_actors
        LOOP
            v_name_parts := STRING_TO_ARRAY(v_actor_name, ' '); 
            
            SELECT actor_id INTO v_actor_id
            FROM actors
            WHERE first_name_actor = v_name_parts[1] AND last_name_actor = v_name_parts[2];
            
            IF v_actor_id IS NULL THEN
                INSERT INTO actors (first_name_actor, last_name_actor, birthdate_actor)
                VALUES (v_name_parts[1], v_name_parts[2], v_name_parts[3]::DATE) 
                RETURNING actor_id INTO v_actor_id;
            END IF;
-- film_has_actors
            INSERT INTO film_has_actors (actors_actor_id, film_film_id)
            VALUES (v_actor_id, v_film_id);
        END LOOP;
    END IF;

    RAISE NOTICE 'Фильм "%" успешно добавлен со всеми связями!', p_title;
END;
$$ LANGUAGE plpgsql;


---------------------------------
------- 2. Покупка билета -------
---------------------------------
CREATE OR REPLACE PROCEDURE mydb.create_booking_order(
    p_user_id INT,
    p_display_id INT,
    p_place_ids INT[],
    p_ttl_minutes INT DEFAULT 15,
    INOUT p_order_id INT DEFAULT NULL,
    INOUT p_total_amount NUMERIC DEFAULT 0
) AS $$
DECLARE
    v_place_ids INT[];
    v_place_id INT;
    v_price NUMERIC(8,2);
    v_expires_at TIMESTAMP WITHOUT TIME ZONE;
    v_hall_id INT;
    v_start_time TIMESTAMP WITHOUT TIME ZONE;
    v_seat_type VARCHAR(10);
    v_user_status VARCHAR(20);
BEGIN
    IF p_ttl_minutes IS NULL OR p_ttl_minutes <= 0 THEN
        RAISE EXCEPTION 'TTL minutes must be positive';
    END IF;

    -- Убираем дубликаты и сортируем ID мест для предотвращения deadlock
    SELECT ARRAY(
        SELECT DISTINCT x
        FROM unnest(p_place_ids) AS x
        WHERE x IS NOT NULL
        ORDER BY x
    ) INTO v_place_ids;

    IF v_place_ids IS NULL OR cardinality(v_place_ids) = 0 THEN
        RAISE EXCEPTION 'Place list cannot be empty';
    END IF;

    -- Проверяем активность пользователя
    SELECT status INTO v_user_status
    FROM mydb.users
    WHERE user_id = p_user_id;

    IF v_user_status IS NULL THEN
        RAISE EXCEPTION 'User % not found', p_user_id;
    ELSIF v_user_status <> 'active' THEN
        RAISE EXCEPTION 'User % is not active (status: %)', p_user_id, v_user_status;
    END IF;

    -- Проверяем сеанс
    SELECT fk_hall_display, start_time INTO v_hall_id, v_start_time
    FROM mydb.displays
    WHERE display_id = p_display_id;

    IF v_hall_id IS NULL THEN
        RAISE EXCEPTION 'Display % not found', p_display_id;
    END IF;

    IF v_start_time <= CURRENT_TIMESTAMP THEN
        RAISE EXCEPTION 'Display % has already started', p_display_id;
    END IF;

    -- Ленивая очистка протухших броней, мешающих выбранным местам
    -- Порядок блокировок: orders -> tickets (как в expire_pending_orders)
    WITH target_expired_orders AS (
        SELECT DISTINCT o.order_id
        FROM mydb.tickets t
        JOIN mydb.orders o ON o.order_id = t.fk_order_intent
        WHERE t.fk_display_ticket = p_display_id
          AND t.fk_place_ticket = ANY(v_place_ids)
          AND t.status = 'held'
          AND o.status = 'pending'
          AND o.expires_at <= CURRENT_TIMESTAMP
    ),
    expired_orders AS (
        UPDATE mydb.orders o
        SET status = 'expired'
        FROM target_expired_orders teo
        WHERE o.order_id = teo.order_id
          AND o.status = 'pending'
          AND o.expires_at <= CURRENT_TIMESTAMP
        RETURNING o.order_id
    )
    UPDATE mydb.tickets t
    SET status = 'expired'
    FROM expired_orders eo
    WHERE t.fk_order_intent = eo.order_id
      AND t.status = 'held';

    v_expires_at := CURRENT_TIMESTAMP + (p_ttl_minutes * INTERVAL '1 minute');
    p_total_amount := 0;

    INSERT INTO mydb.orders (fk_user_order, status, total_amount, expires_at)
    VALUES (p_user_id, 'pending', 0, v_expires_at)
    RETURNING order_id INTO p_order_id;

    FOREACH v_place_id IN ARRAY v_place_ids
    LOOP
        SELECT seat_type INTO v_seat_type
        FROM mydb.places
        WHERE place_id = v_place_id AND fk_hall_place = v_hall_id;

        IF v_seat_type IS NULL OR v_seat_type = 'broken' THEN
            RAISE EXCEPTION 'Place % is invalid or broken for display %', v_place_id, p_display_id;
        END IF;

        v_price := mydb.calculate_ticket_price(p_display_id, v_place_id);
        p_total_amount := p_total_amount + v_price;

        INSERT INTO mydb.tickets (
            price, qr, buy_time,
            fk_display_ticket, fk_place_ticket, fk_user_ticket,
            fk_order_intent, status
        )
        VALUES (
            v_price, NULL, NULL,
            p_display_id, v_place_id, p_user_id,
            p_order_id, 'held'
        );
    END LOOP;

    UPDATE mydb.orders
    SET total_amount = p_total_amount
    WHERE order_id = p_order_id;
END;
$$ LANGUAGE plpgsql;

----------------------------------------
------ 3. Настройка мест в зале --------
----------------------------------------

CREATE OR REPLACE PROCEDURE setup_hall_places(
	p_hall_id INT, 
	p_rows_count INT, 
	p_places_in_row INT, 
	p_vip_rows INT[] DEFAULT NULL) 
AS $$
DECLARE 
    v_row_num INT;
    v_place_num INT;
    v_seat_type VARCHAR(10);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM halls WHERE hall_id = p_hall_id) THEN
        RAISE EXCEPTION 'HALL % NOT FOUND', p_hall_id;
    END IF;
    DELETE FROM places WHERE fk_hall_place = p_hall_id;

    FOR v_row_num IN 1..p_rows_count LOOP
        FOR v_place_num IN 1..p_places_in_row LOOP
            v_seat_type := CASE WHEN p_vip_rows IS NOT NULL AND v_row_num = ANY(p_vip_rows) THEN 'vip' ELSE 'standart' END;
            INSERT INTO places (row_num, place_num, seat_type, fk_hall_place)
            VALUES (v_row_num, v_place_num, v_seat_type, p_hall_id);
        END LOOP;
    END LOOP;
    UPDATE halls SET capacity = p_rows_count * p_places_in_row WHERE hall_id = p_hall_id;
END;
$$ LANGUAGE plpgsql;



----------------------------------------
------- 4. Регистрация клиента ---------
----------------------------------------
CREATE OR REPLACE PROCEDURE register_user(	
	p_email VARCHAR,
	p_password_hash VARCHAR,
	p_last_name VARCHAR,
	p_first_name VARCHAR,
	p_user_type VARCHAR DEFAULT 'customer')
	AS $$
BEGIN
	INSERT INTO users (email, password_hash, last_name_user, first_name_user, user_type)
	VALUES (p_email, MD5(p_password_hash), p_last_name, p_first_name, p_user_type);

	RAISE NOTICE 'Пользователь % зарегистрирован', p_email;
END;
$$ LANGUAGE plpgsql;



------------------------------------
------ 6. Добавление показа --------
------------------------------------
CREATE OR REPLACE PROCEDURE create_new_display(
    p_start_time TIMESTAMP WITHOUT TIME ZONE,
    p_duration INT, 
    p_base_price NUMERIC,
    p_film_id INT,
    p_hall_id INT
) AS $$
DECLARE 
    v_film_duration INT;
    v_display_time INT;
BEGIN
    SELECT duration INTO v_film_duration FROM films WHERE film_id = p_film_id;
    
    IF v_film_duration IS NULL THEN 
        RAISE EXCEPTION 'FILM ID % NOT FOUND', p_film_id; 
    END IF;

    v_display_time := COALESCE(p_duration, v_film_duration);

    IF EXISTS ( 
        SELECT 1 FROM displays 
        WHERE fk_hall_display = p_hall_id 
          AND start_time < (p_start_time + (v_display_time * INTERVAL '1 minute'))
          AND (start_time + (display_time * INTERVAL '1 minute')) > p_start_time
    ) THEN
        RAISE EXCEPTION 'Зал ID % на это время уже занят', p_hall_id;
    END IF;

    INSERT INTO displays (start_time, display_time, base_price, fk_film_display, fk_hall_display)
    VALUES (p_start_time, v_display_time, p_base_price, p_film_id, p_hall_id);

    RAISE NOTICE 'Сеанс успешно создан. Фильм ID: %, Зал ID: %', p_film_id, p_hall_id;
END;
$$ LANGUAGE plpgsql;




----------------------------------------
-------- 8. Изменения фильма -----------
----------------------------------------
CREATE OR REPLACE PROCEDURE update_film_info(
    p_film_id INT,
    p_new_rating NUMERIC,
    p_new_description TEXT
) AS $$
BEGIN
    UPDATE films 
    SET rating = p_new_rating, description = p_new_description
    WHERE film_id = p_film_id;
END;
$$ LANGUAGE plpgsql;

----------------------------------------
------ 9. Измение пользователя ---------
----------------------------------------
CREATE OR REPLACE PROCEDURE delete_user_account(p_user_id INT) AS $$
BEGIN
    UPDATE mydb.users
    SET status = 'deleted'
    WHERE user_id = p_user_id AND status <> 'deleted';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'User ID % not found or already deleted', p_user_id;
    END IF;
END;
$$ LANGUAGE plpgsql;


-----------------------------------------------
------  10. Отмена/возврат билета и заказа ----
-----------------------------------------------
CREATE OR REPLACE PROCEDURE mydb.cancel_ticket(p_ticket_id INT) AS $$
DECLARE
    v_status VARCHAR(20);
    v_order_id INT;
    v_order_status VARCHAR(20);
    v_active_left INT;
    v_new_total NUMERIC(10, 2);
BEGIN
    SELECT fk_order_intent INTO v_order_id
    FROM mydb.tickets
    WHERE ticket_id = p_ticket_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ticket ID % not found', p_ticket_id;
    END IF;

    -- Порядок блокировок: orders -> tickets (как в create_booking_order)
    IF v_order_id IS NOT NULL THEN
        SELECT status INTO v_order_status
        FROM mydb.orders
        WHERE order_id = v_order_id
        FOR UPDATE;
    END IF;

    SELECT status INTO v_status
    FROM mydb.tickets
    WHERE ticket_id = p_ticket_id
    FOR UPDATE;

    IF v_status = 'held' THEN
        UPDATE mydb.tickets SET status = 'cancelled' WHERE ticket_id = p_ticket_id;
    ELSIF v_status = 'paid' THEN
        UPDATE mydb.tickets SET status = 'refunded' WHERE ticket_id = p_ticket_id;
    ELSE
        RAISE NOTICE 'Ticket ID % already in status %', p_ticket_id, v_status;
        RETURN;
    END IF;

    -- Синхронизируем состояние родительского заказа
    IF v_order_id IS NOT NULL THEN
        SELECT COUNT(*), COALESCE(SUM(price), 0.00)
        INTO v_active_left, v_new_total
        FROM mydb.tickets
        WHERE fk_order_intent = v_order_id
          AND status IN ('held', 'paid');

        IF v_active_left > 0 THEN
            UPDATE mydb.orders
            SET total_amount = v_new_total
            WHERE order_id = v_order_id;
        ELSE
            UPDATE mydb.orders
            SET status = CASE
                WHEN v_order_status = 'paid' OR EXISTS (
                    SELECT 1 FROM mydb.tickets
                    WHERE fk_order_intent = v_order_id AND status = 'refunded'
                ) THEN 'refunded'
                ELSE 'cancelled'
            END
            WHERE order_id = v_order_id;
        END IF;
    END IF;
END;
$$ LANGUAGE plpgsql;

------------------------------------------------
-- 11. Полная отмена/возврат заказа целиком ----
------------------------------------------------

CREATE OR REPLACE PROCEDURE mydb.cancel_order(p_order_id INT) AS $$
DECLARE
    v_order_status VARCHAR(20);
BEGIN
    SELECT status INTO v_order_status
    FROM mydb.orders
    WHERE order_id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order ID % not found', p_order_id;
    END IF;

    IF v_order_status = 'pending' THEN
        UPDATE mydb.orders SET status = 'cancelled' WHERE order_id = p_order_id;
        UPDATE mydb.tickets
        SET status = 'cancelled'
        WHERE fk_order_intent = p_order_id AND status = 'held';

    ELSIF v_order_status = 'paid' THEN
        UPDATE mydb.orders SET status = 'refunded' WHERE order_id = p_order_id;
        UPDATE mydb.tickets
        SET status = 'refunded'
        WHERE fk_order_intent = p_order_id AND status = 'paid';

    ELSE
        RAISE NOTICE 'Order ID % already in terminal status %', p_order_id, v_order_status;
    END IF;
END;
$$ LANGUAGE plpgsql;