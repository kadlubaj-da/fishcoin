SET search_path TO mydb;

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
CREATE OR REPLACE PROCEDURE buy_ticket(p_user_id INT, p_display_id INT, p_place_id INT) 
AS $$
DECLARE 
		v_final_price NUMERIC(8,2);
		v_qr_code VARCHAR(45);
BEGIN 
	v_final_price := calculate_ticket_price(p_display_id, p_place_id);
	v_qr_code := MD5(p_display_id::TEXT || p_place_id::TEXT || p_user_id::TEXT || NOW()::TEXT);
	
	INSERT INTO tickets(price, qr, buy_time, fk_display_ticket, fk_place_ticket, fk_user_ticket)
	VALUES (v_final_price, v_qr_code, CURRENT_TIMESTAMP, p_display_id, p_place_id, p_user_id);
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
------- 5. Удаление билета ---------
------------------------------------
CREATE OR REPLACE PROCEDURE cancel_ticket(p_ticket_id INT) AS $$
BEGIN
	DELETE FROM tickets
    WHERE ticket_id = p_ticket_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ticket ID % not found', p_ticket_id;
    END IF;
	RAISE NOTICE 'Ticket ID % delete', p_ticket_id;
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
        RAISE EXCEPTION 'FILM ID % NOT FOUND', p_film_id; -- Убрали p.
    END IF;

    v_display_time := COALESCE(p_duration, v_film_duration);

    IF EXISTS ( 
        SELECT 1 FROM displays 
        WHERE fk_hall_display = p_hall_id -- Было p_hall_display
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
------ 7. Удалить старые билеты --------
----------------------------------------
CREATE OR REPLACE PROCEDURE clean_old_tickets(p_months_old INT DEFAULT 6) AS $$
DECLARE
    v_deleted_count INT;
BEGIN
    DELETE FROM tickets
    WHERE fk_display_ticket IN (
        SELECT display_id 
        FROM displays 
        WHERE start_time < CURRENT_TIMESTAMP - (p_months_old * INTERVAL '1 month')
    );
    
    GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
    RAISE NOTICE 'Очистка завершена. Удалено билетов: %', v_deleted_count;
END;
$$ LANGUAGE plpgsql;


--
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
CREATE OR REPLACE PROCEDURE update_user_info(
    p_user_id INT,
    p_new_last_name VARCHAR,
    p_new_first_name VARCHAR
) AS $$
BEGIN
    UPDATE users 
    SET last_name_user = p_new_last_name, first_name_user = p_new_first_name
    WHERE user_id = p_user_id;
END;
$$ LANGUAGE plpgsql;

----------------------------------------
------ 10. Удаление пользователя --------
----------------------------------------
CREATE OR REPLACE PROCEDURE delete_user_account(p_user_id INT) AS $$
BEGIN
    DELETE FROM tickets WHERE fk_user_ticket = p_user_id;
    DELETE FROM users WHERE user_id = p_user_id;
END;
$$ LANGUAGE plpgsql;
