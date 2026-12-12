CREATE SCHEMA IF NOT EXISTS erp;
ALTER DATABASE autoservice SET search_path TO erp, public;
SET search_path TO erp, public;

CREATE TYPE engine_type_enum AS ENUM (
    'petrol',        -- бензин
    'diesel',        -- дизель
    'hybrid',        -- гибрид
    'electric',      -- электро
    'lpg'            -- газ
);

CREATE TYPE visit_status_enum AS ENUM (
    'scheduled',     -- запланирована
    'confirmed',     -- подтверждена
    'cancelled',     -- отменена
    'completed'      -- выполнена
);

CREATE TYPE booking_status_enum AS ENUM (
    'scheduled',     -- запланировано
    'in_progress',   -- в работе
    'completed',     -- завершено
    'cancelled'      -- отменено
);

CREATE TYPE work_order_status_enum AS ENUM (
    'accepted',      -- принят
    'in_progress',   -- в работе
    'waiting_parts', -- ожидает запчасти
    'ready',         -- готов
    'issued'         -- выдан
);

CREATE TYPE absence_reason_enum AS ENUM (
    'vacation',      -- отпуск
    'sick_leave',    -- больничный
    'day_off',       -- отгул
    'break'          -- перерыв
);

CREATE TABLE service_centers (
    id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    address TEXT NOT NULL,
    name    TEXT NOT NULL UNIQUE,
    city    TEXT NOT NULL
);

CREATE TABLE specializations (
    id                  INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name                TEXT             NOT NULL UNIQUE,
    allowed_country     TEXT             NULL,
    allowed_engine_type engine_type_enum NULL,

    UNIQUE NULLS NOT DISTINCT (allowed_country, allowed_engine_type)
);

CREATE TABLE service_center_specializations (
    service_center_id INTEGER NOT NULL REFERENCES service_centers (id) ON DELETE CASCADE,
    specialization_id INTEGER NOT NULL REFERENCES specializations (id) ON DELETE RESTRICT,

    PRIMARY KEY (service_center_id, specialization_id)
);

CREATE TABLE clients (
    id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name TEXT NOT NULL,
    phone     TEXT NULL UNIQUE,
    email     TEXT NULL UNIQUE,

    CHECK (phone IS NOT NULL OR email IS NOT NULL)
);

CREATE TABLE brands (
    id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name    TEXT NOT NULL UNIQUE,
    country TEXT NOT NULL
);

CREATE TABLE car_models (
    id       INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    brand_id INTEGER NOT NULL REFERENCES brands (id) ON DELETE RESTRICT,
    name     TEXT    NOT NULL,

    UNIQUE (brand_id, name)
);

CREATE TABLE vehicles (
    id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    vin             TEXT             NOT NULL UNIQUE,
    car_model_id    INTEGER          NOT NULL REFERENCES car_models (id) ON DELETE RESTRICT,
    production_year INTEGER          NOT NULL CHECK (production_year >= 1900 AND production_year <= EXTRACT(YEAR FROM CURRENT_DATE) + 1),
    mileage         INTEGER          NOT NULL DEFAULT 0 CHECK (mileage >= 0),
    engine_type     engine_type_enum NOT NULL,
    owner_id        BIGINT           NOT NULL REFERENCES clients (id) ON DELETE RESTRICT
);

CREATE TABLE work_specializations (
    id   SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE service_categories (
    id   SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE services (
    id                      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_id             SMALLINT       NOT NULL REFERENCES service_categories (id) ON DELETE RESTRICT,
    specialization_id       SMALLINT       NOT NULL REFERENCES work_specializations (id) ON DELETE RESTRICT,
    min_grade               SMALLINT       NOT NULL DEFAULT 3 CHECK (min_grade BETWEEN 3 AND 6),
    name                    TEXT           NOT NULL,
    base_price              NUMERIC(12, 2) NOT NULL CHECK (base_price >= 0),
    standard_hours          NUMERIC(6, 2)  NOT NULL CHECK (standard_hours > 0),
    requires_lift           BOOLEAN        NOT NULL DEFAULT TRUE,
    default_warranty_months SMALLINT       NULL CHECK (default_warranty_months > 0),
    default_warranty_km     INTEGER        NULL CHECK (default_warranty_km > 0),

    UNIQUE (category_id, name),
    UNIQUE (id, specialization_id)
);

CREATE TABLE masters (
    id                INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id INTEGER        NOT NULL REFERENCES service_centers (id) ON DELETE RESTRICT,
    full_name         TEXT           NOT NULL,
    hourly_rate       NUMERIC(10, 2) NOT NULL CHECK (hourly_rate > 0),
    is_active         BOOLEAN        NOT NULL DEFAULT TRUE,

    UNIQUE (service_center_id, id)
);

CREATE TABLE master_specialization_links (
    master_id         INTEGER  NOT NULL REFERENCES masters (id) ON DELETE CASCADE,
    specialization_id SMALLINT NOT NULL REFERENCES work_specializations (id) ON DELETE RESTRICT,
    grade             SMALLINT NOT NULL CHECK (grade BETWEEN 3 AND 6),

    PRIMARY KEY (master_id, specialization_id)
);

-- когда мастер выходит на смену
CREATE TABLE master_shifts (
    id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    master_id INTEGER     NOT NULL REFERENCES masters (id) ON DELETE CASCADE,
    starts_at TIMESTAMPTZ NOT NULL,
    ends_at   TIMESTAMPTZ NOT NULL,

    CHECK (ends_at > starts_at)
);
-- исключение мастера из графика
CREATE TABLE master_absences (
    id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    master_id INTEGER             NOT NULL REFERENCES masters (id) ON DELETE CASCADE,
    starts_at TIMESTAMPTZ         NOT NULL,
    ends_at   TIMESTAMPTZ         NULL, -- NULL, если дата выхода ещё неизвестна (напр. открытый больничный)
    reason    absence_reason_enum NOT NULL,

    CHECK (ends_at IS NULL OR ends_at > starts_at)
);

-- тип подъемников
CREATE TABLE lift_types (
    id SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

-- сами подъемники
CREATE TABLE lifts (
    id                INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id INTEGER  NOT NULL REFERENCES service_centers (id) ON DELETE CASCADE,
    lift_type_id      SMALLINT NOT NULL REFERENCES lift_types (id) ON DELETE RESTRICT,
    code              TEXT     NOT NULL CHECK (length(trim(code)) > 0),
    is_active         BOOLEAN  NOT NULL DEFAULT TRUE,

    UNIQUE (service_center_id, code),
    UNIQUE (service_center_id, id)
);

-- перечисляет, на каких типах оборудования можно делать конкретную услугу
CREATE TABLE service_lift_types (
    service_id   INTEGER  NOT NULL REFERENCES services (id) ON DELETE CASCADE,
    lift_type_id SMALLINT NOT NULL REFERENCES lift_types (id) ON DELETE RESTRICT,

    PRIMARY KEY (service_id, lift_type_id)
);

-- счетчик количества подъемниклв
CREATE VIEW service_center_lift_counts AS
SELECT
    c.id AS service_center_id,
    count(l.id) AS lift_count,
    count(l.id) FILTER (WHERE l.is_active) AS active_lift_count
FROM service_centers c
LEFT JOIN lifts l ON l.service_center_id = c.id
GROUP BY c.id;


CREATE TABLE client_visits (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id         BIGINT            NOT NULL REFERENCES clients (id) ON DELETE RESTRICT,
    vehicle_id        BIGINT            NOT NULL REFERENCES vehicles (id) ON DELETE RESTRICT,
    service_id        INTEGER           NULL     REFERENCES services (id) ON DELETE RESTRICT, -- можно удалить совсем
    service_center_id INTEGER           NOT NULL REFERENCES service_centers (id) ON DELETE RESTRICT,
    visit_datetime    TIMESTAMPTZ       NOT NULL,
    status            visit_status_enum NOT NULL DEFAULT 'scheduled',

    UNIQUE (service_center_id, id)
);

 -- каким ресурсами выполняется 
CREATE TABLE resource_bookings (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id INTEGER             NOT NULL,
    visit_id          BIGINT              NOT NULL,
    service_id        INTEGER             NOT NULL,
    specialization_id SMALLINT            NOT NULL,
    master_id         INTEGER             NOT NULL,
    lift_id           INTEGER             NULL, -- NULL, если работа без подъёмника
    planned_start     TIMESTAMPTZ         NOT NULL,
    planned_end       TIMESTAMPTZ         NOT NULL,
    actual_start      TIMESTAMPTZ         NULL,
    actual_end        TIMESTAMPTZ         NULL,
    status            booking_status_enum NOT NULL DEFAULT 'scheduled',

    CHECK (planned_end > planned_start),
    CHECK (actual_end IS NULL OR actual_start IS NOT NULL),
    CHECK (actual_end IS NULL OR actual_end >= actual_start),
    CHECK (
        (status = 'scheduled'   AND actual_start IS NULL AND actual_end IS NULL)
        OR (status = 'in_progress' AND actual_start IS NOT NULL AND actual_end IS NULL)
        OR (status = 'completed'   AND actual_start IS NOT NULL AND actual_end IS NOT NULL)
        OR (status = 'cancelled')
    ),

    FOREIGN KEY (service_id, specialization_id)
        REFERENCES services (id, specialization_id) ON DELETE RESTRICT,
    FOREIGN KEY (service_center_id, visit_id)
        REFERENCES client_visits (service_center_id, id) ON DELETE CASCADE,
    FOREIGN KEY (service_center_id, master_id)
        REFERENCES masters (service_center_id, id) ON DELETE RESTRICT,
    FOREIGN KEY (master_id, specialization_id)
        REFERENCES master_specialization_links (master_id, specialization_id) ON DELETE RESTRICT,
    FOREIGN KEY (service_center_id, lift_id)
        REFERENCES lifts (service_center_id, id) ON DELETE RESTRICT
);

-- заказ-наряд
CREATE TABLE work_orders (
    id                    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    visit_id              BIGINT                 NOT NULL UNIQUE REFERENCES client_visits (id) ON DELETE RESTRICT,
    started_at            TIMESTAMPTZ            NOT NULL DEFAULT now(),
    completed_at          TIMESTAMPTZ            NULL,
    status                work_order_status_enum NOT NULL DEFAULT 'accepted',
    mileage_at_acceptance INTEGER                NOT NULL CHECK (mileage_at_acceptance >= 0),

    CHECK (completed_at IS NULL OR completed_at >= started_at),
    CHECK (
        (status IN ('ready', 'issued') AND completed_at IS NOT NULL)
        OR (status NOT IN ('ready', 'issued') AND completed_at IS NULL)
    )
);

CREATE TABLE order_services (
    id             BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id  BIGINT         NOT NULL REFERENCES work_orders (id) ON DELETE CASCADE,
    service_id     INTEGER        NOT NULL REFERENCES services (id) ON DELETE RESTRICT,
    price          NUMERIC(12, 2) NOT NULL CHECK (price >= 0),
    standard_hours NUMERIC(6, 2)  NOT NULL CHECK (standard_hours > 0),
    completed_at   TIMESTAMPTZ    NULL,

    UNIQUE (work_order_id, id)
);

CREATE TABLE order_service_masters (
    order_service_id BIGINT        NOT NULL REFERENCES order_services (id) ON DELETE CASCADE,
    master_id        INTEGER       NOT NULL REFERENCES masters (id) ON DELETE RESTRICT,
    actual_hours     NUMERIC(6, 2) NOT NULL CHECK (actual_hours > 0),

    PRIMARY KEY (order_service_id, master_id)
);

-- общие ресурсы на все филиалы
CREATE TABLE parts (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku           TEXT           NOT NULL CHECK (length(trim(sku)) > 0),
    manufacturer  TEXT           NOT NULL CHECK (length(trim(manufacturer)) > 0),
    name          TEXT           NOT NULL,
    base_price    NUMERIC(12, 2) NOT NULL CHECK (base_price >= 0),
    is_consumable BOOLEAN        NOT NULL DEFAULT FALSE,

    UNIQUE (manufacturer, sku)
);

-- ресурсы на филиал
CREATE TABLE inventory (
    service_center_id INTEGER NOT NULL REFERENCES service_centers (id) ON DELETE CASCADE,
    part_id           BIGINT  NOT NULL REFERENCES parts (id) ON DELETE RESTRICT,
    quantity          INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    min_quantity      INTEGER NOT NULL DEFAULT 0 CHECK (min_quantity >= 0),

    PRIMARY KEY (service_center_id, part_id)
);

CREATE TABLE order_parts (
    work_order_id BIGINT         NOT NULL REFERENCES work_orders (id) ON DELETE CASCADE,
    part_id       BIGINT         NOT NULL REFERENCES parts (id) ON DELETE RESTRICT,
    quantity      INTEGER        NOT NULL CHECK (quantity > 0),
    unit_price    NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0),

    PRIMARY KEY (work_order_id, part_id)
);

CREATE TABLE ratings (
    id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id    BIGINT      NOT NULL,
    order_service_id BIGINT      NOT NULL,
    master_id        INTEGER     NOT NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    rating           SMALLINT    NOT NULL CHECK (rating BETWEEN 1 AND 5),

    FOREIGN KEY (work_order_id, order_service_id)
        REFERENCES order_services (work_order_id, id) ON DELETE RESTRICT,
    FOREIGN KEY (order_service_id, master_id)
        REFERENCES order_service_masters (order_service_id, master_id) ON DELETE RESTRICT,
    UNIQUE (work_order_id, master_id)
);

CREATE TABLE warranties (
    order_service_id BIGINT      PRIMARY KEY REFERENCES order_services (id) ON DELETE RESTRICT,
    warranty_months  SMALLINT    NULL CHECK (warranty_months > 0),
    warranty_km      INTEGER     NULL CHECK (warranty_km > 0),
    voided_at        TIMESTAMPTZ NULL,
    voided_reason    TEXT        NULL,

    CHECK (warranty_months IS NOT NULL OR warranty_km IS NOT NULL),
    CHECK (
        (voided_at IS NULL AND voided_reason IS NULL)
        OR (voided_at IS NOT NULL AND voided_reason IS NOT NULL AND length(trim(voided_reason)) > 0)
    )
);
