SET search_path TO mydb;

CREATE INDEX IF NOT EXISTS idx_orders_pending_expires
    ON mydb.orders (expires_at)
    WHERE status = 'pending';

-- Запрет двойного бронирования/покупки одного места на один сеанс (при гонке даст ошибку 23505)
DROP INDEX IF EXISTS mydb.idx_unique_active_seat_per_display;
CREATE UNIQUE INDEX idx_unique_active_seat_per_display
    ON mydb.tickets (fk_display_ticket, fk_place_ticket)
    WHERE status IN ('held', 'paid');

-- Запрет создания двух активных платежей для одного и того же заказа
DROP INDEX IF EXISTS mydb.idx_unique_active_payment_per_order;
CREATE UNIQUE INDEX idx_unique_active_payment_per_order
    ON mydb.payments (fk_order_payment)
    WHERE status IN ('pending', 'authorized', 'captured');


DROP TRIGGER IF EXISTS trg_payments_updated_at ON mydb.payments;
CREATE OR REPLACE FUNCTION mydb.set_updated_at() RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at := CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_payments_updated_at
BEFORE UPDATE ON mydb.payments
FOR EACH ROW EXECUTE FUNCTION mydb.set_updated_at();


-------------------------------------------
----- 1. Декремент проданных билетов ------
-------------------------------------------

CREATE OR REPLACE FUNCTION decrement_sold_tickets() RETURNS TRIGGER AS $$
BEGIN
	IF (TG_OP = 'DELETE' AND OLD.status = 'paid') OR
       (TG_OP = 'UPDATE' AND OLD.status = 'paid' AND NEW.status IN ('refunded', 'cancelled', 'expired')) THEN
	UPDATE displays
	SET sold_tickets_count = GREATEST(0, sold_tickets_count - 1)
	WHERE display_id = OLD.fk_display_ticket;
	END IF;
	RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS tickets_sold_decrement_stats ON mydb.tickets;
CREATE TRIGGER tickets_sold_decrement_stats
AFTER DELETE OR UPDATE OF status ON mydb.tickets
FOR EACH ROW
EXECUTE FUNCTION mydb.decrement_sold_tickets();



-------------------------------------------
----- 2. Инкремент проданного билета ------
-------------------------------------------
CREATE OR REPLACE FUNCTION increment_sold_tickets()
RETURNS TRIGGER AS $$
BEGIN
	IF (TG_OP = 'INSERT' AND NEW.status = 'paid') OR
       (TG_OP = 'UPDATE' AND OLD.status <> 'paid' AND NEW.status = 'paid') THEN
    UPDATE displays
    SET sold_tickets_count = sold_tickets_count + 1
    WHERE display_id = NEW.fk_display_ticket;
	END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_increment_tickets ON tickets;

CREATE TRIGGER trg_increment_tickets
AFTER INSERT OR UPDATE OF status ON mydb.tickets
FOR EACH ROW
EXECUTE FUNCTION increment_sold_tickets();


-------------------------------------------
----- 3. Переполнение билетов в зале ------
-------------------------------------------
CREATE OR REPLACE FUNCTION mydb.check_hall_capacity()
RETURNS TRIGGER AS $$
DECLARE
    v_capacity INT;
    v_current_active INT;
BEGIN
    IF (TG_OP = 'INSERT' AND NEW.status IN ('held', 'paid')) OR
       (TG_OP = 'UPDATE' AND NEW.status IN ('held', 'paid') AND OLD.status NOT IN ('held', 'paid')) THEN

        SELECT h.capacity INTO v_capacity
        FROM mydb.displays d
        JOIN mydb.halls h ON d.fk_hall_display = h.hall_id
        WHERE d.display_id = NEW.fk_display_ticket;

        IF v_capacity IS NULL THEN
            RAISE EXCEPTION 'Display % not found', NEW.fk_display_ticket;
        END IF;

        SELECT COUNT(*) INTO v_current_active
        FROM mydb.tickets t
        LEFT JOIN mydb.orders o ON t.fk_order_intent = o.order_id
        WHERE t.fk_display_ticket = NEW.fk_display_ticket
          AND (
              t.status = 'paid'
              OR (t.status = 'held' AND (o.expires_at IS NULL OR o.expires_at > CURRENT_TIMESTAMP))
          );

        IF v_current_active >= v_capacity THEN
            RAISE EXCEPTION 'out of hall';
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_check_hall_capacity ON mydb.tickets;
CREATE TRIGGER trg_check_hall_capacity
BEFORE INSERT OR UPDATE OF status ON mydb.tickets
FOR EACH ROW
EXECUTE FUNCTION mydb.check_hall_capacity();