DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;

    EXECUTE format(
        'ALTER ROLE inspector IN DATABASE %I SET search_path = malyshev_food, exts, public',
        current_database()
    );
END;
$$;

GRANT ALL ON SCHEMA malyshev_food TO inspector;
GRANT USAGE ON SCHEMA exts, information_schema, pg_catalog TO inspector;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA malyshev_food TO inspector;
REVOKE TRUNCATE ON ALL TABLES IN SCHEMA malyshev_food FROM inspector;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA malyshev_food TO inspector;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA malyshev_food TO inspector;
