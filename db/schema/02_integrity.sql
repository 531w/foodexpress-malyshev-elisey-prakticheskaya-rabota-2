SET search_path = malyshev_food, exts, pg_catalog;

CREATE FUNCTION validate_order(p_order_id uuid) RETURNS void
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
DECLARE
    order_row "order"%ROWTYPE;
    item_total numeric;
BEGIN
    SELECT * INTO order_row FROM "order" WHERE order_id = p_order_id FOR NO KEY UPDATE;
    IF NOT FOUND THEN
        RETURN;
    END IF;

    SELECT round(sum(quantity * unit_price), 2) INTO item_total
    FROM order_structure WHERE order_id = p_order_id;
    IF item_total IS DISTINCT FROM order_row.order_amount THEN
        RAISE EXCEPTION 'Заказ % должен содержать позиции на сумму %', p_order_id, order_row.order_amount
            USING ERRCODE = 'check_violation';
    END IF;

    IF EXISTS (
        SELECT 1 FROM order_structure os
        JOIN product p USING (product_id)
        WHERE os.order_id = p_order_id AND p.restaurant_id <> order_row.restaurant_id
    ) THEN
        RAISE EXCEPTION 'Все блюда должны быть из ресторана заказа %', p_order_id
            USING ERRCODE = 'check_violation';
    END IF;

    IF EXISTS (SELECT 1 FROM payment WHERE order_id = p_order_id AND amount <> order_row.total_amount) THEN
        RAISE EXCEPTION 'Сумма платежа должна совпадать с общей суммой заказа %', p_order_id
            USING ERRCODE = 'check_violation';
    END IF;

    IF order_row.pay_status <> (
        SELECT CASE WHEN bool_or(status = 'успех') THEN 'оплачен'
                    WHEN bool_and(status = 'ошибка') THEN 'ошибка'
                    ELSE 'ожидает' END::order_pay_status
        FROM payment WHERE order_id = p_order_id
    ) THEN
        RAISE EXCEPTION 'Статус оплаты заказа % не соответствует платежам', p_order_id
            USING ERRCODE = 'check_violation';
    END IF;

    IF order_row.status = 'доставлен' AND order_row.pay_status <> 'оплачен' THEN
        RAISE EXCEPTION 'Доставленный заказ % должен иметь успешный платёж', p_order_id
            USING ERRCODE = 'check_violation';
    END IF;

    IF EXISTS (
        SELECT 1 FROM review r
        WHERE r.order_id = p_order_id AND (
            (r.entity_type = 'ресторан' AND r.entity_id <> order_row.restaurant_id)
            OR (r.entity_type = 'заказ' AND r.entity_id <> p_order_id)
            OR (r.entity_type = 'блюдо' AND NOT EXISTS (
                SELECT 1 FROM order_structure os
                WHERE os.order_id = r.order_id AND os.product_id = r.entity_id
            ))
        )
    ) THEN
        RAISE EXCEPTION 'Отзыв должен относиться к заказу клиента или его содержимому: %', p_order_id
            USING ERRCODE = 'check_violation';
    END IF;
END;
$$;

CREATE FUNCTION check_order_integrity() RETURNS trigger
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    IF TG_OP <> 'DELETE' THEN
        PERFORM validate_order(NEW.order_id);
    END IF;
    IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND OLD.order_id <> NEW.order_id) THEN
        PERFORM validate_order(OLD.order_id);
    END IF;
    RETURN NULL;
END;
$$;

-- Позиции, отзывы и оплаты добавляются отдельными командами в одной транзакции.
CREATE CONSTRAINT TRIGGER order_integrity
AFTER INSERT OR UPDATE ON "order" DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER order_items_integrity
AFTER INSERT OR UPDATE OR DELETE ON order_structure DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER order_review_integrity
AFTER INSERT OR UPDATE ON review DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE FUNCTION prevent_sold_product_transfer() RETURNS trigger
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM order_structure WHERE product_id = OLD.product_id) THEN
        RAISE EXCEPTION 'Нельзя менять ресторан у блюда, которое уже заказано'
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER sold_product_restaurant
BEFORE UPDATE OF restaurant_id ON product
FOR EACH ROW WHEN (OLD.restaurant_id IS DISTINCT FROM NEW.restaurant_id)
EXECUTE FUNCTION prevent_sold_product_transfer();

CREATE FUNCTION refresh_order_pay_status(p_order_id uuid) RETURNS void
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    PERFORM 1 FROM "order" WHERE order_id = p_order_id FOR NO KEY UPDATE;
    IF NOT FOUND THEN
        RETURN;
    END IF;

    UPDATE "order" o
    SET pay_status = (
        SELECT CASE WHEN bool_or(p.status = 'успех') THEN 'оплачен'
                    WHEN bool_and(p.status = 'ошибка') THEN 'ошибка'
                    ELSE 'ожидает' END::order_pay_status
        FROM payment p WHERE p.order_id = p_order_id
    )
    WHERE o.order_id = p_order_id;
END;
$$;

CREATE FUNCTION payment_status_change() RETURNS trigger
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    IF TG_OP <> 'DELETE' THEN
        PERFORM refresh_order_pay_status(NEW.order_id);
    END IF;
    IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND OLD.order_id <> NEW.order_id) THEN
        PERFORM refresh_order_pay_status(OLD.order_id);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER sync_payment_status
AFTER INSERT OR UPDATE OR DELETE ON payment
FOR EACH ROW EXECUTE FUNCTION payment_status_change();

CREATE FUNCTION derive_entity_rating() RETURNS trigger
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
DECLARE
    target_id uuid;
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.rating := NULL;
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'product' THEN
        target_id := NEW.product_id;
    ELSE
        target_id := NEW.restaurant_id;
    END IF;

    SELECT round(avg(r.rating), 2) INTO NEW.rating
    FROM review r
    WHERE r.entity_type = TG_ARGV[0]::review_entity_type AND r.entity_id = target_id;
    RETURN NEW;
END;
$$;

CREATE TRIGGER product_rating_derived
BEFORE INSERT OR UPDATE OF rating ON product
FOR EACH ROW EXECUTE FUNCTION derive_entity_rating('блюдо');

CREATE TRIGGER restaurant_rating_derived
BEFORE INSERT OR UPDATE OF rating ON restaurant
FOR EACH ROW EXECUTE FUNCTION derive_entity_rating('ресторан');

CREATE FUNCTION refresh_rating(p_type review_entity_type, p_id uuid) RETURNS void
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    -- Lock before recalculating so concurrent reviews see earlier committed changes.
    IF p_type = 'блюдо' THEN
        PERFORM 1 FROM product WHERE product_id = p_id FOR NO KEY UPDATE;
        UPDATE product SET rating = NULL WHERE product_id = p_id;
    ELSIF p_type = 'ресторан' THEN
        PERFORM 1 FROM restaurant WHERE restaurant_id = p_id FOR NO KEY UPDATE;
        UPDATE restaurant SET rating = NULL WHERE restaurant_id = p_id;
    END IF;
END;
$$;

CREATE FUNCTION rating_change() RETURNS trigger
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    IF TG_OP <> 'DELETE' THEN
        PERFORM refresh_rating(NEW.entity_type, NEW.entity_id);
    END IF;
    IF TG_OP = 'DELETE' OR (TG_OP = 'UPDATE' AND
        (OLD.entity_type, OLD.entity_id) IS DISTINCT FROM (NEW.entity_type, NEW.entity_id)) THEN
        PERFORM refresh_rating(OLD.entity_type, OLD.entity_id);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER review_rating_change
AFTER INSERT OR UPDATE OR DELETE ON review
FOR EACH ROW EXECUTE FUNCTION rating_change();
