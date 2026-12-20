-- Запускать администратором в отдельной тестовой базе после grants.sql.
BEGIN;
SET LOCAL track_functions = 'all';
SET LOCAL ROLE inspector;
SET LOCAL search_path = malyshev_food, exts, pg_catalog;
CALL insert_test_data(1000);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$
DECLARE
    rating_calls bigint;
BEGIN
    rating_calls := coalesce(pg_stat_get_xact_function_calls('rating_change()'::regprocedure), 0);
    ASSERT rating_calls = 0, 'Генератор вызвал rating_change';
    ASSERT coalesce(pg_stat_get_xact_function_calls('check_batch_rating()'::regprocedure), 0) > 0;
    UPDATE review SET rating = 4
    WHERE review_id = (SELECT review_id FROM review WHERE entity_type = 'блюдо' LIMIT 1);
    ASSERT pg_stat_get_xact_function_calls('rating_change()'::regprocedure) = 1;
    RAISE NOTICE 'Вызовы rating_change за генерацию: %. После обычной правки: 1', rating_calls;
END;
$$;
ROLLBACK;
