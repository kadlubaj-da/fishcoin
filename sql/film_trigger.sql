SET search_path TO mydb;

-------------------------------------------
----- 1. Декремент проданных билетов ------
-------------------------------------------

CREATE OR REPLACE FUNCTION decrement_sold_tickets() RETURNS TRIGGER AS $$
BEGIN
	UPDATE displays
	SET sold_tickets_count = sold_tickets_count - 1
	WHERE display_id = OLD.fk_display_ticket;
	RETURN NULL;
END;
$$ LANGUAGE plpgsql;


CREATE TRIGGER tickets_sold_decrement_stats
AFTER DELETE ON tickets 
FOR EACH ROW EXECUTE FUNCTION decrement_sold_tickets();



-------------------------------------------
----- 2. Инкремент проданного билета ------
-------------------------------------------
CREATE OR REPLACE FUNCTION increment_sold_tickets()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE displays
    SET sold_tickets_count = sold_tickets_count + 1
    WHERE display_id = NEW.fk_display_ticket;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_increment_tickets ON tickets;

CREATE TRIGGER trg_increment_tickets
AFTER INSERT ON tickets
FOR EACH ROW
EXECUTE FUNCTION increment_sold_tickets();


-------------------------------------------
----- 3. Переполнение билетов в зале ------
-------------------------------------------
CREATE OR REPLACE FUNCTION check_hall_capacity()
RETURNS TRIGGER AS $$
DECLARE 
		v_capacity INT;
		v_current_sold INT;
BEGIN
	SELECT h.capacity INTO v_capacity FROM displays d JOIN halls h ON d.fk_hall_display = h.hall_id
	WHERE d.display_id = NEW.fk_display_ticket;

	SELECT sold_tickets_count INTO v_current_sold FROM displays
    WHERE display_id = NEW.fk_display_ticket;

	IF v_current_sold >= v_capacity THEN
        RAISE EXCEPTION 'out of hall';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_check_hall_capacity
BEFORE INSERT ON tickets
FOR EACH ROW
EXECUTE FUNCTION check_hall_capacity();