-- Самостоятельная схема AutoService Pro для новой базы PostgreSQL 16.
BEGIN;
CREATE SCHEMA erp;
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;
SET LOCAL search_path TO erp, public, pg_catalog;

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

CREATE TYPE work_order_status_enum AS ENUM (
    'accepted',      -- принят
    'in_progress',   -- в работе
    'waiting_parts', -- ожидает запчасти
    'ready',         -- готов
    'issued'         -- выдан
);

CREATE TABLE service_centers (
    id      INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    address TEXT NOT NULL,
    name    TEXT NOT NULL UNIQUE,
    city    TEXT NOT NULL,
    time_zone TEXT NOT NULL DEFAULT 'Europe/Moscow',
    scheduling_version BIGINT NOT NULL DEFAULT 0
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
    production_year INTEGER          NOT NULL
        CHECK (production_year >= 1900 AND production_year <= EXTRACT(YEAR FROM CURRENT_DATE) + 1),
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
    name TEXT NOT NULL UNIQUE,
    is_routine_maintenance BOOLEAN NOT NULL DEFAULT FALSE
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
    full_name         TEXT           NOT NULL,
    hourly_rate       NUMERIC(10, 2) NOT NULL CHECK (hourly_rate > 0),
    is_active         BOOLEAN        NOT NULL DEFAULT TRUE,
    scheduling_version BIGINT NOT NULL DEFAULT 0
);

CREATE TABLE master_specialization_links (
    master_id         INTEGER  NOT NULL REFERENCES masters (id) ON DELETE CASCADE,
    specialization_id SMALLINT NOT NULL REFERENCES work_specializations (id) ON DELETE RESTRICT,
    grade             SMALLINT NOT NULL CHECK (grade BETWEEN 3 AND 6),

    PRIMARY KEY (master_id, specialization_id)
);

-- Периоды работы в филиале, расписание и исключения из расписания.
CREATE TABLE master_placements (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    master_id INTEGER NOT NULL REFERENCES masters (id),
    service_center_id INTEGER NOT NULL REFERENCES service_centers (id),
    period TSTZRANGE NOT NULL,
    CHECK (NOT isempty(period) AND NOT lower_inf(period) AND lower_inc(period) AND NOT upper_inc(period)),
    UNIQUE (id, master_id, service_center_id),
    EXCLUDE USING gist (master_id WITH =, period WITH &&)
);

CREATE TABLE master_shifts (
    master_id INTEGER NOT NULL REFERENCES masters (id),
    period TSTZRANGE NOT NULL,
    CHECK (NOT isempty(period) AND NOT lower_inf(period) AND NOT upper_inf(period)
           AND lower_inc(period) AND NOT upper_inc(period)),
    EXCLUDE USING gist (master_id WITH =, period WITH &&)
);

CREATE TABLE master_absences (
    master_id INTEGER NOT NULL REFERENCES masters (id),
    period TSTZRANGE NOT NULL,
    reason TEXT NOT NULL CHECK (btrim(reason) <> ''),
    CHECK (NOT isempty(period) AND NOT lower_inf(period) AND lower_inc(period) AND NOT upper_inc(period)),
    EXCLUDE USING gist (master_id WITH =, period WITH &&)
);

CREATE TABLE lift_types (
    id SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE lifts (
    id                INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id INTEGER NOT NULL REFERENCES service_centers (id) ON DELETE CASCADE,
    lift_type_id SMALLINT NOT NULL REFERENCES lift_types (id),
    code              TEXT    NOT NULL CHECK (length(trim(code)) > 0),
    is_active         BOOLEAN NOT NULL DEFAULT TRUE,

    UNIQUE (service_center_id, code),
    UNIQUE (service_center_id, id)
);

CREATE TABLE service_lift_types (
    service_id INTEGER NOT NULL REFERENCES services (id),
    lift_type_id SMALLINT NOT NULL REFERENCES lift_types (id),
    PRIMARY KEY (service_id, lift_type_id)
);

CREATE VIEW service_center_lift_counts AS
SELECT c.id AS service_center_id, count(l.id) AS lift_count,
       count(l.id) FILTER (WHERE l.is_active) AS active_lift_count
FROM service_centers c
LEFT JOIN lifts l ON l.service_center_id = c.id
GROUP BY c.id;

CREATE TABLE client_visits (
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id         BIGINT            NOT NULL REFERENCES clients (id) ON DELETE RESTRICT,
    vehicle_id        BIGINT            NOT NULL REFERENCES vehicles (id) ON DELETE RESTRICT,
    service_id        INTEGER           NOT NULL REFERENCES services (id) ON DELETE RESTRICT,
    service_center_id INTEGER           NOT NULL REFERENCES service_centers (id) ON DELETE RESTRICT,
    visit_datetime TIMESTAMPTZ NOT NULL,
    planned_end_at TIMESTAMPTZ NOT NULL,
    status            visit_status_enum NOT NULL DEFAULT 'scheduled',

    UNIQUE (service_center_id, id),
    CHECK (visit_datetime < planned_end_at)
);

-- Визит может включать несколько последовательных работ.
CREATE TABLE visit_jobs (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    visit_id BIGINT NOT NULL REFERENCES client_visits (id),
    service_id INTEGER NOT NULL REFERENCES services (id),
    starts_at TIMESTAMPTZ NOT NULL,
    ends_at TIMESTAMPTZ NOT NULL,
    period TSTZRANGE GENERATED ALWAYS AS (tstzrange(starts_at, ends_at, '[)')) STORED,
    CHECK (starts_at < ends_at),
    UNIQUE (id, visit_id, service_id, starts_at, ends_at),
    EXCLUDE USING gist (visit_id WITH =, period WITH &&)
);

CREATE TABLE resource_bookings (
    job_id BIGINT PRIMARY KEY,
    visit_id BIGINT NOT NULL,
    service_center_id INTEGER NOT NULL,
    service_id INTEGER NOT NULL,
    master_id INTEGER NOT NULL,
    placement_id BIGINT NOT NULL,
    lift_id INTEGER,
    starts_at TIMESTAMPTZ NOT NULL,
    ends_at TIMESTAMPTZ NOT NULL,
    cancelled_at TIMESTAMPTZ,
    period TSTZRANGE GENERATED ALWAYS AS (tstzrange(starts_at, ends_at, '[)')) STORED,
    FOREIGN KEY (job_id, visit_id, service_id, starts_at, ends_at)
        REFERENCES visit_jobs (id, visit_id, service_id, starts_at, ends_at),
    FOREIGN KEY (service_center_id, visit_id)
        REFERENCES client_visits (service_center_id, id),
    FOREIGN KEY (placement_id, master_id, service_center_id)
        REFERENCES master_placements (id, master_id, service_center_id),
    FOREIGN KEY (service_center_id, lift_id) REFERENCES lifts (service_center_id, id),
    UNIQUE (job_id, visit_id, service_id, master_id),
    EXCLUDE USING gist (master_id WITH =, period WITH &&) WHERE (cancelled_at IS NULL),
    EXCLUDE USING gist (lift_id WITH =, period WITH &&)
        WHERE (cancelled_at IS NULL AND lift_id IS NOT NULL),
    EXCLUDE USING gist (visit_id WITH =, period WITH &&) WHERE (cancelled_at IS NULL)
);

CREATE VIEW lift_bookings AS
SELECT lift_id, service_center_id, visit_id, job_id, starts_at, ends_at, cancelled_at
FROM resource_bookings
WHERE lift_id IS NOT NULL;

CREATE TABLE work_orders (
    id                    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    visit_id              BIGINT                 NOT NULL UNIQUE REFERENCES client_visits (id) ON DELETE RESTRICT,
    started_at            TIMESTAMPTZ            NOT NULL DEFAULT clock_timestamp(),
    completed_at          TIMESTAMPTZ            NULL,
    status                work_order_status_enum NOT NULL DEFAULT 'accepted',
    mileage_at_acceptance INTEGER                NOT NULL CHECK (mileage_at_acceptance >= 0),
    detail_version BIGINT NOT NULL DEFAULT 0,

    UNIQUE (id, visit_id),
    CHECK (completed_at IS NULL OR completed_at >= started_at),
    CHECK (
        (status IN ('ready', 'issued') AND completed_at IS NOT NULL)
        OR (status NOT IN ('ready', 'issued') AND completed_at IS NULL)
    )
);

CREATE TABLE parts (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku           TEXT           NOT NULL CHECK (length(trim(sku)) > 0),
    manufacturer  TEXT           NOT NULL CHECK (length(trim(manufacturer)) > 0),
    name          TEXT           NOT NULL,
    base_price    NUMERIC(12, 2) NOT NULL CHECK (base_price >= 0),
    is_consumable BOOLEAN        NOT NULL DEFAULT FALSE,

    UNIQUE (manufacturer, sku)
);

CREATE TABLE inventory (
    service_center_id INTEGER NOT NULL REFERENCES service_centers (id) ON DELETE CASCADE,
    part_id           BIGINT  NOT NULL REFERENCES parts (id) ON DELETE RESTRICT,
    quantity          INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    reserved_quantity INTEGER NOT NULL DEFAULT 0,
    min_quantity      INTEGER NOT NULL DEFAULT 0 CHECK (min_quantity >= 0),

    PRIMARY KEY (service_center_id, part_id),
    CHECK (reserved_quantity BETWEEN 0 AND quantity)
);

CREATE TABLE visit_requested_parts (
    visit_id BIGINT NOT NULL REFERENCES client_visits (id),
    part_id BIGINT NOT NULL REFERENCES parts (id),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (visit_id, part_id)
);

CREATE TABLE order_services (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id BIGINT NOT NULL,
    visit_id BIGINT NOT NULL,
    job_id BIGINT NOT NULL UNIQUE,
    master_id INTEGER NOT NULL,
    service_id INTEGER NOT NULL,
    price NUMERIC(12, 2) NOT NULL CHECK (price >= 0),
    standard_hours NUMERIC(6, 2) NOT NULL CHECK (standard_hours > 0),
    is_routine_maintenance BOOLEAN NOT NULL,
    completed_at TIMESTAMPTZ,
    mileage_at_completion INTEGER CHECK (mileage_at_completion >= 0),
    FOREIGN KEY (work_order_id, visit_id) REFERENCES work_orders (id, visit_id),
    FOREIGN KEY (job_id, visit_id, service_id, master_id)
        REFERENCES resource_bookings (job_id, visit_id, service_id, master_id),
    CHECK ((completed_at IS NULL) = (mileage_at_completion IS NULL)),
    UNIQUE (id, master_id),
    UNIQUE (work_order_id, master_id, id)
);

CREATE TABLE work_logs (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_service_id BIGINT NOT NULL,
    master_id INTEGER NOT NULL,
    started_at TIMESTAMPTZ NOT NULL,
    ended_at TIMESTAMPTZ NOT NULL,
    CHECK (started_at < ended_at),
    FOREIGN KEY (order_service_id, master_id) REFERENCES order_services (id, master_id),
    EXCLUDE USING gist (master_id WITH =, tstzrange(started_at, ended_at, '[)') WITH &&)
);

CREATE TABLE order_stock_reservations (
    work_order_id BIGINT NOT NULL REFERENCES work_orders (id),
    service_center_id INTEGER NOT NULL,
    part_id BIGINT NOT NULL,
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    unit_price NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0),
    settled_at TIMESTAMPTZ,
    PRIMARY KEY (work_order_id, part_id),
    FOREIGN KEY (service_center_id, part_id) REFERENCES inventory (service_center_id, part_id)
);

CREATE TABLE order_parts (
    work_order_id BIGINT NOT NULL,
    part_id BIGINT NOT NULL,
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    unit_price NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0),
    PRIMARY KEY (work_order_id, part_id),
    FOREIGN KEY (work_order_id, part_id) REFERENCES order_stock_reservations (work_order_id, part_id)
);

CREATE TABLE inventory_movements (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id INTEGER NOT NULL,
    part_id BIGINT NOT NULL,
    work_order_id BIGINT REFERENCES work_orders (id),
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    kind TEXT NOT NULL CHECK (kind IN ('receive', 'reserve', 'release', 'consume')),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    FOREIGN KEY (service_center_id, part_id) REFERENCES inventory (service_center_id, part_id),
    CHECK ((kind = 'receive') = (work_order_id IS NULL))
);

CREATE TABLE ratings (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id BIGINT NOT NULL,
    master_id INTEGER NOT NULL,
    order_service_id BIGINT NOT NULL,
    client_id BIGINT NOT NULL REFERENCES clients (id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    rating SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    FOREIGN KEY (work_order_id, master_id, order_service_id)
        REFERENCES order_services (work_order_id, master_id, id),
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

ALTER TABLE client_visits ADD CONSTRAINT visits_one_car_at_a_time
    EXCLUDE USING gist (
        vehicle_id WITH =, tstzrange(visit_datetime, planned_end_at, '[)') WITH &&
    ) WHERE (status IN ('confirmed', 'completed'));

CREATE INDEX visit_vehicle_history_idx ON client_visits (vehicle_id, id);
CREATE INDEX visit_center_calendar_idx ON client_visits (service_center_id, visit_datetime);
CREATE INDEX visit_jobs_visit_idx ON visit_jobs (visit_id);
CREATE INDEX bookings_master_day_idx ON resource_bookings (master_id, starts_at)
    WHERE cancelled_at IS NULL;
CREATE INDEX work_orders_start_idx ON work_orders (started_at);
CREATE INDEX work_orders_completed_idx ON work_orders (completed_at) WHERE completed_at IS NOT NULL;
CREATE INDEX order_services_master_idx ON order_services (master_id, work_order_id);
CREATE INDEX order_services_order_idx ON order_services (work_order_id);
CREATE INDEX order_services_service_idx ON order_services (service_id) WHERE completed_at IS NOT NULL;
CREATE INDEX work_logs_service_idx ON work_logs (order_service_id);
CREATE INDEX ratings_master_idx ON ratings (master_id);

-- Обновление версии сериализует изменения даже при REPEATABLE READ:
-- конкурентный снимок при необходимости получит serialization_failure.
CREATE FUNCTION lock_service_center(p_center INTEGER) RETURNS void
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    UPDATE service_centers SET scheduling_version = scheduling_version + 1 WHERE id = p_center;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Филиал % не найден', p_center;
    END IF;
END;
$$;

CREATE FUNCTION validate_center_time_zone() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = NEW.time_zone) THEN
        RAISE EXCEPTION 'Неизвестный часовой пояс %', NEW.time_zone;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER service_centers_check_time_zone
BEFORE INSERT OR UPDATE OF time_zone ON service_centers
FOR EACH ROW EXECUTE FUNCTION validate_center_time_zone();

CREATE FUNCTION eligible_masters(
    p_center INTEGER, p_service INTEGER, p_period TSTZRANGE,
    p_job BIGINT DEFAULT NULL, p_visit BIGINT DEFAULT NULL, p_check_limit BOOLEAN DEFAULT TRUE
) RETURNS TABLE (master_id INTEGER, placement_id BIGINT)
LANGUAGE sql STABLE SET search_path = erp, pg_catalog AS $$
    SELECT m.id, placement.id
    FROM service_centers c
    JOIN master_placements placement ON placement.service_center_id = c.id
    JOIN masters m ON m.id = placement.master_id AND m.is_active
    JOIN master_specialization_links skill ON skill.master_id = m.id
    JOIN services s ON s.id = p_service
        AND s.specialization_id = skill.specialization_id AND skill.grade >= s.min_grade
    WHERE c.id = p_center AND placement.period @> p_period
      AND EXISTS (
          SELECT 1 FROM master_shifts shift
          WHERE shift.master_id = m.id AND shift.period @> p_period
      )
      AND NOT EXISTS (
          SELECT 1 FROM master_absences a WHERE a.master_id = m.id AND a.period && p_period
      )
      AND NOT EXISTS (
          SELECT 1 FROM resource_bookings b
          WHERE b.master_id = m.id AND b.cancelled_at IS NULL AND b.period && p_period
            AND b.job_id IS DISTINCT FROM p_job
      )
      AND (NOT p_check_limit OR (
          SELECT count(DISTINCT b.visit_id)
          FROM resource_bookings b
          WHERE b.master_id = m.id AND b.cancelled_at IS NULL
            AND b.visit_id IS DISTINCT FROM p_visit
            AND b.starts_at >= (((lower(p_period) AT TIME ZONE c.time_zone)::date)::timestamp
                                 AT TIME ZONE c.time_zone)
            AND b.starts_at < ((((lower(p_period) AT TIME ZONE c.time_zone)::date + 1)::timestamp)
                                AT TIME ZONE c.time_zone)
      ) < 8);
$$;

CREATE FUNCTION eligible_lifts(
    p_center INTEGER, p_service INTEGER, p_period TSTZRANGE, p_job BIGINT DEFAULT NULL
) RETURNS TABLE (lift_id INTEGER)
LANGUAGE sql STABLE SET search_path = erp, pg_catalog AS $$
    SELECT l.id
    FROM services s
    JOIN service_lift_types t ON t.service_id = s.id
    JOIN lifts l ON l.lift_type_id = t.lift_type_id
    WHERE s.id = p_service AND s.requires_lift AND l.is_active AND l.service_center_id = p_center
      AND NOT EXISTS (
          SELECT 1 FROM resource_bookings b
          WHERE b.lift_id = l.id AND b.cancelled_at IS NULL AND b.period && p_period
            AND b.job_id IS DISTINCT FROM p_job
      )
    UNION ALL
    SELECT NULL::INTEGER FROM services WHERE id = p_service AND NOT requires_lift;
$$;

CREATE FUNCTION slot_issue(
    p_center INTEGER, p_service INTEGER, p_period TSTZRANGE,
    p_job BIGINT DEFAULT NULL, p_visit BIGINT DEFAULT NULL
) RETURNS TEXT
LANGUAGE plpgsql STABLE SET search_path = erp, pg_catalog AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM eligible_lifts(p_center, p_service, p_period, p_job)) THEN
        RETURN 'Нет свободного подъёмника подходящего типа';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM eligible_masters(p_center, p_service, p_period, p_job, p_visit)) THEN
        IF EXISTS (SELECT 1 FROM eligible_masters(p_center, p_service, p_period, p_job, p_visit, FALSE)) THEN
            RETURN 'У подходящих мастеров достигнут лимит в 8 заказов за день';
        END IF;
        RETURN 'Нет свободного мастера нужной квалификации на весь интервал';
    END IF;
    RETURN NULL;
END;
$$;

CREATE FUNCTION validate_vehicle_at_center(p_client BIGINT, p_vehicle BIGINT, p_center INTEGER)
RETURNS void
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_owner BIGINT;
    v_engine engine_type_enum;
    v_country TEXT;
BEGIN
    SELECT v.owner_id, v.engine_type, b.country INTO v_owner, v_engine, v_country
    FROM vehicles v JOIN car_models m ON m.id = v.car_model_id JOIN brands b ON b.id = m.brand_id
    WHERE v.id = p_vehicle FOR SHARE OF v;

    IF NOT FOUND OR v_owner IS DISTINCT FROM p_client THEN
        RAISE EXCEPTION 'Записать этот автомобиль может его текущий владелец';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM service_center_specializations link
        JOIN specializations s ON s.id = link.specialization_id
        WHERE link.service_center_id = p_center
          AND (s.allowed_engine_type IS NULL OR s.allowed_engine_type = v_engine)
          AND (s.allowed_country IS NULL OR s.allowed_country = v_country)
    ) THEN
        RAISE EXCEPTION 'Филиал не обслуживает этот автомобиль';
    END IF;
END;
$$;

CREATE FUNCTION guard_visit_draft() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_visit client_visits%ROWTYPE;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.visit_id <> OLD.visit_id THEN
        RAISE EXCEPTION 'Перенос строки в другой визит запрещён';
    END IF;
    SELECT * INTO STRICT v_visit FROM client_visits
    WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.visit_id ELSE NEW.visit_id END FOR UPDATE;

    IF v_visit.status <> 'scheduled' THEN
        RAISE EXCEPTION 'Состав можно редактировать только в запланированном визите';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    IF TG_TABLE_NAME = 'visit_jobs' THEN
        IF NEW.starts_at < v_visit.visit_datetime OR NEW.ends_at > v_visit.planned_end_at THEN
            RAISE EXCEPTION 'Работа должна помещаться в интервал визита';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER visit_jobs_guard BEFORE INSERT OR UPDATE OR DELETE ON visit_jobs
FOR EACH ROW EXECUTE FUNCTION guard_visit_draft();
CREATE TRIGGER visit_parts_guard BEFORE INSERT OR UPDATE OR DELETE ON visit_requested_parts
FOR EACH ROW EXECUTE FUNCTION guard_visit_draft();

CREATE FUNCTION handle_visit() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'scheduled' THEN
            RAISE EXCEPTION 'Новый визит должен быть запланирован';
        END IF;
        PERFORM validate_vehicle_at_center(NEW.client_id, NEW.vehicle_id, NEW.service_center_id);
        RETURN NEW;
    END IF;

    IF (NEW.client_id, NEW.vehicle_id, NEW.service_id, NEW.service_center_id,
        NEW.visit_datetime, NEW.planned_end_at) IS DISTINCT FROM
       (OLD.client_id, OLD.vehicle_id, OLD.service_id, OLD.service_center_id,
        OLD.visit_datetime, OLD.planned_end_at) THEN
        IF OLD.status <> 'scheduled' OR NEW.status <> 'scheduled' THEN
            RAISE EXCEPTION 'Для переноса подтвердённой записи отмените её и создайте новую';
        END IF;
        PERFORM validate_vehicle_at_center(NEW.client_id, NEW.vehicle_id, NEW.service_center_id);
        IF EXISTS (
            SELECT 1 FROM visit_jobs j WHERE j.visit_id = NEW.id
              AND (j.starts_at < NEW.visit_datetime OR j.ends_at > NEW.planned_end_at)
        ) THEN
            RAISE EXCEPTION 'Измените интервалы работ перед сужением интервала визита';
        END IF;
    END IF;
    IF NEW.status = OLD.status THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'scheduled' AND NEW.status = 'confirmed' THEN
        PERFORM lock_service_center(NEW.service_center_id);
        PERFORM validate_vehicle_at_center(NEW.client_id, NEW.vehicle_id, NEW.service_center_id);

        IF NOT EXISTS (
            SELECT 1 FROM visit_jobs j WHERE j.visit_id = NEW.id
              AND j.service_id = NEW.service_id AND j.starts_at = NEW.visit_datetime
        ) THEN
            RAISE EXCEPTION 'Нужна работа по основной услуге в начале визита';
        END IF;
    ELSIF OLD.status IN ('scheduled', 'confirmed') AND NEW.status = 'cancelled' THEN
        IF EXISTS (SELECT 1 FROM work_orders WHERE visit_id = OLD.id) THEN
            RAISE EXCEPTION 'Визит с созданным заказом отменить нельзя';
        END IF;
        PERFORM lock_service_center(NEW.service_center_id);
    ELSIF OLD.status = 'confirmed' AND NEW.status = 'completed' THEN
        IF NOT EXISTS (
            SELECT 1 FROM work_orders WHERE visit_id = OLD.id AND status IN ('ready', 'issued')
        ) THEN
            RAISE EXCEPTION 'Для завершения визита требуется готовый заказ';
        END IF;
    ELSE
        RAISE EXCEPTION 'Недопустимый статус визита: % → %', OLD.status, NEW.status;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER client_visits_guard BEFORE INSERT OR UPDATE ON client_visits
FOR EACH ROW EXECUTE FUNCTION handle_visit();

-- Брони создаются только после подтверждения всех данных визита.
CREATE FUNCTION sync_visit_bookings() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_job visit_jobs%ROWTYPE;
    v_reason TEXT;
    v_master INTEGER;
    v_placement BIGINT;
    v_lift INTEGER;
BEGIN
    IF NEW.status = 'cancelled' THEN
        UPDATE resource_bookings SET cancelled_at = clock_timestamp()
        WHERE visit_id = NEW.id AND cancelled_at IS NULL;
    ELSIF NEW.status = 'confirmed' THEN
        -- Мастер может работать в разных филиалах в течение дня.
        -- Захватываем подходящих мастеров в общем порядке до проверки лимита.
        FOR v_master IN
            SELECT DISTINCT p.master_id
            FROM master_placements p
            JOIN visit_jobs j ON j.visit_id = NEW.id AND p.period @> j.period
            WHERE p.service_center_id = NEW.service_center_id
            ORDER BY p.master_id
        LOOP
            UPDATE masters SET scheduling_version = scheduling_version + 1 WHERE id = v_master;
        END LOOP;
        FOR v_job IN SELECT * FROM visit_jobs WHERE visit_id = NEW.id ORDER BY starts_at LOOP
            v_reason := slot_issue(NEW.service_center_id, v_job.service_id, v_job.period, NULL, NEW.id);
            IF v_reason IS NOT NULL THEN
                RAISE EXCEPTION 'Работа %: %', v_job.id, v_reason;
            END IF;
            SELECT e.master_id, e.placement_id INTO STRICT v_master, v_placement
            FROM eligible_masters(NEW.service_center_id, v_job.service_id, v_job.period, NULL, NEW.id) e
            ORDER BY e.master_id LIMIT 1;
            SELECT e.lift_id INTO STRICT v_lift
            FROM eligible_lifts(NEW.service_center_id, v_job.service_id, v_job.period) e
            ORDER BY e.lift_id LIMIT 1;
            INSERT INTO resource_bookings
                (job_id, visit_id, service_center_id, service_id, master_id, placement_id, lift_id,
                 starts_at, ends_at)
            VALUES (v_job.id, NEW.id, NEW.service_center_id, v_job.service_id, v_master,
                    v_placement, v_lift, v_job.starts_at, v_job.ends_at);
        END LOOP;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER client_visits_sync_bookings AFTER UPDATE OF status ON client_visits
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION sync_visit_bookings();

CREATE FUNCTION guard_resource_booking() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_status visit_status_enum;
    v_period TSTZRANGE;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Брони сохраняются в истории';
    END IF;
    SELECT status INTO STRICT v_status FROM client_visits
    WHERE id = NEW.visit_id AND service_center_id = NEW.service_center_id FOR UPDATE;
    IF TG_OP = 'UPDATE' THEN
        IF (NEW.job_id, NEW.visit_id, NEW.service_center_id, NEW.service_id, NEW.master_id,
            NEW.placement_id, NEW.lift_id, NEW.starts_at, NEW.ends_at) IS DISTINCT FROM
           (OLD.job_id, OLD.visit_id, OLD.service_center_id, OLD.service_id, OLD.master_id,
            OLD.placement_id, OLD.lift_id, OLD.starts_at, OLD.ends_at)
           OR v_status <> 'cancelled' OR OLD.cancelled_at IS NOT NULL OR NEW.cancelled_at IS NULL THEN
            RAISE EXCEPTION 'Существующую бронь можно только отменить вместе с визитом';
        END IF;
        RETURN NEW;
    END IF;

    IF v_status <> 'confirmed' OR NEW.cancelled_at IS NOT NULL OR NEW.starts_at >= NEW.ends_at THEN
        RAISE EXCEPTION 'Бронь создаётся для подтверждённого визита с корректным интервалом';
    END IF;
    v_period := tstzrange(NEW.starts_at, NEW.ends_at, '[)');
    IF NOT EXISTS (
        SELECT 1 FROM eligible_masters(NEW.service_center_id, NEW.service_id, v_period, NULL, NEW.visit_id) e
        WHERE e.master_id = NEW.master_id AND e.placement_id = NEW.placement_id
    ) OR NOT EXISTS (
        SELECT 1 FROM eligible_lifts(NEW.service_center_id, NEW.service_id, v_period) e
        WHERE e.lift_id IS NOT DISTINCT FROM NEW.lift_id
    ) THEN
        RAISE EXCEPTION 'Мастер или подъёмник недоступен для этой брони';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER resource_bookings_guard BEFORE INSERT OR UPDATE OR DELETE ON resource_bookings
FOR EACH ROW EXECUTE FUNCTION guard_resource_booking();

-- Справочник длительности: среднее фактически отработанное время одной работы.
CREATE VIEW service_durations AS
WITH measured AS (
    SELECT s.service_id, sum(EXTRACT(EPOCH FROM (t.ended_at - t.started_at))) AS elapsed_seconds
    FROM order_services s JOIN work_logs t ON t.order_service_id = s.id
    WHERE s.completed_at IS NOT NULL
    GROUP BY s.id
),
averages AS (
    SELECT service_id, avg(elapsed_seconds) AS seconds FROM measured GROUP BY service_id
)
SELECT s.id AS service_id,
       GREATEST(1, ceil(COALESCE(a.seconds, s.standard_hours * 3600)))::double precision
           * interval '1 second' AS expected_duration
FROM services s LEFT JOIN averages a ON a.service_id = s.id;

CREATE FUNCTION plan_visit(
    p_client BIGINT, p_vehicle BIGINT, p_center INTEGER, p_service INTEGER,
    p_start TIMESTAMPTZ, p_end TIMESTAMPTZ DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_duration INTERVAL;
    v_visit BIGINT;
BEGIN
    SELECT expected_duration INTO STRICT v_duration FROM service_durations WHERE service_id = p_service;
    INSERT INTO client_visits (client_id, vehicle_id, service_center_id, service_id, visit_datetime, planned_end_at)
    VALUES (p_client, p_vehicle, p_center, p_service, p_start, COALESCE(p_end, p_start + v_duration))
    RETURNING id INTO v_visit;
    INSERT INTO visit_jobs (visit_id, service_id, starts_at, ends_at)
    VALUES (v_visit, p_service, p_start, LEAST(p_start + v_duration, COALESCE(p_end, p_start + v_duration)));
    RETURN v_visit;
END;
$$;

-- Допуск заказа и резервирование склада.
CREATE FUNCTION admission_issue(p_visit BIGINT) RETURNS TEXT
LANGUAGE plpgsql STABLE SET search_path = erp, pg_catalog AS $$
DECLARE
    v_visit client_visits%ROWTYPE;
    v_job RECORD;
    v_reason TEXT;
    v_part TEXT;
BEGIN
    SELECT * INTO v_visit FROM client_visits WHERE id = p_visit;
    IF NOT FOUND OR v_visit.status <> 'confirmed' THEN
        RETURN 'Нужен подтверждённый визит';
    END IF;
    IF EXISTS (SELECT 1 FROM work_orders WHERE visit_id = p_visit) THEN
        RETURN 'Заказ для визита уже создан';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM visit_jobs WHERE visit_id = p_visit) THEN
        RETURN 'В визите отсутствуют работы';
    END IF;
    FOR v_job IN
        SELECT j.id, j.service_id, j.period, b.master_id, b.placement_id, b.lift_id
        FROM visit_jobs j
        LEFT JOIN resource_bookings b ON b.job_id = j.id AND b.cancelled_at IS NULL
        WHERE j.visit_id = p_visit ORDER BY j.starts_at
    LOOP
        IF v_job.master_id IS NULL THEN
            RETURN format('Работа %s: отсутствует бронь', v_job.id);
        END IF;
        v_reason := slot_issue(v_visit.service_center_id, v_job.service_id, v_job.period, v_job.id, p_visit);
        IF v_reason IS NOT NULL THEN
            RETURN format('Работа %s: %s', v_job.id, v_reason);
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM eligible_masters(v_visit.service_center_id, v_job.service_id, v_job.period,
                                          v_job.id, p_visit) e
            WHERE e.master_id = v_job.master_id AND e.placement_id = v_job.placement_id
        ) OR NOT EXISTS (
            SELECT 1 FROM eligible_lifts(v_visit.service_center_id, v_job.service_id, v_job.period, v_job.id) e
            WHERE e.lift_id IS NOT DISTINCT FROM v_job.lift_id
        ) THEN
            RETURN format('Работа %s: назначенный ресурс больше не подходит; требуется новая запись', v_job.id);
        END IF;
    END LOOP;

    SELECT p.name INTO v_part
    FROM visit_requested_parts r JOIN parts p ON p.id = r.part_id
    LEFT JOIN inventory i ON i.service_center_id = v_visit.service_center_id AND i.part_id = r.part_id
    WHERE r.visit_id = p_visit AND COALESCE(i.quantity - i.reserved_quantity, 0) < r.quantity
    ORDER BY r.part_id LIMIT 1;
    IF FOUND THEN
        RETURN format('Недостаточно свободного остатка: %s', v_part);
    END IF;
    RETURN NULL;
END;
$$;

CREATE PROCEDURE check_admission(
    p_center INTEGER, p_service INTEGER, p_start TIMESTAMPTZ, p_visit BIGINT DEFAULT NULL
)
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_duration INTERVAL;
    v_reason TEXT;
BEGIN
    IF p_visit IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM client_visits
            WHERE id = p_visit AND service_center_id = p_center
                AND service_id = p_service AND visit_datetime = p_start
        ) THEN
            v_reason := 'Филиал, услуга или время не совпадают с визитом';
        ELSE
            v_reason := admission_issue(p_visit);
        END IF;
    ELSIF p_start IS NULL
        OR NOT EXISTS (SELECT 1 FROM service_centers WHERE id = p_center)
        OR NOT EXISTS (SELECT 1 FROM services WHERE id = p_service) THEN
        v_reason := 'Укажите существующий филиал, услугу и время';
    ELSE
        SELECT expected_duration INTO STRICT v_duration FROM service_durations WHERE service_id = p_service;
        v_reason := slot_issue(p_center, p_service, tstzrange(p_start, p_start + v_duration, '[)'));
    END IF;
    IF v_reason IS NULL THEN
        RAISE NOTICE 'можно принять';
    ELSE
        RAISE NOTICE 'нельзя: %', v_reason;
    END IF;
END;
$$;

CREATE PROCEDURE receive_stock(p_center INTEGER, p_part BIGINT, p_quantity INTEGER)
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Количество для прихода должно быть положительным';
    END IF;
    INSERT INTO inventory AS i (service_center_id, part_id, quantity)
    VALUES (p_center, p_part, p_quantity)
    ON CONFLICT (service_center_id, part_id)
        DO UPDATE SET quantity = i.quantity + EXCLUDED.quantity;
    INSERT INTO inventory_movements (service_center_id, part_id, kind, quantity)
    VALUES (p_center, p_part, 'receive', p_quantity);
END;
$$;

CREATE FUNCTION guard_order_insert() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_visit client_visits%ROWTYPE;
    v_reason TEXT;
BEGIN
    IF NEW.status <> 'accepted' OR NEW.completed_at IS NOT NULL THEN
        RAISE EXCEPTION 'Новый заказ должен иметь статус «принят»';
    END IF;
    SELECT * INTO STRICT v_visit FROM client_visits WHERE id = NEW.visit_id FOR UPDATE;
    PERFORM lock_service_center(v_visit.service_center_id);
    PERFORM validate_vehicle_at_center(v_visit.client_id, v_visit.vehicle_id, v_visit.service_center_id);
    v_reason := admission_issue(NEW.visit_id);
    IF v_reason IS NOT NULL THEN
        RAISE EXCEPTION 'нельзя: %', v_reason;
    END IF;
    IF NEW.started_at < v_visit.visit_datetime OR NEW.started_at >= v_visit.planned_end_at
       OR NEW.started_at > clock_timestamp() THEN
        RAISE EXCEPTION 'нельзя: оформление должно происходить в интервале визита';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER work_orders_check_admission BEFORE INSERT ON work_orders
FOR EACH ROW EXECUTE FUNCTION guard_order_insert();

CREATE FUNCTION populate_order() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_center INTEGER;
    v_part RECORD;
BEGIN
    SELECT service_center_id INTO STRICT v_center FROM client_visits WHERE id = NEW.visit_id;

    INSERT INTO order_services
        (work_order_id, visit_id, job_id, master_id, service_id, price, standard_hours, is_routine_maintenance)
    SELECT NEW.id, NEW.visit_id, b.job_id, b.master_id, s.id, s.base_price, s.standard_hours,
           k.is_routine_maintenance
    FROM resource_bookings b JOIN services s ON s.id = b.service_id
    JOIN service_categories k ON k.id = s.category_id
    WHERE b.visit_id = NEW.visit_id AND b.cancelled_at IS NULL;

    INSERT INTO warranties (order_service_id, warranty_months, warranty_km)
    SELECT os.id, s.default_warranty_months, s.default_warranty_km
    FROM order_services os JOIN services s ON s.id = os.service_id
    WHERE os.work_order_id = NEW.id
      AND (s.default_warranty_months IS NOT NULL OR s.default_warranty_km IS NOT NULL);

    FOR v_part IN
        SELECT r.part_id, r.quantity, p.base_price, p.name
        FROM visit_requested_parts r JOIN parts p ON p.id = r.part_id
        WHERE r.visit_id = NEW.visit_id ORDER BY r.part_id
    LOOP
        UPDATE inventory SET reserved_quantity = reserved_quantity + v_part.quantity
        WHERE service_center_id = v_center AND part_id = v_part.part_id
          AND quantity - reserved_quantity >= v_part.quantity;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'нельзя: недостаточно свободного остатка: %', v_part.name;
        END IF;
        INSERT INTO order_stock_reservations (work_order_id, service_center_id, part_id, quantity, unit_price)
        VALUES (NEW.id, v_center, v_part.part_id, v_part.quantity, v_part.base_price);
        INSERT INTO inventory_movements (service_center_id, part_id, work_order_id, kind, quantity)
        VALUES (v_center, v_part.part_id, NEW.id, 'reserve', v_part.quantity);
    END LOOP;
    RETURN NEW;
END;
$$;

CREATE TRIGGER work_orders_populate AFTER INSERT ON work_orders
FOR EACH ROW EXECUTE FUNCTION populate_order();

-- Изменение версии защищает закрытие заказа от устаревшего снимка строк учёта.
CREATE FUNCTION touch_order(p_order BIGINT) RETURNS work_orders
LANGUAGE sql VOLATILE SET search_path = erp, pg_catalog AS $$
    UPDATE work_orders SET detail_version = detail_version + 1 WHERE id = p_order RETURNING *;
$$;

-- Дополнительная деталь, необходимость в которой обнаружилась в работе.
CREATE PROCEDURE reserve_extra_part(p_order BIGINT, p_part BIGINT, p_quantity INTEGER)
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_order work_orders%ROWTYPE;
    v_center INTEGER;
    v_price NUMERIC(12, 2);
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Количество для резерва должно быть положительным';
    END IF;
    SELECT * INTO STRICT v_order FROM touch_order(p_order);
    IF v_order.status IS NULL OR v_order.status NOT IN ('in_progress', 'waiting_parts') THEN
        RAISE EXCEPTION 'Резерв можно пополнить только у открытого заказа';
    END IF;
    SELECT service_center_id INTO STRICT v_center FROM client_visits WHERE id = v_order.visit_id;
    SELECT base_price INTO STRICT v_price FROM parts WHERE id = p_part;

    UPDATE inventory SET reserved_quantity = reserved_quantity + p_quantity
    WHERE service_center_id = v_center AND part_id = p_part
      AND quantity - reserved_quantity >= p_quantity;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Недостаточно свободного остатка для дополнительного резерва';
    END IF;
    INSERT INTO order_stock_reservations AS r (work_order_id, service_center_id, part_id, quantity, unit_price)
    VALUES (p_order, v_center, p_part, p_quantity, v_price)
    ON CONFLICT (work_order_id, part_id) DO UPDATE SET quantity = r.quantity + EXCLUDED.quantity;
    INSERT INTO inventory_movements (service_center_id, part_id, work_order_id, kind, quantity)
    VALUES (v_center, p_part, p_order, 'reserve', p_quantity);
END;
$$;

CREATE FUNCTION guard_order_parts() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_status work_order_status_enum;
    v_reservation order_stock_reservations%ROWTYPE;
BEGIN
    IF TG_OP = 'UPDATE' AND (NEW.work_order_id, NEW.part_id) <> (OLD.work_order_id, OLD.part_id) THEN
        RAISE EXCEPTION 'Ключ строки расхода менять нельзя';
    END IF;
    SELECT o.status INTO STRICT v_status
    FROM touch_order(CASE WHEN TG_OP = 'DELETE' THEN OLD.work_order_id ELSE NEW.work_order_id END) o;
    IF v_status NOT IN ('in_progress', 'waiting_parts') THEN
        RAISE EXCEPTION 'Расход запчастей можно менять только у заказа в работе или в ожидании запчастей';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    SELECT * INTO STRICT v_reservation FROM order_stock_reservations
    WHERE work_order_id = NEW.work_order_id AND part_id = NEW.part_id;
    IF NEW.quantity > v_reservation.quantity THEN
        RAISE EXCEPTION 'Расход превышает резерв детали';
    END IF;
    NEW.unit_price := v_reservation.unit_price;
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_parts_guard BEFORE INSERT OR UPDATE OR DELETE ON order_parts
FOR EACH ROW EXECUTE FUNCTION guard_order_parts();

-- Фактическое время и закрытие работ. Блокировка родительского заказа
-- согласует табель, гарантию, закрытие работы и смену статуса.
CREATE FUNCTION guard_work_detail() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_work BIGINT;
    v_order_id BIGINT;
    v_order work_orders%ROWTYPE;
    v_done TIMESTAMPTZ;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.order_service_id <> OLD.order_service_id THEN
        RAISE EXCEPTION 'Детали нельзя переносить между работами';
    END IF;
    v_work := CASE WHEN TG_OP = 'DELETE' THEN OLD.order_service_id ELSE NEW.order_service_id END;
    SELECT work_order_id INTO STRICT v_order_id FROM order_services WHERE id = v_work;
    SELECT * INTO STRICT v_order FROM touch_order(v_order_id);
    SELECT completed_at INTO STRICT v_done FROM order_services WHERE id = v_work;

    IF v_order.status IN ('ready', 'issued') OR v_done IS NOT NULL THEN
        IF TG_TABLE_NAME = 'warranties' AND TG_OP = 'UPDATE' THEN
            IF (NEW.warranty_months, NEW.warranty_km)
                    IS NOT DISTINCT FROM (OLD.warranty_months, OLD.warranty_km)
                AND OLD.voided_at IS NULL AND NEW.voided_at IS NOT NULL THEN
                RETURN NEW;
            END IF;
        END IF;
        RAISE EXCEPTION 'История завершённой работы защищена от изменений';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    IF TG_TABLE_NAME = 'work_logs' THEN
        IF v_order.status NOT IN ('in_progress', 'waiting_parts')
            OR NEW.started_at < v_order.started_at OR NEW.ended_at > clock_timestamp() THEN
            RAISE EXCEPTION 'Фактические часы указываются после начала заказа и до текущего момента';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER work_logs_guard BEFORE INSERT OR UPDATE OR DELETE ON work_logs
FOR EACH ROW EXECUTE FUNCTION guard_work_detail();
CREATE TRIGGER warranties_guard BEFORE INSERT OR UPDATE OR DELETE ON warranties
FOR EACH ROW EXECUTE FUNCTION guard_work_detail();

CREATE FUNCTION guard_order_service() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_order work_orders%ROWTYPE;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Работы сформированного заказа нельзя удалять';
    END IF;
    IF TG_OP = 'INSERT' THEN
        IF NEW.completed_at IS NOT NULL OR NOT EXISTS (
            SELECT 1 FROM work_orders o
            JOIN resource_bookings b ON b.visit_id = o.visit_id AND b.job_id = NEW.job_id
            JOIN services s ON s.id = b.service_id
            JOIN service_categories k ON k.id = s.category_id
            WHERE o.id = NEW.work_order_id AND o.status = 'accepted' AND b.cancelled_at IS NULL
              AND (NEW.price, NEW.standard_hours, NEW.is_routine_maintenance)
                  = (s.base_price, s.standard_hours, k.is_routine_maintenance)
        ) THEN
            RAISE EXCEPTION 'Работы создаются из подтверждённых броней при создании заказа';
        END IF;
        RETURN NEW;
    END IF;
    SELECT * INTO STRICT v_order FROM touch_order(OLD.work_order_id);
    IF (NEW.id, NEW.work_order_id, NEW.visit_id, NEW.job_id, NEW.service_id, NEW.master_id,
        NEW.price, NEW.standard_hours, NEW.is_routine_maintenance) IS DISTINCT FROM
       (OLD.id, OLD.work_order_id, OLD.visit_id, OLD.job_id, OLD.service_id, OLD.master_id,
        OLD.price, OLD.standard_hours, OLD.is_routine_maintenance) THEN
        RAISE EXCEPTION 'Снимок состава и цены работы неизменяем';
    END IF;
    IF OLD.completed_at IS NOT NULL OR v_order.status NOT IN ('in_progress', 'waiting_parts') THEN
        RAISE EXCEPTION 'Завершить можно только незавершённую работу открытого заказа';
    END IF;
    IF NEW.completed_at IS NULL OR NEW.completed_at < v_order.started_at OR NEW.completed_at > clock_timestamp()
        OR NEW.mileage_at_completion IS NULL OR NEW.mileage_at_completion < v_order.mileage_at_acceptance
        OR NOT EXISTS (SELECT 1 FROM work_logs WHERE order_service_id = OLD.id)
        OR EXISTS (SELECT 1 FROM work_logs WHERE order_service_id = OLD.id AND ended_at > NEW.completed_at)
        OR NOT EXISTS (SELECT 1 FROM warranties WHERE order_service_id = OLD.id) THEN
        RAISE EXCEPTION 'Нужны корректные дата и пробег завершения, фактическое время и гарантия';
    END IF;
    UPDATE vehicles SET mileage = GREATEST(mileage, NEW.mileage_at_completion)
    WHERE id = (SELECT vehicle_id FROM client_visits WHERE id = OLD.visit_id);
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_services_guard BEFORE INSERT OR UPDATE OR DELETE ON order_services
FOR EACH ROW EXECUTE FUNCTION guard_order_service();

CREATE FUNCTION guard_order_status() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Заказ-наряды сохраняются в истории и не удаляются';
    END IF;
    IF (NEW.id, NEW.visit_id, NEW.started_at, NEW.mileage_at_acceptance)
        IS DISTINCT FROM (OLD.id, OLD.visit_id, OLD.started_at, OLD.mileage_at_acceptance) THEN
        RAISE EXCEPTION 'Основные реквизиты заказа неизменяемы';
    END IF;
    IF NEW.status = OLD.status THEN
        IF NEW.completed_at IS DISTINCT FROM OLD.completed_at THEN
            RAISE EXCEPTION 'Дата закрытия устанавливается при переходе в «готов»';
        END IF;
        RETURN NEW;
    END IF;

    IF OLD.status = 'in_progress' AND NEW.status = 'ready' THEN
        IF NOT EXISTS (SELECT 1 FROM order_services WHERE work_order_id = OLD.id) OR EXISTS (
            SELECT 1 FROM order_services WHERE work_order_id = OLD.id AND completed_at IS NULL
        ) THEN
            RAISE EXCEPTION 'Сначала завершите все работы с гарантией';
        END IF;
        SELECT max(completed_at) INTO NEW.completed_at FROM order_services WHERE work_order_id = OLD.id;
    ELSIF (OLD.status = 'accepted' AND NEW.status = 'in_progress')
        OR (OLD.status = 'in_progress' AND NEW.status = 'waiting_parts')
        OR (OLD.status = 'waiting_parts' AND NEW.status = 'in_progress')
        OR (OLD.status = 'ready' AND NEW.status = 'issued') THEN
        NEW.completed_at := OLD.completed_at;
    ELSE
        RAISE EXCEPTION 'Недопустимый статус заказа: % → %', OLD.status, NEW.status;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER work_orders_status_guard BEFORE UPDATE OR DELETE ON work_orders
FOR EACH ROW EXECUTE FUNCTION guard_order_status();

CREATE FUNCTION settle_ready_order() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
DECLARE
    v_part RECORD;
BEGIN
    UPDATE client_visits SET status = 'completed' WHERE id = NEW.visit_id;
    FOR v_part IN
        SELECT r.service_center_id, r.part_id, r.quantity AS reserved, COALESCE(p.quantity, 0) AS used
        FROM order_stock_reservations r
        LEFT JOIN order_parts p ON p.work_order_id = r.work_order_id AND p.part_id = r.part_id
        WHERE r.work_order_id = NEW.id AND r.settled_at IS NULL ORDER BY r.part_id
    LOOP
        UPDATE inventory SET quantity = quantity - v_part.used,
            reserved_quantity = reserved_quantity - v_part.reserved
        WHERE service_center_id = v_part.service_center_id AND part_id = v_part.part_id;
        IF v_part.used > 0 THEN
            INSERT INTO inventory_movements (service_center_id, part_id, work_order_id, kind, quantity)
            VALUES (v_part.service_center_id, v_part.part_id, NEW.id, 'consume', v_part.used);
        END IF;
        IF v_part.reserved > v_part.used THEN
            INSERT INTO inventory_movements (service_center_id, part_id, work_order_id, kind, quantity)
            VALUES (v_part.service_center_id, v_part.part_id, NEW.id, 'release', v_part.reserved - v_part.used);
        END IF;
    END LOOP;
    UPDATE order_stock_reservations SET settled_at = NEW.completed_at WHERE work_order_id = NEW.id;
    RETURN NEW;
END;
$$;

CREATE TRIGGER work_orders_on_ready AFTER UPDATE OF status ON work_orders
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'ready')
EXECUTE FUNCTION settle_ready_order();

CREATE FUNCTION validate_rating() RETURNS trigger
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM work_orders o JOIN client_visits v ON v.id = o.visit_id
        WHERE o.id = NEW.work_order_id AND v.client_id = NEW.client_id AND o.status = 'issued'
          AND NEW.created_at >= o.completed_at AND NEW.created_at <= clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'Оценку за выданный заказ оставляет клиент этого визита';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER ratings_guard BEFORE INSERT OR UPDATE ON ratings
FOR EACH ROW EXECUTE FUNCTION validate_rating();

-- Четыре выборки из задания.
CREATE VIEW work_order_totals AS
WITH labor AS (
    SELECT work_order_id, sum(price) AS total FROM order_services GROUP BY work_order_id
),
materials AS (
    SELECT work_order_id, sum(quantity * unit_price) AS total FROM order_parts GROUP BY work_order_id
)
SELECT o.id AS work_order_id, COALESCE(l.total, 0) + COALESCE(m.total, 0) AS total_cost
FROM work_orders o
LEFT JOIN labor l ON l.work_order_id = o.id
LEFT JOIN materials m ON m.work_order_id = o.id;

CREATE VIEW high_value_service_centers AS
SELECT c.id AS service_center_id, c.name, c.city, avg(t.total_cost) AS average_order_cost
FROM work_orders o
JOIN work_order_totals t ON t.work_order_id = o.id
JOIN client_visits v ON v.id = o.visit_id
JOIN service_centers c ON c.id = v.service_center_id
WHERE o.completed_at IS NOT NULL
GROUP BY c.id
HAVING avg(t.total_cost) > 50000;

CREATE VIEW top_rated_busy_masters AS
WITH completed AS (
    SELECT s.master_id, count(DISTINCT s.work_order_id) AS completed_orders
    FROM order_services s JOIN work_orders o ON o.id = s.work_order_id
    WHERE o.completed_at >= CURRENT_TIMESTAMP - interval '1 month'
      AND o.completed_at <= CURRENT_TIMESTAMP
    GROUP BY s.master_id
    HAVING count(DISTINCT s.work_order_id) > 30
),
scores AS (
    SELECT master_id, avg(rating) AS average_rating FROM ratings
    GROUP BY master_id HAVING avg(rating) > 4.7
),
skills AS (
    SELECT l.master_id, string_agg(s.name, ', ' ORDER BY s.name) AS specializations
    FROM master_specialization_links l JOIN work_specializations s ON s.id = l.specialization_id
    GROUP BY l.master_id
)
SELECT m.id AS master_id, m.full_name, skill.specializations, c.completed_orders, score.average_rating
FROM completed c
JOIN scores score ON score.master_id = c.master_id
JOIN masters m ON m.id = c.master_id
LEFT JOIN skills skill ON skill.master_id = c.master_id;

CREATE VIEW low_stock AS
SELECT p.id AS part_id, p.name AS part_name, c.id AS service_center_id, c.name AS service_center,
       i.quantity, i.reserved_quantity, i.quantity - i.reserved_quantity AS available_quantity,
       i.min_quantity
FROM inventory i JOIN parts p ON p.id = i.part_id JOIN service_centers c ON c.id = i.service_center_id
WHERE i.quantity < i.min_quantity;

CREATE VIEW overdue_vehicle_service AS
WITH last_service AS (
    SELECT v.vehicle_id, max(o.completed_at) AS last_service_at
    FROM work_orders o JOIN client_visits v ON v.id = o.visit_id
    WHERE o.completed_at IS NOT NULL GROUP BY v.vehicle_id
)
SELECT v.vin, b.name AS brand, m.name AS model, c.full_name AS owner_name, h.last_service_at
FROM vehicles v
JOIN car_models m ON m.id = v.car_model_id
JOIN brands b ON b.id = m.brand_id
JOIN clients c ON c.id = v.owner_id
LEFT JOIN last_service h ON h.vehicle_id = v.id
WHERE h.last_service_at IS NULL OR h.last_service_at < CURRENT_TIMESTAMP - interval '1 year';

-- Календарь по датам с нулевыми днями и сводка по дням недели.
CREATE VIEW service_center_daily_load AS
WITH dates AS (
    SELECT c.id, c.name, c.time_zone,
           (CURRENT_TIMESTAMP AT TIME ZONE c.time_zone)::date AS today
    FROM service_centers c
),
calendar AS (
    SELECT c.id, c.name, c.time_zone, c.today - d.days_back AS service_date
    FROM dates c
    CROSS JOIN LATERAL generate_series(0, c.today - (c.today - interval '1 month')::date) d(days_back)
)
SELECT c.id AS service_center_id, c.name AS service_center, c.service_date,
       EXTRACT(ISODOW FROM c.service_date)::integer AS iso_weekday,
       count(o.id) AS order_count
FROM calendar c
LEFT JOIN client_visits v ON v.service_center_id = c.id
LEFT JOIN work_orders o ON o.visit_id = v.id
    AND o.started_at >= (c.service_date::timestamp AT TIME ZONE c.time_zone)
    AND o.started_at < ((c.service_date + 1)::timestamp AT TIME ZONE c.time_zone)
    AND o.started_at <= CURRENT_TIMESTAMP
GROUP BY c.id, c.name, c.service_date;

CREATE VIEW service_center_weekday_load AS
SELECT service_center_id, service_center, iso_weekday, sum(order_count) AS order_count,
       avg(order_count) AS average_orders_per_day
FROM service_center_daily_load GROUP BY service_center_id, service_center, iso_weekday;

CREATE VIEW top_master_efficiency AS
WITH logged AS (
    SELECT order_service_id,
           sum(EXTRACT(EPOCH FROM (ended_at - started_at))) / 3600 AS worked_hours
    FROM work_logs GROUP BY order_service_id
),
coefficients AS (
    SELECT v.service_center_id, s.master_id, sum(s.standard_hours) AS standard_hours,
           sum(l.worked_hours) AS worked_hours, sum(s.standard_hours) / sum(l.worked_hours) AS efficiency
    FROM order_services s
    JOIN logged l ON l.order_service_id = s.id
    JOIN client_visits v ON v.id = s.visit_id
    WHERE s.completed_at IS NOT NULL
    GROUP BY v.service_center_id, s.master_id
),
ranked AS (
    SELECT f.*, dense_rank() OVER (PARTITION BY service_center_id ORDER BY efficiency DESC) AS position
    FROM coefficients f
)
SELECT c.id AS service_center_id, c.name AS service_center, m.id AS master_id, m.full_name,
       r.standard_hours, r.worked_hours, r.efficiency
FROM ranked r JOIN service_centers c ON c.id = r.service_center_id JOIN masters m ON m.id = r.master_id
WHERE r.position = 1;

-- «Оптимум» для пары филиал/услуга на 7 дней с шагом в 15 минут.
CREATE VIEW optimal_service_slots AS
WITH candidates AS (
    SELECT c.id AS service_center_id, c.name AS service_center, c.time_zone, d.service_id,
           slot.starts_at, slot.starts_at + d.expected_duration AS ends_at,
           tstzrange(slot.starts_at, slot.starts_at + d.expected_duration, '[)') AS period
    FROM service_centers c
    CROSS JOIN service_durations d
    CROSS JOIN LATERAL generate_series(
        date_bin(interval '15 minutes', CURRENT_TIMESTAMP, TIMESTAMPTZ '2000-01-01 00:00+00'),
        CURRENT_TIMESTAMP + interval '168 hours', interval '15 minutes'
    ) slot(starts_at)
    WHERE slot.starts_at >= CURRENT_TIMESTAMP
      AND slot.starts_at + d.expected_duration <= CURRENT_TIMESTAMP + interval '168 hours'
      AND EXISTS (SELECT 1 FROM master_placements m WHERE m.service_center_id = c.id)
),
feasible AS MATERIALIZED (
    SELECT c.* FROM candidates c
    WHERE EXISTS (SELECT 1 FROM eligible_masters(c.service_center_id, c.service_id, c.period))
      AND EXISTS (SELECT 1 FROM eligible_lifts(c.service_center_id, c.service_id, c.period))
),
ranked AS (
    SELECT f.*, h.average_overlap, planned.booked_visits,
           row_number() OVER (PARTITION BY f.service_center_id, f.service_id
                              ORDER BY h.average_overlap, planned.booked_visits, f.starts_at) AS position
    FROM feasible f
    CROSS JOIN LATERAL (
        SELECT avg(sample.order_count) AS average_overlap
        FROM (
            SELECT count(o.id) AS order_count
            FROM (
                SELECT t.starts_at
                FROM generate_series(1, 5) week(num)
                CROSS JOIN LATERAL (
                    SELECT ((f.starts_at AT TIME ZONE f.time_zone) - week.num * interval '1 week')
                           AT TIME ZONE f.time_zone AS starts_at
                ) t
                WHERE t.starts_at + (f.ends_at - f.starts_at) <= CURRENT_TIMESTAMP
                ORDER BY week.num
                LIMIT 4
            ) historical
            LEFT JOIN client_visits v ON v.service_center_id = f.service_center_id
            LEFT JOIN work_orders o ON o.visit_id = v.id
                AND o.started_at < historical.starts_at + (f.ends_at - f.starts_at)
                AND o.completed_at > historical.starts_at
            GROUP BY historical.starts_at
        ) sample
    ) h
    CROSS JOIN LATERAL (
        SELECT count(DISTINCT b.visit_id) AS booked_visits
        FROM resource_bookings b
        WHERE b.service_center_id = f.service_center_id AND b.cancelled_at IS NULL AND b.period && f.period
    ) planned
)
SELECT service_center_id, service_center, service_id, starts_at, ends_at,
       EXTRACT(ISODOW FROM starts_at AT TIME ZONE time_zone)::integer AS iso_weekday,
       (starts_at AT TIME ZONE time_zone)::time AS local_start_time, average_overlap, booked_visits
FROM ranked WHERE position = 1;

-- Напоминания сохраняются до доставки; NOTIFY будит внешний обработчик.
CREATE TABLE notification_outbox (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    kind TEXT NOT NULL CHECK (kind IN ('maintenance', 'warranty')),
    client_id BIGINT NOT NULL REFERENCES clients (id),
    vehicle_id BIGINT NOT NULL REFERENCES vehicles (id),
    source_work_id BIGINT NOT NULL REFERENCES order_services (id),
    queued_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    sent_at TIMESTAMPTZ,
    UNIQUE (kind, client_id, vehicle_id, source_work_id)
);

CREATE INDEX outbox_pending_idx ON notification_outbox (id) WHERE sent_at IS NULL;

CREATE PROCEDURE queue_service_reminders(
    IN p_as_of DATE DEFAULT CURRENT_DATE, INOUT queued JSONB DEFAULT '[]'::JSONB
)
LANGUAGE plpgsql SET search_path = erp, pg_catalog AS $$
BEGIN
    IF p_as_of IS NULL THEN
        RAISE EXCEPTION 'Укажите дату, на которую формируются напоминания';
    END IF;
    WITH completed AS (
        SELECT s.id, s.mileage_at_completion, v.vehicle_id,
               (s.completed_at AT TIME ZONE c.time_zone)::date AS completion_date,
               s.completed_at, s.is_routine_maintenance
        FROM order_services s
        JOIN client_visits v ON v.id = s.visit_id
        JOIN service_centers c ON c.id = v.service_center_id
        WHERE s.completed_at IS NOT NULL
    ),
    last_maintenance AS (
        SELECT DISTINCT ON (vehicle_id) id, vehicle_id, mileage_at_completion, completion_date
        FROM completed
        WHERE is_routine_maintenance AND completion_date <= p_as_of
        ORDER BY vehicle_id, completed_at DESC, id DESC
    ),
    warranty_due AS (
        SELECT c.vehicle_id, c.id, w.warranty_km, c.mileage_at_completion,
               (c.completion_date + make_interval(months => w.warranty_months))::date AS expiration_date
        FROM completed c JOIN warranties w ON w.order_service_id = c.id
        WHERE w.voided_at IS NULL AND w.warranty_months IS NOT NULL AND c.completion_date <= p_as_of
    ),
    due AS (
        SELECT 'maintenance' AS kind, v.owner_id AS client_id, v.id AS vehicle_id, m.id AS source_work_id
        FROM last_maintenance m JOIN vehicles v ON v.id = m.vehicle_id
        WHERE v.mileage - m.mileage_at_completion > 10000
           OR (m.completion_date + interval '6 months')::date < p_as_of
        UNION ALL
        SELECT 'warranty', v.owner_id, v.id, w.id
        FROM warranty_due w JOIN vehicles v ON v.id = w.vehicle_id
        WHERE w.expiration_date BETWEEN p_as_of AND p_as_of + 30
          AND (w.warranty_km IS NULL OR v.mileage - w.mileage_at_completion < w.warranty_km)
    ),
    inserted AS (
        INSERT INTO notification_outbox (kind, client_id, vehicle_id, source_work_id)
        SELECT kind, client_id, vehicle_id, source_work_id FROM due
        ORDER BY kind, client_id, vehicle_id, source_work_id
        ON CONFLICT (kind, client_id, vehicle_id, source_work_id) DO NOTHING
        RETURNING id, kind, client_id, vehicle_id
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'notification_id', i.id, 'kind', i.kind, 'client_id', c.id,
               'client', c.full_name, 'vehicle_id', v.id, 'vin', v.vin
           ) ORDER BY i.id), '[]'::JSONB)
    INTO queued
    FROM inserted i JOIN clients c ON c.id = i.client_id JOIN vehicles v ON v.id = i.vehicle_id;
    IF jsonb_array_length(queued) > 0 THEN
        PERFORM pg_notify('autoservice_reminders', jsonb_array_length(queued)::text);
    END IF;
END;
$$;

COMMIT;
