-- 1. Сервисы в которых средняя сумма заказ нарядя больше 50000
WITH
    service_totals AS (
        SELECT work_order_id, SUM(price) AS total
        FROM erp.order_services
        GROUP BY
            work_order_id
    ),
    part_totals AS (
        SELECT work_order_id, SUM(quantity * unit_price) AS total
        FROM erp.order_parts
        GROUP BY
            work_order_id
    ),
    order_totals AS (
        SELECT cv.service_center_id, COALESCE(st.total, 0) + COALESCE(pt.total, 0) AS total
        FROM
            erp.work_orders wo
            JOIN erp.client_visits cv ON cv.id = wo.visit_id
            LEFT JOIN service_totals st ON st.work_order_id = wo.id
            LEFT JOIN part_totals pt ON pt.work_order_id = wo.id
    )
SELECT sc.name, sc.city, ROUND(AVG(ot.total), 2) AS avg_order_price
FROM order_totals ot
    JOIN erp.service_centers sc ON sc.id = ot.service_center_id
GROUP BY
    sc.id,
    sc.name,
    sc.city
HAVING
    AVG(ot.total) > 50000;

-- 2. Мастера с более чем 30 завершёнными заказами за последний месяц и рейтингом выше 4.7.
WITH
    completed_orders AS (
        SELECT osm.master_id, COUNT(DISTINCT wo.id) AS completed_order_count
        FROM erp.work_orders wo
            JOIN erp.order_services os ON os.work_order_id = wo.id
            JOIN erp.order_service_masters osm ON osm.order_service_id = os.id
        WHERE
            wo.completed_at BETWEEN CURRENT_TIMESTAMP - INTERVAL '1 month' AND CURRENT_TIMESTAMP
        GROUP BY
            osm.master_id
        HAVING
            COUNT(DISTINCT wo.id) > 30
    ),
    high_rated_masters AS (
        SELECT master_id
        FROM erp.ratings
        GROUP BY
            master_id
        HAVING
            AVG(rating) > 4.7
    )
SELECT
    m.full_name AS master_name,
    STRING_AGG(
        ws.name,
        ', '
        ORDER BY ws.name
    ) AS specializations,
    co.completed_order_count
FROM
    completed_orders AS co
    JOIN high_rated_masters hrm ON hrm.master_id = co.master_id
    JOIN erp.masters m ON m.id = co.master_id
    LEFT JOIN erp.master_specialization_links msl ON msl.master_id = m.id
    LEFT JOIN erp.work_specializations ws ON ws.id = msl.specialization_id
GROUP BY
    m.id,
    m.full_name,
    co.completed_order_count
ORDER BY co.completed_order_count DESC, m.full_name;

-- 3. Запчасти с остатком ниже минимального по сервисным центрам.
SELECT
    p.name AS part_name,
    sc.name AS service_center_name,
    i.quantity
FROM erp.inventory i
    JOIN erp.parts p ON p.id = i.part_id
    JOIN erp.service_centers sc ON sc.id = i.service_center_id
WHERE
    i.quantity < i.min_quantity;

-- 4. Автомобили, которые в последний раз обслуживались более года назад.
WITH
    last_services AS (
        SELECT cv.vehicle_id, MAX(wo.completed_at) AS last_service_at
        FROM erp.client_visits cv
            JOIN erp.work_orders wo ON wo.visit_id = cv.id
        GROUP BY
            cv.vehicle_id
    )
SELECT v.vin, b.name AS brand, cm.name AS model, c.full_name AS owner_name
FROM
    erp.vehicles v
    JOIN last_services ls ON ls.vehicle_id = v.id
    JOIN erp.car_models cm ON cm.id = v.car_model_id
    JOIN erp.brands b ON b.id = cm.brand_id
    JOIN erp.clients c ON c.id = v.owner_id
WHERE
    ls.last_service_at < CURRENT_TIMESTAMP - INTERVAL '1 year';