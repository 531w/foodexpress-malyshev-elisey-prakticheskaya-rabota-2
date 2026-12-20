-- Запускать в отдельном сеансе на пустой схеме после grants.sql.
-- Строки и временные функции откатываются. Номера последовательности расходуются.
BEGIN;
SET LOCAL search_path = malyshev_food, exts, pg_catalog;
DO $$
BEGIN
    IF EXISTS (SELECT FROM restaurant) OR EXISTS (SELECT FROM client) THEN
        RAISE EXCEPTION 'Для сравнения нужна пустая тестовая база';
    END IF;
END;
$$;
SELECT setseed(0.35);
CALL insert_test_data(1000);
SET CONSTRAINTS ALL IMMEDIATE;
ANALYZE restaurant, product, client, "order", order_structure;
SELECT current_setting('server_version') AS version, count(*) AS orders,
       count(*) FILTER (WHERE status = 'доставлен') AS delivered
FROM "order";

CREATE FUNCTION pg_temp.by_max()
RETURNS TABLE (
    restaurant_name varchar,
    best_product_name varchar,
    total_amount numeric,
    avg_amount numeric,
    best_user varchar
)
LANGUAGE sql VOLATILE SET search_path = malyshev_food, pg_catalog AS $$
    WITH delivered AS MATERIALIZED (
        SELECT order_id, restaurant_id, client_id, total_amount
        FROM "order" WHERE status = 'доставлен'
    ), totals AS (
        SELECT d.restaurant_id, sum(d.total_amount) AS total, avg(d.total_amount) AS average
        FROM delivered d GROUP BY d.restaurant_id
    ), product_counts AS (
        SELECT d.restaurant_id, os.product_id, sum(os.quantity) AS quantity
        FROM delivered d JOIN order_structure os USING (order_id)
        GROUP BY d.restaurant_id, os.product_id
    ), best_products AS (
        SELECT restaurant_id,
               (array_agg(product_id))[1 + floor(random() * count(*))::int] AS product_id
        FROM product_counts
        JOIN (SELECT restaurant_id, max(quantity) AS quantity
              FROM product_counts GROUP BY restaurant_id) leaders USING (restaurant_id, quantity)
        GROUP BY restaurant_id
    ), client_counts AS (
        SELECT d.restaurant_id, d.client_id, count(*) AS visits
        FROM delivered d GROUP BY d.restaurant_id, d.client_id
    ), best_clients AS (
        SELECT restaurant_id,
               (array_agg(client_id))[1 + floor(random() * count(*))::int] AS client_id
        FROM client_counts
        JOIN (SELECT restaurant_id, max(visits) AS visits
              FROM client_counts GROUP BY restaurant_id) leaders USING (restaurant_id, visits)
        GROUP BY restaurant_id
    )
    SELECT r.restaurant_name, p.product_name, coalesce(t.total, 0), t.average, c.login
    FROM restaurant r
    LEFT JOIN totals t USING (restaurant_id)
    LEFT JOIN best_products bp USING (restaurant_id)
    LEFT JOIN product p ON p.product_id = bp.product_id
    LEFT JOIN best_clients bc ON bc.restaurant_id = r.restaurant_id
    LEFT JOIN client c ON c.client_id = bc.client_id
$$;

CREATE FUNCTION pg_temp.by_rank()
RETURNS TABLE (
    restaurant_name varchar,
    best_product_name varchar,
    total_amount numeric,
    avg_amount numeric,
    best_user varchar
)
LANGUAGE sql VOLATILE SET search_path = malyshev_food, pg_catalog AS $$
    WITH delivered AS MATERIALIZED (
        SELECT order_id, restaurant_id, client_id, total_amount
        FROM "order" WHERE status = 'доставлен'
    ), product_sales AS (
        SELECT d.restaurant_id, os.product_id,
               rank() OVER (PARTITION BY d.restaurant_id ORDER BY sum(os.quantity) DESC) AS place
        FROM delivered d JOIN order_structure os USING (order_id)
        GROUP BY d.restaurant_id, os.product_id
    ), best_products AS (
        SELECT restaurant_id,
               (array_agg(product_id))[1 + floor(random() * count(*))::int] AS product_id
        FROM product_sales WHERE place = 1
        GROUP BY restaurant_id
    ), client_sales AS (
        SELECT restaurant_id, client_id, count(*) AS visits, sum(total_amount) AS spent,
               rank() OVER (PARTITION BY restaurant_id ORDER BY count(*) DESC) AS place
        FROM delivered GROUP BY restaurant_id, client_id
    ), totals AS (
        SELECT restaurant_id, sum(spent) AS total, sum(spent) / sum(visits) AS average,
               (array_agg(client_id) FILTER (WHERE place = 1))
                   [1 + floor(random() * count(*) FILTER (WHERE place = 1))::int] AS client_id
        FROM client_sales GROUP BY restaurant_id
    )
    SELECT r.restaurant_name, p.product_name, coalesce(t.total, 0), t.average, c.login
    FROM restaurant r
    LEFT JOIN totals t USING (restaurant_id)
    LEFT JOIN best_products bp USING (restaurant_id)
    LEFT JOIN product p ON p.product_id = bp.product_id
    LEFT JOIN client c ON c.client_id = t.client_id
$$;

-- При равенстве результатов имена лидеров могут отличаться.
DO $$
DECLARE
    fn text;
    plan json;
    variants text[] := ARRAY['malyshev_food.get_statistic','pg_temp.by_rank','pg_temp.by_max'];
BEGIN
    CREATE TEMP TABLE timings (variant text, ms numeric);
    CREATE TEMP TABLE reference AS
        SELECT restaurant_name, total_amount, avg_amount FROM get_statistic();
    ASSERT (SELECT count(*) FROM reference) = (SELECT count(*) FROM restaurant);
    FOREACH fn IN ARRAY variants[2:3] LOOP
        EXECUTE format('CREATE TEMP TABLE candidate AS
            SELECT restaurant_name, total_amount, avg_amount FROM %s()', fn);
        IF EXISTS ((TABLE reference EXCEPT ALL TABLE candidate)
                   UNION ALL (TABLE candidate EXCEPT ALL TABLE reference)) THEN
            RAISE EXCEPTION 'Не совпадают итоги %', fn;
        END IF;
        DROP TABLE pg_temp.candidate;
    END LOOP;

    FOR i IN 1..24 LOOP
        FOR j IN 1..3 LOOP
            fn := variants[CASE WHEN i % 2 = 0 THEN j ELSE 4-j END];
            EXECUTE format('EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) SELECT * FROM %s()', fn)
                INTO plan;
            IF i > 4 THEN
                INSERT INTO timings VALUES (fn, (plan->0->>'Execution Time')::numeric);
            END IF;
        END LOOP;
    END LOOP;
END;
$$;
SELECT variant, count(*) AS runs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY ms)::numeric, 3) AS median_ms
FROM timings GROUP BY variant ORDER BY median_ms;
ROLLBACK;
