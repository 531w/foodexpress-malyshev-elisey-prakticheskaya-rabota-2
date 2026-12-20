SET search_path = malyshev_food, exts, pg_catalog;

CREATE FUNCTION get_statistic()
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

CREATE VIEW review_with_client AS
SELECT r.review_id, o.client_id, r.review_timestamp, r.entity_id, r.entity_type,
       r.order_id, r.description, r.photo_url, r.rating
FROM review r JOIN "order" o USING (order_id);

CREATE VIEW how_much_money AS
WITH RECURSIVE sales AS (
    SELECT date_trunc('month', delivery_timestamp)::date AS month_start,
           sum(order_amount) AS no_commission, sum(total_amount) AS with_commission
    FROM "order" WHERE status = 'доставлен'
    GROUP BY 1
), bounds AS (
    SELECT min(month_start) AS first_month, max(month_start) AS last_month
    FROM sales
), months AS (
    SELECT first_month AS month_start FROM bounds WHERE first_month IS NOT NULL
    UNION ALL
    SELECT (m.month_start + interval '1 month')::date
    FROM months m CROSS JOIN bounds b WHERE m.month_start < b.last_month
), salaries AS (
    SELECT make_date(year, month, 1) AS month_start, sum(amount) AS paid
    FROM courier_pay GROUP BY 1
), monthly AS (
    SELECT m.month_start,
           coalesce(s.no_commission, 0) AS sum_no_commission,
           coalesce(s.with_commission, 0) AS sum_with_commission,
           coalesce(s.with_commission - s.no_commission, 0) AS commission,
           coalesce(cp.paid, 0) AS courier_pay
    FROM months m LEFT JOIN sales s USING (month_start)
    LEFT JOIN salaries cp USING (month_start)
), compared AS (
    SELECT *, lag(commission) OVER (ORDER BY month_start) AS prev_commission
    FROM monthly
)
SELECT to_char(month_start, 'YYYY-MM') AS year_month,
       sum_no_commission, sum_with_commission, commission, prev_commission,
       commission - prev_commission AS commission_diff,
       courier_pay, commission - courier_pay AS net_profit
FROM compared;
