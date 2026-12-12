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