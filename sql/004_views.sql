-- Представления по ТЗ. Все даты и время вычисляются в часовом поясе сеанса.
SET search_path TO erp, public;

-- 1. Загруженность сервисов: календарные дни за последний месяц, включая дни без заказов.
CREATE OR REPLACE VIEW service_center_daily_load AS
SELECT
    sc.id AS service_center_id,
    sc.name AS service_center_name,
    days.day_start::date AS work_date,
    EXTRACT(ISODOW FROM days.day_start)::smallint AS day_of_week,
    COUNT(wo.id) AS work_order_count
FROM service_centers sc
CROSS JOIN generate_series(
    date_trunc('day', CURRENT_TIMESTAMP - INTERVAL '1 month'),
    date_trunc('day', CURRENT_TIMESTAMP),
    INTERVAL '1 day'
) AS days(day_start)
LEFT JOIN client_visits cv ON cv.service_center_id = sc.id
LEFT JOIN work_orders wo
    ON wo.visit_id = cv.id
    AND wo.started_at >= days.day_start
    AND wo.started_at < days.day_start + INTERVAL '1 day'
GROUP BY sc.id, sc.name, days.day_start;

-- 2. Наиболее эффективные мастера каждого сервиса.
-- Нормо-часы берутся из снимка в order_services, фактические — из назначений мастеров.
-- DENSE_RANK сохраняет всех мастеров, если первое место делят несколько человек.
CREATE OR REPLACE VIEW service_center_master_efficiency AS
WITH master_totals AS (
    SELECT
        m.service_center_id,
        m.id AS master_id,
        m.full_name AS master_name,
        SUM(os.standard_hours) AS standard_hours,
        SUM(osm.actual_hours) AS actual_hours
    FROM masters m
        JOIN order_service_masters osm ON osm.master_id = m.id
        JOIN order_services os ON os.id = osm.order_service_id
        JOIN work_orders wo ON wo.id = os.work_order_id
    WHERE COALESCE(os.completed_at, wo.completed_at) <= CURRENT_TIMESTAMP
    GROUP BY m.service_center_id, m.id, m.full_name
), ranked AS (
    SELECT
        mt.*,
        ROUND(mt.standard_hours / mt.actual_hours, 4) AS efficiency_ratio,
        DENSE_RANK() OVER (
            PARTITION BY mt.service_center_id
            ORDER BY mt.standard_hours / mt.actual_hours DESC
        ) AS efficiency_rank
    FROM master_totals mt
)
SELECT
    r.service_center_id,
    sc.name AS service_center_name,
    r.master_id,
    r.master_name,
    r.standard_hours,
    r.actual_hours,
    r.efficiency_ratio
FROM ranked r
    JOIN service_centers sc ON sc.id = r.service_center_id
WHERE r.efficiency_rank = 1;

-- 3. Оптимальное время записи для каждой услуги каждого сервиса.
-- Допущения:
--   * рассматриваются почасовые начала приёма с 08:00 до 17:00 на 28 дней вперёд;
--   * длительность — средняя фактическая по завершённым бронированиям услуги,
--     а при отсутствии истории — её нормативная длительность, округлённая до 30 минут;
--   * загруженность — среднее число бронирований в тот же день недели и час за 90 дней;
--   * мастер должен иметь подходящую специализацию и разряд, смену на весь интервал,
--     не иметь отсутствия и пересекающихся бронирований, а также иметь менее 8 заказов в день;
--   * при необходимости должен быть свободен совместимый активный подъёмник;
--   * при равной исторической загруженности выбирается меньшая текущая загруженность,
--     затем — более ранняя дата.
CREATE OR REPLACE VIEW optimal_appointment_slots AS
WITH service_durations AS (
    SELECT
        s.id AS service_id,
        s.name AS service_name,
        s.specialization_id,
        s.min_grade,
        s.requires_lift,
        COALESCE(
            AVG(EXTRACT(EPOCH FROM rb.actual_end - rb.actual_start))
                FILTER (WHERE rb.status = 'completed'),
            s.standard_hours * 3600
        ) AS estimated_seconds
    FROM services s
        LEFT JOIN resource_bookings rb
            ON rb.service_id = s.id
            AND rb.actual_start IS NOT NULL
            AND rb.actual_end IS NOT NULL
    GROUP BY s.id, s.name, s.specialization_id, s.min_grade, s.requires_lift, s.standard_hours
), history_load AS (
    SELECT
        rb.service_center_id,
        EXTRACT(ISODOW FROM rb.planned_start)::smallint AS day_of_week,
        EXTRACT(HOUR FROM rb.planned_start)::smallint AS start_hour,
        COUNT(*)::numeric(10, 4) / 13 AS average_booking_count
    FROM resource_bookings rb
    WHERE rb.status <> 'cancelled'
        AND rb.planned_start >= CURRENT_TIMESTAMP - INTERVAL '90 days'
        AND rb.planned_start < CURRENT_TIMESTAMP
    GROUP BY
        rb.service_center_id,
        EXTRACT(ISODOW FROM rb.planned_start)::smallint,
        EXTRACT(HOUR FROM rb.planned_start)::smallint
), candidate_slots AS (
    SELECT
        sc.id AS service_center_id,
        sc.name AS service_center_name,
        sd.service_id,
        sd.service_name,
        sd.specialization_id,
        sd.min_grade,
        sd.requires_lift,
        candidates.slot_start,
        candidates.slot_start + make_interval(
            secs => (CEIL(sd.estimated_seconds / 1800) * 1800)::double precision
        ) AS slot_end,
        ROUND(sd.estimated_seconds / 3600, 2) AS estimated_hours
    FROM service_centers sc
    CROSS JOIN service_durations sd
    CROSS JOIN generate_series(1, 28) AS days(day_offset)
    CROSS JOIN generate_series(8, 17) AS hours(start_hour)
    CROSS JOIN LATERAL (
        SELECT
            date_trunc('day', CURRENT_TIMESTAMP)
            + make_interval(days => days.day_offset, hours => hours.start_hour)
    ) AS candidates(slot_start)
), available_slots AS (
    SELECT cs.*
    FROM candidate_slots cs
    WHERE EXISTS (
        SELECT 1
        FROM masters m
            JOIN master_specialization_links msl
                ON msl.master_id = m.id
                AND msl.specialization_id = cs.specialization_id
                AND msl.grade >= cs.min_grade
        WHERE m.service_center_id = cs.service_center_id
            AND m.is_active
            AND EXISTS (
                SELECT 1
                FROM master_shifts ms
                WHERE ms.master_id = m.id
                    AND ms.starts_at <= cs.slot_start
                    AND ms.ends_at >= cs.slot_end
            )
            AND NOT EXISTS (
                SELECT 1
                FROM master_absences ma
                WHERE ma.master_id = m.id
                    AND ma.starts_at < cs.slot_end
                    AND COALESCE(ma.ends_at, 'infinity'::timestamptz) > cs.slot_start
            )
            AND NOT EXISTS (
                SELECT 1
                FROM resource_bookings rb
                WHERE rb.master_id = m.id
                    AND rb.status <> 'cancelled'
                    AND rb.planned_start < cs.slot_end
                    AND rb.planned_end > cs.slot_start
            )
            AND (
                SELECT COUNT(DISTINCT daily.visit_id)
                FROM resource_bookings daily
                WHERE daily.master_id = m.id
                    AND daily.status <> 'cancelled'
                    AND daily.planned_start >= date_trunc('day', cs.slot_start)
                    AND daily.planned_start < date_trunc('day', cs.slot_start) + INTERVAL '1 day'
            ) < 8
    )
        AND (NOT cs.requires_lift OR EXISTS (
            SELECT 1
            FROM lifts l
                JOIN service_lift_types slt ON slt.lift_type_id = l.lift_type_id
            WHERE l.service_center_id = cs.service_center_id
                AND l.is_active
                AND slt.service_id = cs.service_id
                AND NOT EXISTS (
                    SELECT 1
                    FROM resource_bookings rb
                    WHERE rb.lift_id = l.id
                        AND rb.status <> 'cancelled'
                        AND rb.planned_start < cs.slot_end
                        AND rb.planned_end > cs.slot_start
                )
        ))
), scored_slots AS (
    SELECT
        available.*,
        COALESCE(hl.average_booking_count, 0) AS historical_load,
        (
            SELECT COUNT(*)
            FROM resource_bookings current
            WHERE current.service_center_id = available.service_center_id
                AND current.status <> 'cancelled'
                AND current.planned_start < available.slot_end
                AND current.planned_end > available.slot_start
        ) AS current_booking_count
    FROM available_slots available
    LEFT JOIN history_load hl
        ON hl.service_center_id = available.service_center_id
        AND hl.day_of_week = EXTRACT(ISODOW FROM available.slot_start)::smallint
        AND hl.start_hour = EXTRACT(HOUR FROM available.slot_start)::smallint
), ranked_slots AS (
    SELECT
        scored.*,
        ROW_NUMBER() OVER (
            PARTITION BY scored.service_center_id, scored.service_id
            ORDER BY scored.historical_load, scored.current_booking_count, scored.slot_start
        ) AS choice_rank
    FROM scored_slots scored
)
SELECT
    rs.service_center_id,
    rs.service_center_name,
    rs.service_id,
    rs.service_name,
    ws.name AS required_specialization,
    rs.slot_start::date AS appointment_date,
    EXTRACT(ISODOW FROM rs.slot_start)::smallint AS day_of_week,
    rs.slot_start::time AS appointment_time,
    rs.slot_end,
    rs.estimated_hours,
    rs.historical_load,
    rs.current_booking_count
FROM ranked_slots rs
    JOIN work_specializations ws ON ws.id = rs.specialization_id
WHERE rs.choice_rank = 1;
