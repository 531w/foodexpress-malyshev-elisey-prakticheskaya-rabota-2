CREATE SCHEMA malyshev_food;
SET search_path = malyshev_food, exts, pg_catalog;

CREATE TYPE restaurant_status AS ENUM ('активен', 'неактивен');
CREATE TYPE product_status AS ENUM ('доступно', 'нет_в_наличии', 'архив');
CREATE TYPE courier_status AS ENUM ('свободен', 'занят', 'на_доставке', 'уволен');
CREATE TYPE order_status AS ENUM ('создан', 'готовится', 'в_доставке', 'доставлен', 'отменён');
CREATE TYPE order_pay_status AS ENUM ('ожидает', 'оплачен', 'ошибка');
CREATE TYPE payment_status AS ENUM ('успех', 'ошибка', 'в_обработке');
CREATE TYPE payment_type AS ENUM ('карта', 'наличные', 'безнал');
CREATE TYPE review_entity_type AS ENUM ('блюдо', 'ресторан', 'заказ');

CREATE TABLE client (
    client_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    login varchar(80) NOT NULL UNIQUE,
    password varchar(32) NOT NULL,
    phone_number varchar(20) NOT NULL UNIQUE,
    CONSTRAINT client_login_not_empty CHECK (btrim(login) <> ''),
    CONSTRAINT client_phone_not_empty CHECK (btrim(phone_number) <> ''),
    CONSTRAINT client_password_md5 CHECK (password ~ '^[0-9a-f]{32}$')
);

CREATE TABLE address (
    address_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    street varchar(150) NOT NULL,
    house_number varchar(20) NOT NULL,
    apartment_office varchar(20),
    CONSTRAINT address_street_not_empty CHECK (btrim(street) <> ''),
    CONSTRAINT address_house_not_empty CHECK (btrim(house_number) <> ''),
    CONSTRAINT address_apartment_not_empty CHECK (btrim(apartment_office) <> ''),
    CONSTRAINT address_physical_key UNIQUE NULLS NOT DISTINCT (street, house_number, apartment_office)
);

CREATE TABLE client_address (
    client_id uuid REFERENCES client ON DELETE CASCADE,
    address_id uuid REFERENCES address,
    PRIMARY KEY (client_id, address_id)
);

CREATE TABLE restaurant (
    restaurant_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    restaurant_name varchar(120) NOT NULL,
    address_id uuid NOT NULL UNIQUE REFERENCES address,
    description text NOT NULL,
    work_start time NOT NULL,
    work_end time NOT NULL,
    inn varchar(12) NOT NULL CHECK (inn ~ '^([0-9]{10}|[0-9]{12})$'),
    ogrn varchar(15) NOT NULL CHECK (ogrn ~ '^([0-9]{13}|[0-9]{15})$'),
    settlement_account varchar(20) NOT NULL CHECK (settlement_account ~ '^[0-9]{20}$'),
    rating numeric,
    status restaurant_status NOT NULL,
    CONSTRAINT restaurant_name_not_empty CHECK (btrim(restaurant_name) <> ''),
    CONSTRAINT restaurant_rating_range CHECK (rating BETWEEN 0 AND 5),
    CONSTRAINT restaurant_work_hours CHECK (work_end > work_start)
);

CREATE TABLE courier (
    courier_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    surname varchar(80) NOT NULL,
    first_name varchar(80) NOT NULL,
    patronymic varchar(80),
    phone_number varchar(20) NOT NULL,
    status courier_status NOT NULL,
    hire_date date NOT NULL,
    dismissal_date date,
    coefficient numeric(2,1) NOT NULL DEFAULT 0.1,
    CONSTRAINT courier_name_not_empty CHECK (btrim(surname) <> '' AND btrim(first_name) <> '' AND (patronymic IS NULL OR btrim(patronymic) <> '')),
    CONSTRAINT courier_phone_not_empty CHECK (btrim(phone_number) <> ''),
    CONSTRAINT courier_coefficient_range CHECK (coefficient BETWEEN 0.1 AND 0.5),
    CONSTRAINT courier_dismissal_date CHECK ((status = 'уволен') = (dismissal_date IS NOT NULL)),
    CONSTRAINT courier_dismissal_order CHECK (dismissal_date >= hire_date)
);

CREATE TABLE courier_pay (
    year integer,
    month integer,
    courier_id uuid REFERENCES courier,
    amount numeric(8,2) NOT NULL,
    coefficient_used numeric(2,1) NOT NULL,
    PRIMARY KEY (year, month, courier_id),
    CONSTRAINT courier_pay_year_range CHECK (year BETWEEN 1 AND 9999),
    CONSTRAINT courier_pay_month_range CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT courier_pay_amount_nonnegative CHECK (amount >= 0 AND amount < 'Infinity'::numeric),
    CONSTRAINT courier_pay_coefficient_range CHECK (coefficient_used BETWEEN 0.1 AND 0.5)
);

CREATE TABLE product_category (
    product_category_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_category_name varchar(100) NOT NULL,
    CONSTRAINT category_name_not_empty CHECK (btrim(product_category_name) <> '')
);

CREATE TABLE product (
    product_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_name varchar(150) NOT NULL,
    product_category_id uuid NOT NULL REFERENCES product_category,
    restaurant_id uuid NOT NULL REFERENCES restaurant,
    price numeric(7,2) NOT NULL,
    photo_url text,
    rating numeric,
    status product_status NOT NULL,
    description text NOT NULL,
    CONSTRAINT product_name_not_empty CHECK (btrim(product_name) <> ''),
    CONSTRAINT product_price_nonnegative CHECK (price >= 0 AND price < 'Infinity'::numeric),
    CONSTRAINT product_rating_range CHECK (rating BETWEEN 0 AND 5)
);

CREATE TABLE "order" (
    order_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    courier_id uuid REFERENCES courier,
    client_id uuid NOT NULL REFERENCES client,
    address_id uuid NOT NULL REFERENCES address,
    restaurant_id uuid NOT NULL REFERENCES restaurant,
    order_timestamp timestamp NOT NULL DEFAULT LOCALTIMESTAMP,
    delivery_timestamp timestamp,
    order_amount numeric(14,2) NOT NULL,
    commission numeric(14,2) GENERATED ALWAYS AS (round(order_amount * 0.10, 2)) STORED NOT NULL,
    total_amount numeric(14,2) GENERATED ALWAYS AS (order_amount + round(order_amount * 0.10, 2)) STORED NOT NULL,
    status order_status NOT NULL DEFAULT 'создан',
    pay_status order_pay_status NOT NULL DEFAULT 'ожидает',
    description text NOT NULL DEFAULT '',
    CONSTRAINT order_courier_required CHECK (status NOT IN ('в_доставке','доставлен') OR courier_id IS NOT NULL),
    CONSTRAINT order_client_address_fk FOREIGN KEY (client_id, address_id)
        REFERENCES client_address (client_id, address_id),
    CONSTRAINT order_total_minimum CHECK (total_amount >= 1000 AND total_amount < 'Infinity'::numeric),
    CONSTRAINT order_created_in_calendar CHECK (
        order_timestamp >= timestamp '0001-01-01' AND order_timestamp < timestamp '10000-01-01'
    ),
    CONSTRAINT order_delivered_in_calendar CHECK (
        delivery_timestamp >= timestamp '0001-01-01' AND delivery_timestamp < timestamp '10000-01-01'
    ),
    CONSTRAINT order_delivery_required CHECK (status <> 'доставлен' OR delivery_timestamp IS NOT NULL),
    CONSTRAINT order_delivery_after_creation CHECK (delivery_timestamp >= order_timestamp)
);

CREATE TABLE order_structure (
    order_id uuid REFERENCES "order" ON DELETE CASCADE,
    product_id uuid REFERENCES product,
    quantity numeric(12,3) NOT NULL,
    unit_price numeric(7,2) NOT NULL,
    PRIMARY KEY (order_id, product_id),
    CONSTRAINT order_structure_quantity_positive CHECK (quantity > 0 AND quantity < 'Infinity'::numeric),
    CONSTRAINT order_structure_price_nonnegative CHECK (unit_price >= 0 AND unit_price < 'Infinity'::numeric)
);

CREATE TABLE payment (
    payment_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id uuid NOT NULL REFERENCES "order" ON DELETE CASCADE,
    payment_type payment_type NOT NULL,
    amount numeric(14,2) NOT NULL,
    transaction_id varchar(120) NOT NULL UNIQUE,
    transaction_timestamp timestamp NOT NULL,
    status payment_status NOT NULL,
    CONSTRAINT payment_transaction_id_not_empty CHECK (btrim(transaction_id) <> '')
);

CREATE UNIQUE INDEX payment_one_success_per_order ON payment (order_id)
WHERE status = 'успех';

CREATE TABLE review (
    review_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    review_timestamp timestamp NOT NULL,
    entity_id uuid NOT NULL,
    entity_type review_entity_type NOT NULL,
    order_id uuid NOT NULL REFERENCES "order" ON DELETE CASCADE,
    description text NOT NULL,
    photo_url text,
    rating numeric NOT NULL,
    CONSTRAINT review_rating_range CHECK (rating BETWEEN 1 AND 5),
    CONSTRAINT review_one_per_order_entity UNIQUE (order_id, entity_type, entity_id)
);

CREATE INDEX product_restaurant_idx ON product (restaurant_id);
CREATE INDEX order_delivered_by_courier_idx ON "order" (courier_id, delivery_timestamp)
WHERE status = 'доставлен';
CREATE INDEX order_structure_product_idx ON order_structure (product_id);
CREATE INDEX payment_order_idx ON payment (order_id);
CREATE INDEX review_entity_idx ON review (entity_type, entity_id);
