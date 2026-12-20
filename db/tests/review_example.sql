-- E.3 и E.4. Запустить целиком в отдельном сеансе inspector на пустой учебной схеме.
BEGIN;
SET LOCAL search_path = malyshev_food, exts, pg_catalog;

DO $$
BEGIN
    IF EXISTS (SELECT FROM "order") THEN
        RAISE EXCEPTION 'Для примера нужна пустая тестовая схема';
    END IF;
END;
$$;

CALL insert_test_data(1);
SET CONSTRAINTS ALL IMMEDIATE;

-- Берём блюдо из реальной позиции доставленного заказа этой тестовой партии.
CREATE TEMP TABLE example_target ON COMMIT DROP AS
SELECT o.order_id, o.client_id, os.product_id
FROM "order" o JOIN order_structure os USING (order_id)
WHERE o.status = 'доставлен'
ORDER BY o.order_id, os.product_id
LIMIT 1;

-- Для однозначного результата оставляем выбранное блюдо без оценок.
DELETE FROM review r USING example_target t
WHERE r.entity_type = 'блюдо' AND r.entity_id = t.product_id;

-- E.3. UUID назначается автоматически. Автор определяется через order_id.
INSERT INTO review (review_timestamp, entity_id, entity_type, order_id, description, rating)
SELECT localtimestamp, product_id, 'блюдо', order_id, 'Тестовый отзыв', 5
FROM example_target
RETURNING review_id, order_id, entity_id;

SELECT v.review_id, v.client_id AS author_id, t.client_id AS buyer_id,
       v.client_id = t.client_id AS same_client, p.rating AS rating_after_insert
FROM example_target t
JOIN review_with_client v ON v.order_id = t.order_id
    AND v.entity_type = 'блюдо' AND v.entity_id = t.product_id
JOIN product p ON p.product_id = t.product_id;

-- E.4. Удаляем единственный отзыв на блюдо.
DELETE FROM review r USING example_target t
WHERE r.order_id = t.order_id AND r.entity_type = 'блюдо' AND r.entity_id = t.product_id;

SELECT p.product_id, p.rating IS NULL AS rating_cleared
FROM example_target t JOIN product p USING (product_id);

ROLLBACK;
