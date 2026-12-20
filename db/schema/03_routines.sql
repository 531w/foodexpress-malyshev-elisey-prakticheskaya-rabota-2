SET search_path = malyshev_food, exts, pg_catalog;
CREATE SEQUENCE test_data_number;

CREATE PROCEDURE insert_test_data(value int)
LANGUAGE plpgsql SET search_path = malyshev_food, exts, pg_catalog
SET foodexpress.generating_data = 'true' AS $$
DECLARE
    clients uuid[];
    locations uuid[];
    address_pool uuid[];
    categories uuid[];
    restaurants uuid[];
    cohort_couriers uuid[];
    active_couriers uuid[];
    dishes uuid[];
    prices numeric[];
    choices int[];
    k int;
    quantities numeric[];
    test_no bigint;
    key_id uuid;
    worker_status courier_status;
    restaurant_key uuid;
    courier_key uuid;
    order_key uuid;
    buyer int;
    address_index int;
    pending_addresses int[];
    remaining int := 4 * value;
    invoice_status order_status;
    opening time;
    closing time;
    order_day date;
    order_time timestamp;
    delivery_time timestamp;
    subtotal numeric;
    total numeric;
    price_value numeric;
    review_kind review_entity_type;
    review_target uuid;
    month_start date := date_trunc('month', CURRENT_DATE)::date;
    earliest timestamp := greatest(month_start - interval '5 months', LOCALTIMESTAMP - interval '179 days');
    latest timestamp := LOCALTIMESTAMP;
    first_day date := earliest::date + 7;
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
        INSERT INTO client (login, password, phone_number)
        VALUES (left(md5(random()::text), 1 + floor(random()*20)::int) || '.' || test_no || '@example.test',
                md5(random()::text), '+70' || lpad(test_no::text, 9, '0'))
        RETURNING client_id INTO key_id;
        clients[i] := key_id;

        worker_status := courier_states[1 + floor(random() * CASE WHEN i = 1 THEN 3 ELSE 4 END)::int];
        INSERT INTO courier (surname, first_name, patronymic, phone_number, status, hire_date, dismissal_date)
        VALUES ((ARRAY['Морозов','Никитин','Белов','Зайцев'])[1+floor(random()*4)::int],
                (ARRAY['Иван','Семён','Борис','Алексей'])[1+floor(random()*4)::int],
                (ARRAY['Андреевич','Иванович','Сергеевич',NULL])[1+floor(random()*4)::int],
                '+71' || lpad(test_no::text, 9, '0'), worker_status,
                earliest::date + floor(random()*7)::int,
                CASE WHEN worker_status = 'уволен' THEN CURRENT_DATE END)
        RETURNING courier_id INTO key_id;
        cohort_couriers[i] := key_id;
        IF worker_status <> 'уволен' THEN
            active_couriers := array_append(active_couriers, key_id);
        END IF;

        INSERT INTO product_category (product_category_name)
        VALUES ('Категория ' || left(md5(random()::text), 1+floor(random()*15)::int))
        RETURNING product_category_id INTO key_id;
        categories[i] := key_id;

        FOR j IN 0..4 LOOP
            INSERT INTO address (street, house_number, apartment_office)
            VALUES ('Улица ' || test_no || '-' || j, (1+floor(random()*200))::text,
                    CASE WHEN j > 0 AND random() < 0.8 THEN (1+floor(random()*300))::text END)
            RETURNING address_id INTO key_id;
            IF j = 0 THEN
                INSERT INTO restaurant (restaurant_name, address_id, description, work_start, work_end,
                                        inn, ogrn, settlement_account, status)
                VALUES ('Кафе ' || test_no, key_id, md5(random()::text),
                        time '06:00' + random()*interval '4 hours',
                        time '19:00' + random()*interval '4 hours',
                        '7' || lpad(test_no::text,9,'0'), '1027' || lpad(test_no::text,9,'0'),
                        '40702' || lpad(test_no::text,15,'0'),
                        restaurant_states[1+floor(random()*2)::int])
                RETURNING restaurant_id INTO restaurant_key;
                restaurants[i] := restaurant_key;
            ELSE
                address_pool[4*(i-1)+j] := key_id;
            END IF;
        END LOOP;
    END LOOP;

    -- Распределяем все клиентские адреса без повторов внутри партии.
    FOR i IN REVERSE (4*value)..1 LOOP
        k := 1 + floor(random()*i)::int;
        pending_addresses[i] := i;
        locations[i] := address_pool[k];
        address_pool[k] := address_pool[i];
        INSERT INTO client_address VALUES (clients[1+(i-1)/4], locations[i]);
    END LOOP;

    FOR i IN 1..value LOOP
        restaurant_key := restaurants[i];
        SELECT work_start, work_end INTO STRICT opening, closing
        FROM restaurant WHERE restaurant_id = restaurant_key;
        FOR j IN 1..5 LOOP
            price_value := round((250 + random()*1750)::numeric, 2);
            INSERT INTO product (product_name, product_category_id, restaurant_id, price, photo_url, status, description)
            VALUES ((ARRAY['Суп','Салат','Паста','Пицца','Десерт'])[j] || ' ' || i,
                    categories[1+floor(random()*value)::int], restaurant_key, price_value,
                    CASE WHEN random() < 0.5 THEN 'https://example.test/' || md5(random()::text) END,
                    product_states[1+floor(random()*3)::int], md5(random()::text))
            RETURNING product_id INTO key_id;
            dishes[j] := key_id;
            prices[j] := price_value;
        END LOOP;

        -- Две доставки нужны для пяти разных отзывов даже при одном блюде в заказе.
        FOR j IN 1..5 LOOP
            -- Первые четыре заказа каждого ресторана расходуют общий список
            -- адресов без повторов. Для пятого подходит любой адрес партии.
            IF j <= 4 THEN
                k := 1 + floor(random()*remaining)::int;
                address_index := pending_addresses[k];
                pending_addresses[k] := pending_addresses[remaining];
                remaining := remaining - 1;
            ELSE
                address_index := 1 + floor(random()*cardinality(locations))::int;
            END IF;
            buyer := 1 + (address_index-1)/4;
            invoice_status := CASE WHEN j <= 2 THEN order_states[4]
                                   ELSE order_states[1+floor(random()*cardinality(order_states))::int] END;
            -- Берём завершённый день после найма курьеров. Две обязательные
            -- доставки распределяем по разным частям шестимесячного периода.
            order_day := first_day + floor((CURRENT_DATE - first_day) *
                CASE WHEN j = 1 THEN random()*0.4
                     WHEN j = 2 THEN 0.6 + random()*0.4 ELSE random() END)::int;
            -- До закрытия оставляем время на самую длинную доставку.
            order_time := order_day + opening
                          + random() * (closing - opening - interval '80 minutes');
            delivery_time := CASE WHEN invoice_status = 'доставлен' THEN
                order_time + interval '20 minutes' + random()*interval '60 minutes' END;

            -- В этой партии дата увольнения всегда CURRENT_DATE.
            -- Первую доставку закрепляем за действующим курьером.
            IF delivery_time < CURRENT_DATE AND NOT (i = 1 AND j = 1) THEN
                courier_key := cohort_couriers[1 + floor(random()*value)::int];
            ELSE
                courier_key := active_couriers[1 + floor(random()*cardinality(active_couriers))::int];
            END IF;

            -- Выбор без возвращения из пяти позиций меню, без сканирования product.
            SELECT array_agg(n ORDER BY random()) INTO choices FROM generate_series(1,5) n;
            choices := choices[1:1+floor(random()*5)::int];
            subtotal := 0;
            FOREACH k IN ARRAY choices LOOP
                quantities[k] := (1 + floor(random()*4)::int) / 2.0;
                subtotal := subtotal + prices[k]*quantities[k];
            END LOOP;
            IF subtotal < 1000 THEN
                quantities[choices[1]] := quantities[choices[1]] + ceil((1000-subtotal)/prices[choices[1]]);
                SELECT sum(prices[n]*quantities[n]) INTO subtotal FROM unnest(choices) n;
            END IF;

            INSERT INTO "order" (courier_id, client_id, address_id, restaurant_id, order_timestamp,
                                 delivery_timestamp, order_amount, status, description)
            VALUES (courier_key, clients[buyer], locations[address_index],
                    restaurant_key, order_time, delivery_time, subtotal, invoice_status, md5(random()::text))
            RETURNING order_id, total_amount INTO order_key, total;
            INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
            SELECT order_key, dishes[n], quantities[n], prices[n] FROM unnest(choices) n;

            INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
            VALUES (order_key, payment_types[1+floor(random()*cardinality(payment_types))::int], total,
                    'test-' || order_key, order_time, payment_states[1]);

            IF j <= 2 THEN
                FOR review_kind IN SELECT kind FROM unnest(review_types) kind ORDER BY random() LIMIT (4-j)
                LOOP
                    review_target := CASE review_kind WHEN 'блюдо' THEN dishes[choices[1]]
                                     WHEN 'ресторан' THEN restaurant_key ELSE order_key END;
                    INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, photo_url, rating)
                    VALUES (delivery_time + random()*(latest-delivery_time), review_target, review_kind, order_key,
                            md5(random()::text), CASE WHEN random()<0.5 THEN 'https://example.test/' || md5(random()::text) END,
                            1+floor(random()*5));
                END LOOP;
            END IF;
        END LOOP;

        -- Все отзывы этого ресторана уже добавлены. Блюда без отзывов сохраняют NULL.
        UPDATE product p SET rating = scores.mean_rating
        FROM (
            SELECT entity_id, round(avg(rating), 2) AS mean_rating
            FROM review
            WHERE entity_type = 'блюдо' AND entity_id = ANY(dishes)
            GROUP BY entity_id
        ) scores
        WHERE p.product_id = scores.entity_id;

        UPDATE restaurant SET rating = (
            SELECT round(avg(rating), 2) FROM review
            WHERE entity_type = 'ресторан' AND entity_id = restaurant_key
        ) WHERE restaurant_id = restaurant_key;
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
        SELECT *, lag(CASE WHEN deliveries <= 150 THEN 0.1
                           WHEN deliveries <= 250 THEN 0.2
                           WHEN deliveries <= 500 THEN 0.3 ELSE 0.5 END, 1, 0.1::numeric)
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
    SET coefficient = CASE WHEN d.total <= 150 THEN 0.1
                           WHEN d.total <= 250 THEN 0.2
                           WHEN d.total <= 500 THEN 0.3 ELSE 0.5 END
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
LANGUAGE sql SET search_path = malyshev_food, pg_catalog AS $$
    INSERT INTO product (restaurant_id, product_category_id, product_name, price, rating, status, description, photo_url)
    VALUES (p_restaurant_id, p_product_category_id, p_name, p_price, p_rating, p_status, p_description, p_photo_url)
$$;

CREATE PROCEDURE courier_salary()
LANGUAGE plpgsql SET search_path = malyshev_food, pg_catalog AS $$
DECLARE
    month_start date := date_trunc('month', CURRENT_DATE);
    next_month date := month_start + interval '1 month';
    worker record;
    current_rate courier_pay.coefficient_used%TYPE;
    salary_amount courier_pay.amount%TYPE;
    next_rate numeric(2,1);
BEGIN
    FOR worker IN
        SELECT c.courier_id, c.coefficient, c.status, cp.coefficient_used,
               count(o.order_id) AS deliveries,
               coalesce(sum(o.commission),0) AS fees
        FROM courier c
        LEFT JOIN courier_pay cp ON cp.courier_id = c.courier_id
            AND cp.year = extract(year FROM month_start)
            AND cp.month = extract(month FROM month_start)
        LEFT JOIN "order" o ON o.courier_id = c.courier_id AND o.status = 'доставлен'
            AND o.delivery_timestamp >= month_start AND o.delivery_timestamp < next_month
        WHERE c.hire_date < next_month AND (c.dismissal_date IS NULL OR c.dismissal_date >= month_start)
        GROUP BY c.courier_id, cp.coefficient_used
    LOOP
        -- При повторном запуске в courier уже хранится ставка следующего месяца.
        current_rate := coalesce(worker.coefficient_used, worker.coefficient);
        salary_amount := round(worker.fees * current_rate, 2);

        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        VALUES (extract(year FROM month_start), extract(month FROM month_start), worker.courier_id,
                salary_amount, current_rate)
        ON CONFLICT (year, month, courier_id) DO UPDATE
        SET amount = excluded.amount;

        IF worker.status <> 'уволен' THEN
            next_rate := CASE WHEN worker.deliveries <= 150 THEN 0.1
                              WHEN worker.deliveries <= 250 THEN 0.2
                              WHEN worker.deliveries <= 500 THEN 0.3 ELSE 0.5 END;
            UPDATE courier SET coefficient = next_rate WHERE courier_id = worker.courier_id;
        END IF;
    END LOOP;
END;
$$;
