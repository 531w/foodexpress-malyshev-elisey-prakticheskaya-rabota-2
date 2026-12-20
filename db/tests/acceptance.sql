\set ON_ERROR_STOP on
SET plpgsql.check_asserts = on;

DO $$
BEGIN
    ASSERT current_user = 'inspector';
    ASSERT current_schema() = 'malyshev_food';
    ASSERT NOT EXISTS (SELECT FROM "order"), 'Restore the archive into a fresh test database';
    ASSERT NOT has_table_privilege('payment', 'TRUNCATE');
    ASSERT NOT has_table_privilege('order_structure', 'TRUNCATE');
    ASSERT NOT has_table_privilege('review', 'TRUNCATE');
END;
$$;

BEGIN;
SELECT current_user, current_schema(), current_setting('server_version') AS pg_version;
SELECT count(*) AS base_tables FROM information_schema.tables
WHERE table_schema = 'malyshev_food' AND table_type = 'BASE TABLE';
SELECT count(*) AS enums FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE n.nspname = 'malyshev_food' AND t.typtype = 'e';
SELECT count(*) AS validated_fks FROM pg_constraint c
WHERE c.connamespace = 'malyshev_food'::regnamespace AND c.contype = 'f' AND c.convalidated;
SELECT has_schema_privilege('malyshev_food', 'USAGE') AS usage,
       has_schema_privilege('malyshev_food', 'CREATE') AS "create",
       has_schema_privilege('exts', 'USAGE') AS exts,
       has_schema_privilege('pg_catalog', 'USAGE') AS catalog,
       has_schema_privilege('information_schema', 'USAGE') AS info,
       exts.uuid_generate_v4() IS NOT NULL AS uuid_ok;
SELECT count(*) AS allowed_tables FROM pg_tables
WHERE schemaname = 'malyshev_food' AND has_table_privilege(quote_ident(schemaname) || '.' || quote_ident(tablename), 'SELECT')
  AND has_table_privilege(quote_ident(schemaname) || '.' || quote_ident(tablename), 'INSERT')
  AND has_table_privilege(quote_ident(schemaname) || '.' || quote_ident(tablename), 'UPDATE')
  AND has_table_privilege(quote_ident(schemaname) || '.' || quote_ident(tablename), 'DELETE');

SELECT count(*) AS orders_before_generation FROM "order";
SAVEPOINT small_batch;
SET LOCAL foodexpress.generating_data = 'false';
CALL insert_test_data(1);
CALL insert_test_data(1);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    ASSERT current_setting('foodexpress.generating_data') = 'false';
    ASSERT (SELECT count(*) = 2 FROM courier WHERE status <> 'уволен');
    ASSERT (SELECT count(*) = 10 FROM payment);
    ASSERT (SELECT count(*) = 12 FROM courier_pay);
END;
$$;
ROLLBACK TO SAVEPOINT small_batch;
SET LOCAL foodexpress.generating_data = 'false';
RELEASE SAVEPOINT small_batch;
SET LOCAL foodexpress.generating_data = 'false';

CALL insert_test_data(10);

SELECT (SELECT count(*) FROM client) AS clients,
       (SELECT count(*) FROM courier) AS couriers,
       (SELECT count(*) FROM product_category) AS categories,
       (SELECT count(*) FROM restaurant) AS restaurants,
       (SELECT count(*) FROM address) AS addresses,
       (SELECT count(*) FROM product) AS products,
       (SELECT count(*) FROM "order") AS orders,
       (SELECT count(*) FROM review) AS reviews,
       (SELECT count(*) FROM payment) AS payments,
       (SELECT count(*) FROM order_structure) AS items,
       (SELECT count(*) FROM client_address) AS client_addresses,
       (SELECT count(*) FROM courier_pay) AS pay_rows;

DO $$
BEGIN
    ASSERT (SELECT count(*) = 10 AND count(DISTINCT login) = 10 AND count(DISTINCT phone_number) = 10
                   AND bool_and(password ~ '^[0-9a-f]{32}$') FROM client);
    ASSERT (SELECT count(*) = 50 FROM "order");
    ASSERT NOT EXISTS (
        SELECT FROM "order"
        WHERE client_id IS NULL OR restaurant_id IS NULL OR courier_id IS NULL
           OR address_id IS NULL OR total_amount IS NULL
    ), 'C.6: не заполнены поля тестового заказа';
    ASSERT NOT EXISTS (
        SELECT FROM "order" o JOIN courier c USING (courier_id)
        WHERE o.order_timestamp < c.hire_date
           OR (c.status = 'уволен' AND (o.status <> 'доставлен' OR o.delivery_timestamp >= c.dismissal_date))
    ), 'Курьер назначен вне периода работы';

    ASSERT (SELECT count(*) = 40 AND count(DISTINCT address_id) = 40 FROM client_address);
    ASSERT NOT EXISTS (SELECT FROM restaurant JOIN client_address USING (address_id));
    ASSERT NOT EXISTS (
        SELECT client_id, address_id FROM client_address
        EXCEPT SELECT client_id, address_id FROM "order"
    ), 'Не все клиентские адреса использованы в заказах';
    ASSERT NOT EXISTS (
        SELECT FROM client WHERE login !~ '^[^@ ]+@[^@ ]+[.][^@ ]+$'
    );
    ASSERT NOT EXISTS (
        SELECT FROM (SELECT phone_number FROM client UNION ALL SELECT phone_number FROM courier) phones
        WHERE phone_number !~ '^[+]7[0-9]{10}$'
    );
    ASSERT NOT EXISTS (
        SELECT FROM courier c LEFT JOIN "order" o ON o.courier_id = c.courier_id
            AND o.status = 'доставлен'
            AND o.delivery_timestamp >= date_trunc('month', CURRENT_DATE)
        WHERE c.status <> 'уволен'
        GROUP BY c.courier_id
        HAVING c.coefficient <> CASE WHEN count(o.order_id) > 500 THEN 0.5
                                     WHEN count(o.order_id) > 250 THEN 0.3
                                     WHEN count(o.order_id) > 150 THEN 0.2 ELSE 0.1 END
    );
    ASSERT (SELECT count(*) = 50 FROM address);
    ASSERT (SELECT count(*) = 50 FROM review);
    ASSERT (SELECT count(*) = 50 FROM payment);
    ASSERT (SELECT count(*) = 50 FROM product);
    ASSERT (SELECT count(*) = 10 FROM product_category);
    ASSERT (SELECT count(*) = 10 FROM restaurant);
    ASSERT (SELECT count(*) = 10 FROM courier);
    ASSERT NOT EXISTS (SELECT order_id FROM order_structure GROUP BY order_id HAVING count(*) > 5);
    ASSERT NOT EXISTS (SELECT FROM review r JOIN "order" o USING (order_id)
                       WHERE o.status <> 'доставлен' OR r.review_timestamp < o.delivery_timestamp
                          OR r.review_timestamp > LOCALTIMESTAMP);
    ASSERT (SELECT count(*) = 60 FROM courier_pay);
    ASSERT (SELECT count(*) > 0 FROM courier WHERE status <> 'уволен');
    ASSERT NOT EXISTS (
        SELECT 1 FROM "order" o
        LEFT JOIN client_address ca USING (client_id, address_id)
        WHERE o.total_amount < 1000 OR o.commission <> round(o.order_amount * 0.1, 2)
          OR o.total_amount <> o.order_amount + o.commission OR ca.client_id IS NULL
          OR o.delivery_timestamp < o.order_timestamp
          OR o.delivery_timestamp > LOCALTIMESTAMP
          OR date_trunc('month', o.delivery_timestamp) <> date_trunc('month', o.order_timestamp)
          OR o.order_timestamp NOT BETWEEN LOCALTIMESTAMP - interval '180 days' AND LOCALTIMESTAMP
          OR (o.delivery_timestamp IS NULL AND o.status = 'доставлен')
          OR o.pay_status <> 'оплачен'
          OR (SELECT count(*) FROM payment p WHERE p.order_id = o.order_id AND p.status = 'успех') <> 1
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM order_structure os
        JOIN "order" o USING (order_id) JOIN product p USING (product_id)
        WHERE o.restaurant_id <> p.restaurant_id OR os.quantity <= 0
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM payment p JOIN "order" o USING (order_id) WHERE p.amount <> o.total_amount
    );
    ASSERT NOT EXISTS (
        SELECT FROM "order" o JOIN restaurant r USING (restaurant_id)
        WHERE o.order_timestamp::time < r.work_start OR o.order_timestamp::time >= r.work_end
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM restaurant WHERE work_end <= work_start
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM courier WHERE dismissal_date < hire_date OR (status = 'уволен') <> (dismissal_date IS NOT NULL)
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM product p
        WHERE p.rating IS DISTINCT FROM (SELECT round(avg(r.rating), 2) FROM review r
        WHERE r.entity_type = 'блюдо' AND r.entity_id = p.product_id)
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM restaurant p
        WHERE p.rating IS DISTINCT FROM (SELECT round(avg(r.rating), 2) FROM review r
        WHERE r.entity_type = 'ресторан' AND r.entity_id = p.restaurant_id)
    );
    ASSERT NOT EXISTS (
        SELECT 1 FROM courier_pay cp
        WHERE cp.amount <> round(cp.coefficient_used * coalesce((
            SELECT sum(o.commission) FROM "order" o
            WHERE o.courier_id = cp.courier_id AND o.status = 'доставлен'
              AND extract(year FROM o.delivery_timestamp) = cp.year
              AND extract(month FROM o.delivery_timestamp) = cp.month
        ), 0), 2)
    );
    RAISE NOTICE 'C/D: counts, integrity, date range, ratings and six months of pay checked';
END;
$$;

DO $$
DECLARE
    rid uuid;
    cid uuid;
    target record;
    another record;
    old_review uuid;
    failed_check text;
    row_count_before bigint;
BEGIN
    SELECT restaurant_id INTO rid FROM restaurant LIMIT 1;
    SELECT product_category_id INTO cid FROM product_category LIMIT 1;
    SELECT count(*) INTO row_count_before FROM product;
    CALL add_product(rid, cid, 'Тестовое блюдо', 250, 4.5, 'доступно', 'Описание');
    ASSERT (SELECT count(*) = row_count_before + 1 FROM product);
    ASSERT EXISTS (SELECT FROM product WHERE product_name = 'Тестовое блюдо' AND rating IS NULL);
    INSERT INTO product (product_name, product_category_id, restaurant_id, price, rating, status, description)
    VALUES ('Прямая запись рейтинга', cid, rid, 250, 4, 'доступно', 'Проверка');
    ASSERT (SELECT rating IS NULL FROM product WHERE product_name = 'Прямая запись рейтинга');
    UPDATE restaurant SET rating = 0 WHERE restaurant_id = rid;
    ASSERT (SELECT p.rating IS NOT DISTINCT FROM round(avg(r.rating), 2)
            FROM restaurant p LEFT JOIN review r ON r.entity_type = 'ресторан' AND r.entity_id = p.restaurant_id
            WHERE p.restaurant_id = rid GROUP BY p.rating);
    BEGIN
        CALL add_product(rid, cid, 'Ошибка', 250, 6, 'доступно', 'Тест');
        RAISE EXCEPTION 'Invalid rating was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        CALL add_product('00000000-0000-0000-0000-000000000000', cid, 'Ошибка', 250, NULL, 'доступно', 'Тест');
        RAISE EXCEPTION 'Invalid restaurant was accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        CALL add_product(rid, '00000000-0000-0000-0000-000000000000', 'Ошибка', 250, NULL, 'доступно', 'Тест');
        RAISE EXCEPTION 'Invalid category was accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        CALL add_product(rid, cid, 'Ошибка', -1, NULL, 'доступно', 'Тест');
        RAISE EXCEPTION 'Invalid price was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        CALL add_product(rid, cid, 'Цена вне диапазона', 8000000, NULL, 'доступно', 'Тест');
        RAISE EXCEPTION 'Цена принята';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;
    BEGIN
        UPDATE courier_pay SET amount = 1000000;
        RAISE EXCEPTION 'Миллионная выплата принята';
    EXCEPTION WHEN numeric_value_out_of_range THEN NULL;
    END;

    SELECT o.order_id, o.client_id, os.product_id, o.restaurant_id INTO STRICT target
    FROM "order" o JOIN order_structure os USING (order_id)
    WHERE NOT EXISTS (SELECT 1 FROM review r WHERE r.entity_type = 'блюдо' AND r.entity_id = os.product_id)
    LIMIT 1;
    SELECT o.order_id, o.client_id, os.product_id INTO STRICT another
    FROM "order" o JOIN order_structure os USING (order_id)
    WHERE o.restaurant_id <> target.restaurant_id
      AND NOT EXISTS (SELECT 1 FROM review r WHERE r.entity_type = 'блюдо' AND r.entity_id = os.product_id)
    LIMIT 1;
    -- Попытка пропустить обновление рейтинга и сбросить параметр перед проверкой.
    BEGIN
        SET LOCAL foodexpress.generating_data = 'true';
        INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, rating)
        VALUES (LOCALTIMESTAMP, target.product_id, 'блюдо', target.order_id, 'Проверка', 4);
        SET LOCAL foodexpress.generating_data = 'false';
        SET CONSTRAINTS batch_rating_integrity IMMEDIATE;
        RAISE EXCEPTION 'Устаревший рейтинг принят';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS failed_check = CONSTRAINT_NAME;
        ASSERT failed_check = 'batch_rating_integrity';
    END;

    INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, rating)
    VALUES (LOCALTIMESTAMP, target.product_id, 'блюдо', target.order_id, 'Тест', 4)
    RETURNING review_id INTO old_review;
    ASSERT (SELECT rating = 4 FROM product WHERE product_id = target.product_id);
    UPDATE product SET rating = 0 WHERE product_id = target.product_id;
    ASSERT (SELECT rating = 4 FROM product WHERE product_id = target.product_id);
    ASSERT (SELECT client_id = target.client_id FROM review_with_client WHERE review_id = old_review);
    UPDATE review SET rating = 5 WHERE review_id = old_review;
    ASSERT (SELECT rating = 5 FROM product WHERE product_id = target.product_id);
    UPDATE review SET order_id = another.order_id, entity_id = another.product_id
    WHERE review_id = old_review;
    ASSERT (SELECT rating IS NULL FROM product WHERE product_id = target.product_id);
    ASSERT (SELECT rating = 5 FROM product WHERE product_id = another.product_id);
    DELETE FROM review WHERE review_id = old_review;
    ASSERT (SELECT rating IS NULL FROM product WHERE product_id = another.product_id);

    BEGIN
        INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, rating)
        VALUES (LOCALTIMESTAMP, target.product_id, 'блюдо', another.order_id, 'Чужое блюдо', 4);
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Invalid review accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE payment SET amount = amount + 1 WHERE payment_id = (SELECT payment_id FROM payment LIMIT 1);
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Invalid payment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
        SELECT order_id, 'карта', total_amount, 'test-duplicate-success', LOCALTIMESTAMP, 'успех'
        FROM "order" LIMIT 1;
        RAISE EXCEPTION 'Duplicate success accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        DELETE FROM order_structure WHERE order_id = target.order_id;
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Empty order accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT count(*) = 10 AND count(best_user) = 10 AND count(best_product_name) = 10
                   AND bool_and(total_amount >= avg_amount) FROM get_statistic());
    RAISE NOTICE 'E: add_product, rating INSERT/UPDATE/move/DELETE, invalid references, payment and statistics checked';
END;
$$;

CREATE TEMP TABLE saved_salary AS SELECT * FROM courier_pay;
CALL courier_salary();
CALL courier_salary();
DO $$
BEGIN
    ASSERT (SELECT count(*) = 60 FROM courier_pay);
    ASSERT NOT EXISTS (SELECT * FROM courier_pay EXCEPT SELECT * FROM saved_salary);
    ASSERT NOT EXISTS (
        SELECT 1 FROM how_much_money f
        WHERE commission <> sum_with_commission - sum_no_commission
           OR commission_diff IS DISTINCT FROM commission - prev_commission
           OR net_profit <> commission - courier_pay
    );
    ASSERT (SELECT count(*) >= 2 AND count(*) FILTER (WHERE prev_commission IS NULL) = 1 FROM how_much_money);
    RAISE NOTICE 'E/F: repeated payroll and financial formulas checked';
END;
$$;

SAVEPOINT pay_limits;
DO $$
DECLARE
    sample courier_pay%ROWTYPE;
    bad_amount numeric;
BEGIN
    SELECT * INTO STRICT sample FROM courier_pay LIMIT 1;
    UPDATE courier_pay SET amount = 0
    WHERE (year, month, courier_id) = (sample.year, sample.month, sample.courier_id);
    UPDATE courier_pay SET amount = 300000
    WHERE (year, month, courier_id) = (sample.year, sample.month, sample.courier_id);
    FOREACH bad_amount IN ARRAY ARRAY[-0.01, 300000.01] LOOP
        BEGIN
            UPDATE courier_pay SET amount = bad_amount
            WHERE (year, month, courier_id) = (sample.year, sample.month, sample.courier_id);
            RAISE EXCEPTION 'Принята выплата за пределами диапазона %', bad_amount;
        EXCEPTION WHEN check_violation THEN NULL;
        END;
    END LOOP;
END;
$$;
ROLLBACK TO SAVEPOINT pay_limits;
RELEASE SAVEPOINT pay_limits;

SAVEPOINT ratings;
DO $$
DECLARE
    dish uuid;
    shop uuid;
    orders uuid[];
BEGIN
    SELECT product_id, restaurant_id INTO STRICT dish, shop FROM product LIMIT 1;
    SELECT array_agg(order_id) INTO orders FROM "order" WHERE restaurant_id = shop;
    DELETE FROM review WHERE entity_id IN (dish, shop);
    INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    SELECT id, dish, 1, 0 FROM unnest(orders[1:3]) id
    ON CONFLICT DO NOTHING;
    INSERT INTO review (review_timestamp, entity_type, entity_id, order_id, description, rating)
    SELECT LOCALTIMESTAMP, 'блюдо', dish, orders[n], 'Оценка', n+2 FROM generate_series(1,3) n;
    ASSERT (SELECT rating = 4 FROM product WHERE product_id = dish);
    DELETE FROM review WHERE entity_id = dish AND rating = 3;
    ASSERT (SELECT rating = 4.5 FROM product WHERE product_id = dish);
    UPDATE review SET entity_type = 'ресторан', entity_id = shop WHERE entity_id = dish;
    ASSERT (SELECT rating IS NULL FROM product WHERE product_id = dish);
    ASSERT (SELECT rating = 4.5 FROM restaurant WHERE restaurant_id = shop);
    DELETE FROM review WHERE entity_id = shop;
    ASSERT (SELECT rating IS NULL FROM restaurant WHERE restaurant_id = shop);
    SET CONSTRAINTS ALL IMMEDIATE;
END;
$$;
ROLLBACK TO SAVEPOINT ratings;
RELEASE SAVEPOINT ratings;

SAVEPOINT checkout;
DO $$
DECLARE
    source_order "order"%ROWTYPE;
    new_id uuid;
BEGIN
    SELECT * INTO STRICT source_order FROM "order" LIMIT 1;
    INSERT INTO "order" (client_id, address_id, restaurant_id, order_amount)
    VALUES (source_order.client_id, source_order.address_id, source_order.restaurant_id, source_order.order_amount)
    RETURNING order_id INTO new_id;
    INSERT INTO order_structure
    SELECT new_id, product_id, quantity, unit_price FROM order_structure WHERE order_id = source_order.order_id;
    SET CONSTRAINTS ALL IMMEDIATE;
    ASSERT (SELECT courier_id IS NULL AND pay_status = 'ожидает' FROM "order" WHERE order_id = new_id);
    BEGIN
        UPDATE "order" SET status = 'в_доставке' WHERE order_id = new_id;
        RAISE EXCEPTION 'Нет курьера';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
    VALUES (new_id, 'карта', source_order.total_amount, 'first', LOCALTIMESTAMP, 'ошибка');
    ASSERT (SELECT pay_status = 'ошибка' FROM "order" WHERE order_id = new_id);
    INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
    VALUES (new_id, 'карта', source_order.total_amount, 'retry', LOCALTIMESTAMP, 'успех');
    ASSERT (SELECT pay_status = 'оплачен' FROM "order" WHERE order_id = new_id);
END;
$$;
ROLLBACK TO SAVEPOINT checkout;
RELEASE SAVEPOINT checkout;

SAVEPOINT report_gap;
WITH deliveries AS (
    SELECT order_id, row_number() OVER (ORDER BY order_id) AS n
    FROM "order" WHERE status = 'доставлен'
)
UPDATE "order" o
SET order_timestamp = CASE WHEN d.n = 1 THEN timestamp '2000-01-01' ELSE timestamp '2000-03-01' END,
    delivery_timestamp = CASE WHEN d.n = 1 THEN timestamp '2000-01-01' ELSE timestamp '2000-03-01' END
FROM deliveries d WHERE d.order_id = o.order_id;
DO $$
BEGIN
    ASSERT EXISTS (SELECT 1 FROM how_much_money WHERE year_month = '2000-02'
                   AND sum_with_commission = 0 AND net_profit = 0);
END;
$$;
ROLLBACK TO SAVEPOINT report_gap;
RELEASE SAVEPOINT report_gap;

DO $$
DECLARE
    selected_order "order"%ROWTYPE;
    month_start date := date_trunc('month', CURRENT_DATE)::date;
BEGIN
    SELECT o.* INTO STRICT selected_order FROM "order" o
    JOIN courier c USING (courier_id)
    WHERE o.status = 'доставлен' AND c.status <> 'уволен' LIMIT 1;

    BEGIN
        DELETE FROM payment WHERE order_id = selected_order.order_id;
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE EXCEPTION 'Delivered order without a successful payment was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        VALUES (0, 1, selected_order.courier_id, 0, 0.1);
        RAISE EXCEPTION 'Invalid salary year was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        TRUNCATE payment;
        RAISE EXCEPTION 'Direct truncation was allowed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE "order" SET delivery_timestamp = 'infinity' WHERE order_id = selected_order.order_id;
        RAISE EXCEPTION 'Infinite delivery timestamp was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE "order" SET order_timestamp = '-infinity' WHERE order_id = selected_order.order_id;
        RAISE EXCEPTION 'Infinite order timestamp was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- Roll back the cross-month fixture before the repeat-generation check.
    BEGIN
        UPDATE "order" SET status = 'готовится' WHERE status = 'доставлен';
        UPDATE "order"
        SET status = 'доставлен', order_timestamp = month_start - interval '1 minute',
            delivery_timestamp = month_start + interval '1 minute'
        WHERE order_id = selected_order.order_id;

        CALL courier_salary();
        CALL courier_salary();
        ASSERT (SELECT amount = round(cp.coefficient_used * selected_order.commission, 2)
                FROM courier_pay cp WHERE cp.courier_id = selected_order.courier_id
                  AND cp.year = extract(year FROM month_start) AND cp.month = extract(month FROM month_start));
        ASSERT (SELECT commission = selected_order.commission AND sum_with_commission = selected_order.total_amount
                FROM how_much_money WHERE year_month = to_char(month_start, 'YYYY-MM'));
        ASSERT (SELECT count(*) = 1 FROM how_much_money);

        -- 150 × 12 000 ₽ комиссии плюс одна доставка. По ставке 0,1 выплата
        -- допустима, а ошибочное применение будущей ставки 0,2 превысит лимит.
        DELETE FROM courier_pay WHERE courier_id = selected_order.courier_id
          AND year = extract(year FROM month_start) AND month = extract(month FROM month_start);
        WITH extra_orders AS (
            INSERT INTO "order" (courier_id, client_id, address_id, restaurant_id, order_timestamp,
                                 delivery_timestamp, order_amount, status, description)
            SELECT selected_order.courier_id, selected_order.client_id, selected_order.address_id,
                   selected_order.restaurant_id, month_start, month_start + interval '1 minute',
                   120000, 'доставлен', 'Проверка порога зарплаты'
            FROM generate_series(1, 150)
            RETURNING order_id, total_amount
        ), items AS (
            INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
            SELECT o.order_id, i.product_id, 2, 60000
            FROM extra_orders o CROSS JOIN (
                SELECT product_id FROM order_structure WHERE order_id = selected_order.order_id LIMIT 1
            ) i
        )
        INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
        SELECT order_id, 'карта', total_amount, 'tier-' || order_id, month_start, 'успех'
        FROM extra_orders;
        SET CONSTRAINTS ALL IMMEDIATE;
        CALL courier_salary();
        CALL courier_salary();
        ASSERT (SELECT coefficient = 0.2 FROM courier WHERE courier_id = selected_order.courier_id);
        ASSERT (SELECT amount = round(0.1 * (150 * 12000 + selected_order.commission), 2)
                       AND coefficient_used = 0.1
                FROM courier_pay cp WHERE cp.courier_id = selected_order.courier_id
                  AND cp.year = extract(year FROM month_start) AND cp.month = extract(month FROM month_start));
        RAISE SQLSTATE 'Z0001' USING MESSAGE = 'Dispose of cross-month fixture';
    EXCEPTION WHEN SQLSTATE 'Z0001' THEN NULL;
    END;
    RAISE NOTICE 'Regression checks: payment, truncate privileges, finite dates, completion month and 151-delivery tier checked';
END;
$$;

SELECT column_name, data_type FROM information_schema.columns
WHERE table_schema = 'malyshev_food' AND table_name = 'how_much_money' ORDER BY ordinal_position;

CALL insert_test_data(10);
DO $$ BEGIN
    ASSERT (SELECT count(*) = 20 FROM client);
    ASSERT (SELECT count(*) = 100 FROM "order");
    ASSERT (SELECT count(*) = 100 FROM payment);
    ASSERT (SELECT count(*) = 120 FROM courier_pay);
    RAISE NOTICE 'C: repeated generation adds a second valid batch';
END $$;

SET CONSTRAINTS ALL IMMEDIATE;
CALL erase_test_data();
CALL erase_test_data();
SET CONSTRAINTS ALL DEFERRED;
DO $$ DECLARE t name; row_count bigint;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'malyshev_food' LOOP
        EXECUTE format('SELECT count(*) FROM malyshev_food.%I', t) INTO row_count;
        ASSERT row_count = 0, t::text;
    END LOOP;
    RAISE NOTICE 'I: all 12 tables empty, second erase ran successfully';
END $$;
CALL insert_test_data(10);
SELECT count(*) AS orders_after_regeneration FROM "order";
DO $$ BEGIN
    ASSERT (SELECT count(*) = 50 FROM "order");
END $$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;

\if :{?benchmark}
BEGIN;
CALL insert_test_data(1000);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    ASSERT (SELECT count(*) = 5000 AND count(courier_id) = 5000 FROM "order");
    ASSERT NOT EXISTS (
        SELECT FROM "order" o JOIN restaurant r USING (restaurant_id)
        WHERE o.order_timestamp::time < r.work_start OR o.order_timestamp::time >= r.work_end
           OR o.order_timestamp > LOCALTIMESTAMP OR o.delivery_timestamp > LOCALTIMESTAMP
           OR date_trunc('month', o.delivery_timestamp) <> date_trunc('month', o.order_timestamp)
           OR (o.status = 'доставлен' AND (o.delivery_timestamp IS NULL OR
               o.delivery_timestamp - o.order_timestamp NOT BETWEEN interval '20 minutes' AND interval '80 minutes'))
    ), 'Время тестового заказа или доставки вне диапазона';

    -- C.8 из шаблона преподавателя, без ограничения на первые 20 выплат.
    ASSERT (SELECT count(*) = 6000 FROM courier_pay);
    ASSERT NOT EXISTS (
        SELECT FROM courier_pay cp
        WHERE cp.amount <> round(cp.coefficient_used * coalesce((
            SELECT sum(o.commission) FROM "order" o
            WHERE o.courier_id = cp.courier_id AND o.status = 'доставлен'
              AND extract(year FROM o.order_timestamp) = cp.year
              AND extract(month FROM o.order_timestamp) = cp.month
        ), 0), 2)
    ), 'C.8: сумма выплаты не совпала с расчётом по дате оформления';
END;
$$;

EXPLAIN (ANALYZE, TIMING OFF)
SELECT c.courier_id,
       (SELECT count(*) FROM "order" o WHERE o.courier_id = c.courier_id AND o.status = 'доставлен') AS cnt,
       (SELECT coalesce(sum(commission), 0)
        FROM "order" o WHERE o.courier_id = c.courier_id AND o.status = 'доставлен') AS commission_sum
FROM courier c;

EXPLAIN (ANALYZE, TIMING OFF)
SELECT c.courier_id, count(o.order_id) AS cnt, coalesce(sum(o.commission), 0) AS commission_sum
FROM courier c
LEFT JOIN "order" o ON o.courier_id = c.courier_id AND o.status = 'доставлен'
GROUP BY c.courier_id;

EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM get_statistic();
SELECT 'EXPLAIN (ANALYZE, TIMING OFF) ' || prosrc
FROM pg_proc WHERE oid = 'malyshev_food.get_statistic()'::regprocedure
\gexec

ROLLBACK;
\endif
