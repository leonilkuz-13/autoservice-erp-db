-- BEGIN;
-- CALL erp.get_maintenance_reminders('maintenance_reminders');
-- FETCH ALL FROM maintenance_reminders;
-- COMMIT;
CREATE OR REPLACE PROCEDURE erp.get_maintenance_reminders(INOUT reminder_cursor REFCURSOR)
LANGUAGE plpgsql
AS $procedure$
BEGIN
    OPEN reminder_cursor FOR
    WITH
        completed_services AS (
            SELECT
                cv.vehicle_id,
                os.id AS order_service_id,
                os.service_id,
                COALESCE(os.completed_at, wo.completed_at) AS completed_at,
                wo.mileage_at_acceptance
            FROM erp.order_services os
                JOIN erp.work_orders wo ON wo.id = os.work_order_id
                JOIN erp.client_visits cv ON cv.id = wo.visit_id
        ),
        last_maintenance AS (
            SELECT DISTINCT ON (cs.vehicle_id)
                cs.vehicle_id,
                cs.order_service_id,
                s.name AS service_name,
                cs.completed_at,
                v.mileage - cs.mileage_at_acceptance AS mileage_since_maintenance_km,
                v.mileage - cs.mileage_at_acceptance > 10000 AS mileage_limit_exceeded,
                cs.completed_at + INTERVAL '6 months' < CURRENT_TIMESTAMP AS time_limit_exceeded
            FROM completed_services cs
                JOIN erp.services s ON s.id = cs.service_id
                JOIN erp.service_categories sc ON sc.id = s.category_id
                JOIN erp.vehicles v ON v.id = cs.vehicle_id
            WHERE sc.name = 'Плановое ТО'
                AND cs.completed_at <= CURRENT_TIMESTAMP
            ORDER BY cs.vehicle_id, cs.completed_at DESC, cs.order_service_id DESC
        ),
        warranty_dates AS (
            SELECT
                cs.vehicle_id,
                cs.order_service_id,
                s.name AS service_name,
                cs.completed_at,
                cs.completed_at + MAKE_INTERVAL(months => w.warranty_months) AS expires_at
            FROM completed_services cs
                JOIN erp.warranties w ON w.order_service_id = cs.order_service_id
                JOIN erp.vehicles v ON v.id = cs.vehicle_id
                JOIN erp.services s ON s.id = cs.service_id
            WHERE w.voided_at IS NULL
                AND w.warranty_months IS NOT NULL
                AND cs.completed_at <= CURRENT_TIMESTAMP
                AND (w.warranty_km IS NULL OR v.mileage - cs.mileage_at_acceptance < w.warranty_km)
        ),
        reminders AS (
            SELECT
                lm.vehicle_id,
                lm.order_service_id,
                'maintenance_due' AS reminder_type,
                lm.service_name,
                lm.completed_at AS service_completed_at,
                lm.mileage_since_maintenance_km,
                lm.mileage_limit_exceeded,
                lm.time_limit_exceeded,
                NULL::TIMESTAMPTZ AS warranty_expires_at
            FROM last_maintenance lm
            WHERE lm.mileage_limit_exceeded OR lm.time_limit_exceeded

            UNION ALL

            SELECT
                wd.vehicle_id,
                wd.order_service_id,
                'warranty_expiring',
                wd.service_name,
                wd.completed_at,
                NULL,
                NULL,
                NULL,
                wd.expires_at
            FROM warranty_dates wd
            WHERE wd.expires_at > CURRENT_TIMESTAMP
                AND wd.expires_at <= CURRENT_TIMESTAMP + INTERVAL '30 days'
        )
    SELECT
        c.id AS client_id,
        c.full_name AS client_name,
        c.phone,
        c.email,
        v.id AS vehicle_id,
        v.vin,
        r.reminder_type,
        r.order_service_id,
        r.service_name,
        r.service_completed_at,
        r.mileage_since_maintenance_km,
        r.mileage_limit_exceeded,
        r.time_limit_exceeded,
        r.warranty_expires_at
    FROM reminders r
        JOIN erp.vehicles v ON v.id = r.vehicle_id
        JOIN erp.clients c ON c.id = v.owner_id
    ORDER BY v.id, r.reminder_type, r.order_service_id;
END;
$procedure$;

BEGIN;

CALL erp.get_maintenance_reminders ('maintenance_reminders');

FETCH ALL FROM maintenance_reminders;

COMMIT;

-- ============================================================================
-- Проверка перед созданием заказа-наряда.
-- Необязательный p_work_order_id позволяет проверить список запчастей заказа.
-- ============================================================================

CREATE OR REPLACE FUNCTION erp.work_order_rejection_reasons(
    p_service_center_id INTEGER,
    p_service_id INTEGER,
    p_starts_at TIMESTAMPTZ,
    p_work_order_id BIGINT DEFAULT NULL
)
RETURNS TABLE (reason TEXT)
LANGUAGE plpgsql
STABLE
AS $function$
DECLARE
    v_requires_lift BOOLEAN;
    v_specialization_id SMALLINT;
    v_min_grade SMALLINT;
    v_standard_hours NUMERIC(6, 2);
    v_ends_at TIMESTAMPTZ;
    v_scheduled_master_count BIGINT;
    v_free_master_count BIGINT;
    v_accepting_master_count BIGINT;
BEGIN
    IF p_service_center_id IS NULL OR p_service_id IS NULL OR p_starts_at IS NULL THEN
        RETURN QUERY SELECT 'Не указаны сервисный центр, услуга или дата и время начала';
        RETURN;
    END IF;

    SELECT s.requires_lift, s.specialization_id, s.min_grade, s.standard_hours
    INTO v_requires_lift, v_specialization_id, v_min_grade, v_standard_hours
    FROM erp.services s
    WHERE s.id = p_service_id;

    IF NOT FOUND THEN
        RETURN QUERY SELECT format('Услуга с ID %s не найдена', p_service_id);
        RETURN;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM erp.service_centers sc WHERE sc.id = p_service_center_id) THEN
        RETURN QUERY SELECT format('Сервисный центр с ID %s не найден', p_service_center_id);
        RETURN;
    END IF;

    -- Плановый интервал округляется до 30 минут.
    v_ends_at := p_starts_at + make_interval(
        secs => (CEIL(v_standard_hours * 2) * 1800)::double precision
    );

    RETURN QUERY
    SELECT 'Нет свободного активного подъёмника подходящего типа на указанное время'
    WHERE v_requires_lift
        AND NOT EXISTS (
            SELECT 1
            FROM erp.lifts l
                JOIN erp.service_lift_types slt ON slt.lift_type_id = l.lift_type_id
            WHERE l.service_center_id = p_service_center_id
                AND l.is_active
                AND slt.service_id = p_service_id
                AND NOT EXISTS (
                    SELECT 1
                    FROM erp.resource_bookings rb
                    WHERE rb.lift_id = l.id
                        AND rb.status <> 'cancelled'
                        AND rb.planned_start < v_ends_at
                        AND rb.planned_end > p_starts_at
                )
        );

    -- Учитываются специализация и разряд, активность, смена, отсутствия,
    -- пересечения с другими бронированиями и дневной лимит в 8 заказов.
    WITH candidate_masters AS (
        SELECT m.id
        FROM erp.masters m
            JOIN erp.master_specialization_links msl ON msl.master_id = m.id
        WHERE m.service_center_id = p_service_center_id
            AND m.is_active
            AND msl.specialization_id = v_specialization_id
            AND msl.grade >= v_min_grade
            AND EXISTS (
                SELECT 1
                FROM erp.master_shifts ms
                WHERE ms.master_id = m.id
                    AND ms.starts_at <= p_starts_at
                    AND ms.ends_at >= v_ends_at
            )
            AND NOT EXISTS (
                SELECT 1
                FROM erp.master_absences ma
                WHERE ma.master_id = m.id
                    AND ma.starts_at < v_ends_at
                    AND COALESCE(ma.ends_at, 'infinity'::timestamptz) > p_starts_at
            )
    ), master_availability AS (
        SELECT
            cm.id,
            NOT EXISTS (
                SELECT 1
                FROM erp.resource_bookings rb
                WHERE rb.master_id = cm.id
                    AND rb.status <> 'cancelled'
                    AND rb.planned_start < v_ends_at
                    AND rb.planned_end > p_starts_at
            ) AS time_is_free,
            (
                SELECT COUNT(DISTINCT daily.visit_id)
                FROM erp.resource_bookings daily
                WHERE daily.master_id = cm.id
                    AND daily.status <> 'cancelled'
                    AND daily.planned_start >= date_trunc('day', p_starts_at)
                    AND daily.planned_start < date_trunc('day', p_starts_at) + INTERVAL '1 day'
            ) < 8 AS below_daily_limit
        FROM candidate_masters cm
    )
    SELECT
        COUNT(*),
        COUNT(*) FILTER (WHERE ma.time_is_free),
        COUNT(*) FILTER (WHERE ma.time_is_free AND ma.below_daily_limit)
    INTO v_scheduled_master_count, v_free_master_count, v_accepting_master_count
    FROM master_availability ma;

    IF v_scheduled_master_count = 0 THEN
        RETURN QUERY SELECT 'Нет мастеров нужной специализации и разряда в смене на указанное время';
    ELSIF v_free_master_count = 0 THEN
        RETURN QUERY SELECT 'Все доступные мастера нужной специализации заняты на указанное время';
    ELSIF v_accepting_master_count = 0 THEN
        RETURN QUERY SELECT 'Нет свободного мастера, у которого дневной лимит меньше 8 заказов';
    END IF;

    RETURN QUERY
    SELECT format(
        'Недостаточно запчасти «%s»: требуется %s, доступно %s',
        p.name,
        op.quantity,
        COALESCE(i.quantity, 0)
    )
    FROM erp.order_parts op
        JOIN erp.parts p ON p.id = op.part_id
        LEFT JOIN erp.inventory i
            ON i.service_center_id = p_service_center_id
            AND i.part_id = op.part_id
    WHERE op.work_order_id = p_work_order_id
        AND COALESCE(i.quantity, 0) < op.quantity;
END;
$function$;

-- Пример: CALL erp.check_work_order_acceptance(1, 1, CURRENT_TIMESTAMP + INTERVAL '1 day');
CREATE OR REPLACE PROCEDURE erp.check_work_order_acceptance(
    p_service_center_id INTEGER,
    p_service_id INTEGER,
    p_starts_at TIMESTAMPTZ,
    p_work_order_id BIGINT DEFAULT NULL
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_reason TEXT;
    v_has_rejection BOOLEAN := FALSE;
BEGIN
    FOR v_reason IN
        SELECT r.reason
        FROM erp.work_order_rejection_reasons(
            p_service_center_id,
            p_service_id,
            p_starts_at,
            p_work_order_id
        ) r
    LOOP
        v_has_rejection := TRUE;
        RAISE NOTICE 'нельзя: %', v_reason;
    END LOOP;

    IF NOT v_has_rejection THEN
        RAISE NOTICE 'можно принять';
    END IF;
END;
$procedure$;

CREATE OR REPLACE FUNCTION erp.prevent_unavailable_work_order()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $function$
DECLARE
    v_reason TEXT;
BEGIN
    SELECT reasons.reason INTO v_reason
    FROM erp.client_visits cv
        CROSS JOIN LATERAL erp.work_order_rejection_reasons(
            cv.service_center_id,
            cv.service_id,
            cv.visit_datetime,
            NEW.id
        ) AS reasons
    WHERE cv.id = NEW.visit_id
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'нельзя: %', v_reason;
    END IF;

    RETURN NEW;
END;
$function$;

-- Отложенная проверка видит запчасти, добавленные после work_orders в той же
-- транзакции. При отказе весь заказ-наряд вместе с запчастями не фиксируется.
-- По умолчанию проверка выполняется в конце транзакции; её можно ускорить:
-- SET CONSTRAINTS erp.check_work_order_before_commit IMMEDIATE;
DROP TRIGGER IF EXISTS check_work_order_before_commit ON erp.work_orders;
CREATE CONSTRAINT TRIGGER check_work_order_before_commit
    AFTER INSERT ON erp.work_orders
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION erp.prevent_unavailable_work_order();