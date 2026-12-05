SET search_path = malyshev_food, exts, pg_catalog;

CREATE SEQUENCE test_data_number;

CREATE FUNCTION delivery_coefficient(p_deliveries bigint) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog AS $$
    SELECT CASE WHEN p_deliveries <= 150 THEN 0.1
                WHEN p_deliveries <= 250 THEN 0.2
                WHEN p_deliveries <= 500 THEN 0.3
                ELSE 0.5 END
$$;

CREATE PROCEDURE insert_test_data(value int)
LANGUAGE plpgsql SET search_path = malyshev_food, exts, pg_catalog AS $$
DECLARE
    cohort_couriers uuid[] := ARRAY[]::uuid[];
    client_key uuid;
    courier_key uuid;
    restaurant_key uuid;
    category_key uuid;
    location_key uuid;
    client_locations uuid[];
    product_key uuid;
    order_key uuid;
    test_no bigint;
    product_price numeric(12,2);
    item_quantity numeric(12,3);
    total numeric(14,2);
    order_time timestamp;
    delivery_time timestamp;
    invoice_status order_status;
    worker_status courier_status;
    review_kind review_entity_type;
    review_target uuid;
    month_start date := date_trunc('month', CURRENT_DATE)::date;
    earliest timestamp := greatest(month_start - interval '5 months', LOCALTIMESTAMP - interval '180 days');
    latest timestamp := LOCALTIMESTAMP;
    order_states order_status[] := enum_range(NULL::order_status);
    courier_states courier_status[] := enum_range(NULL::courier_status);
    product_states product_status[] := enum_range(NULL::product_status);
    restaurant_states restaurant_status[] := enum_range(NULL::restaurant_status);
    payment_states payment_status[] := enum_range(NULL::payment_status);
    payment_types payment_type[] := enum_range(NULL::payment_type);
    review_types review_entity_type[] := enum_range(NULL::review_entity_type);
BEGIN
    IF value IS NULL OR value < 1 THEN
        RAISE EXCEPTION 'Количество value должно быть положительным целым числом'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    FOR i IN 1..value LOOP
        test_no := nextval('test_data_number');
        client_locations := ARRAY[]::uuid[];

        INSERT INTO client (login, password, phone_number)
        VALUES ('client_' || test_no, md5(random()::text), '+700' || lpad(test_no::text, greatest(8, length(test_no::text)), '0'))
        RETURNING client_id INTO client_key;

        worker_status := CASE WHEN i = 1 THEN courier_states[1]
                              WHEN i % 5 = 0 THEN courier_states[4]
                              ELSE courier_states[1 + i % 3] END;
        INSERT INTO courier (fio, phone_number, status, hire_date, dismissal_date)
        VALUES ('Курьер ' || test_no, '+701' || lpad(test_no::text, greatest(8, length(test_no::text)), '0'), worker_status,
                earliest::date, CASE WHEN worker_status = 'уволен' THEN CURRENT_DATE END)
        RETURNING courier_id INTO courier_key;
        cohort_couriers := array_append(cohort_couriers, courier_key);

        INSERT INTO address (street, house_number)
        VALUES ('Ресторанная ' || test_no, '1')
        RETURNING address_id INTO location_key;

        INSERT INTO restaurant (restaurant_name, address_id, description, work_start, work_end, company_details, status)
        VALUES ('Ресторан ' || test_no, location_key, 'Тестовый ресторан', '08:00', '23:00',
                'Тестовые реквизиты ' || test_no, restaurant_states[1 + (i % 7 = 0)::int])
        RETURNING restaurant_id INTO restaurant_key;

        FOR j IN 1..4 LOOP
            INSERT INTO address (street, house_number, apartment_office)
            VALUES ('Клиентская ' || test_no, j::text, CASE WHEN j % 2 = 0 THEN j::text END)
            RETURNING address_id INTO location_key;
            client_locations := array_append(client_locations, location_key);

            INSERT INTO client_address (client_id, address_id) VALUES (client_key, location_key);
        END LOOP;

        INSERT INTO product_category (product_category_name)
        VALUES ('Категория ' || test_no)
        RETURNING product_category_id INTO category_key;

        FOR j IN 1..5 LOOP
            product_price := 1000 + floor(random() * 2001);
            INSERT INTO product (product_name, product_category_id, restaurant_id, price, photo_url, status, description)
            VALUES ('Блюдо ' || test_no || '-' || j, category_key, restaurant_key, product_price,
                    CASE WHEN j % 2 = 0 THEN 'https://example.test/food/' || test_no || '/' || j END,
                    product_states[1 + (j - 1) % 3], 'Тестовое блюдо')
            RETURNING product_id INTO product_key;

            invoice_status := order_states[1 + (i + j - 2) % cardinality(order_states)];
            order_time := CASE WHEN invoice_status = 'доставлен' AND i = 1 THEN latest
                               ELSE earliest + (latest - earliest) *
                                   ((i - 1 + (j - 1) * value + 0.5) / (5.0 * value))::double precision END;
            delivery_time := CASE WHEN invoice_status = 'доставлен' THEN
                least(order_time + interval '30 minutes', latest)
                END;
            item_quantity := CASE WHEN j % 2 = 0 THEN 1.5 ELSE 1 END;

            INSERT INTO "order" (courier_id, client_id, address_id, restaurant_id, order_timestamp,
                                 delivery_timestamp, order_amount, status, description)
            VALUES (courier_key, client_key, client_locations[1 + (j - 1) % 4], restaurant_key,
                    order_time, delivery_time, round(product_price * item_quantity, 2),
                    invoice_status, 'Тестовый заказ')
            RETURNING order_id, total_amount INTO order_key, total;

            INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
            VALUES (order_key, product_key, item_quantity, product_price);

            INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
            VALUES (order_key, payment_types[1 + (j - 1) % cardinality(payment_types)], total,
                    'test-' || order_key, order_time, payment_states[1]);

            review_kind := review_types[1 + (i + j - 2) % cardinality(review_types)];
            review_target := CASE review_kind WHEN 'блюдо' THEN product_key
                                 WHEN 'ресторан' THEN restaurant_key ELSE order_key END;
            INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, rating)
            VALUES (coalesce(delivery_time, order_time), review_target, review_kind, order_key,
                    'Тестовый отзыв', 1 + floor(random() * 5));
        END LOOP;
    END LOOP;

    -- Каждая партия имеет своих курьеров. Предыдущие выплаты остаются действительными.
    WITH monthly AS (
        SELECT c.courier_id, m.month_date,
               count(o.order_id) AS deliveries, coalesce(sum(o.commission), 0) AS commission
        FROM unnest(cohort_couriers) AS c(courier_id)
        CROSS JOIN generate_series(month_start - interval '5 months', month_start, interval '1 month') AS m(month_date)
        LEFT JOIN "order" o ON o.courier_id = c.courier_id AND o.status = 'доставлен'
            AND o.delivery_timestamp >= m.month_date AND o.delivery_timestamp < m.month_date + interval '1 month'
        GROUP BY c.courier_id, m.month_date
    ), rates AS (
        SELECT *, lag(delivery_coefficient(deliveries), 1, 0.1::numeric)
                      OVER (PARTITION BY courier_id ORDER BY month_date) AS rate
        FROM monthly
    )
    INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
    SELECT extract(year FROM month_date)::int, extract(month FROM month_date)::int,
           courier_id, round(commission * rate, 2), rate
    FROM rates;

    WITH deliveries AS (
        SELECT c.courier_id, count(o.order_id) AS total
        FROM unnest(cohort_couriers) AS c(courier_id)
        LEFT JOIN "order" o ON o.courier_id = c.courier_id AND o.status = 'доставлен'
            AND o.delivery_timestamp >= month_start AND o.delivery_timestamp < month_start + interval '1 month'
        GROUP BY c.courier_id
    )
    UPDATE courier c
    SET coefficient = delivery_coefficient(d.total)
    FROM deliveries d
    WHERE c.courier_id = d.courier_id AND c.status <> 'уволен';
END;
$$;

CREATE PROCEDURE erase_test_data()
LANGUAGE sql SET search_path = malyshev_food, pg_catalog AS $$
    DELETE FROM "order";
    DELETE FROM product;
    DELETE FROM product_category;
    DELETE FROM courier_pay;
    DELETE FROM courier;
    DELETE FROM restaurant;
    DELETE FROM client;
    DELETE FROM address;
$$;

CREATE PROCEDURE add_product(
    p_restaurant_id uuid,
    p_product_category_id uuid,
    p_name varchar,
    p_price numeric,
    p_rating numeric,
    p_status product_status,
    p_description text,
    p_photo_url text DEFAULT NULL
)
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
BEGIN
    PERFORM 1 FROM restaurant WHERE restaurant_id = p_restaurant_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ресторан % не найден', p_restaurant_id USING ERRCODE = 'foreign_key_violation';
    END IF;
    PERFORM 1 FROM product_category WHERE product_category_id = p_product_category_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Категория % не найдена', p_product_category_id USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF p_price < 0 THEN
        RAISE EXCEPTION 'Цена блюда должна быть неотрицательной' USING ERRCODE = 'check_violation';
    END IF;

    IF p_rating NOT BETWEEN 0 AND 5 THEN
        RAISE EXCEPTION 'Рейтинг блюда должен быть от 0 до 5' USING ERRCODE = 'check_violation';
    END IF;

    -- p_rating остаётся в контракте вызова. Рейтинг появляется с первым отзывом.
    INSERT INTO product (restaurant_id, product_category_id, product_name, price, status, description, photo_url)
    VALUES (p_restaurant_id, p_product_category_id, p_name, p_price, p_status, p_description, p_photo_url);
END;
$$;

CREATE PROCEDURE courier_salary()
LANGUAGE sql SET search_path = malyshev_food, pg_catalog AS $$
    WITH period AS (
        SELECT date_trunc('month', CURRENT_DATE)::date AS month_start,
               extract(year FROM CURRENT_DATE)::int AS year,
               extract(month FROM CURRENT_DATE)::int AS month
    ), deliveries AS (
        SELECT o.courier_id, count(*) AS delivery_count, sum(o.commission) AS commission
        FROM "order" o CROSS JOIN period p
        WHERE o.status = 'доставлен'
          AND o.delivery_timestamp >= p.month_start
          AND o.delivery_timestamp < p.month_start + interval '1 month'
        GROUP BY o.courier_id
    ), paid AS (
        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        SELECT p.year, p.month, c.courier_id, round(coalesce(d.commission, 0) * c.coefficient, 2), c.coefficient
        FROM courier c CROSS JOIN period p
        LEFT JOIN deliveries d ON d.courier_id = c.courier_id
        WHERE c.hire_date < p.month_start + interval '1 month'
          AND (c.dismissal_date IS NULL OR c.dismissal_date >= p.month_start)
        ON CONFLICT (year, month, courier_id) DO UPDATE
        SET amount = round(
            coalesce((SELECT d.commission FROM deliveries d WHERE d.courier_id = excluded.courier_id), 0)
            * courier_pay.coefficient_used, 2
        )
        RETURNING courier_id
    )
    UPDATE courier c
    SET coefficient = delivery_coefficient(coalesce(d.delivery_count, 0))
    FROM paid p LEFT JOIN deliveries d ON d.courier_id = p.courier_id
    WHERE c.courier_id = p.courier_id AND c.status <> 'уволен'
$$;
