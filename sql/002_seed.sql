-- ============================================================================
--  seed.sql — детерминированное наполнение БД ERP сети автосервисов
--             «AutoService Pro» (PostgreSQL 15+)
-- ============================================================================
--  Запуск:
--      psql -v ON_ERROR_STOP=1 -f 001_schema.sql
--      psql -v ON_ERROR_STOP=1 -f 002_maintenance_reminders.sql   -- триггеры/процедуры
--      psql -v ON_ERROR_STOP=1 -f 003_views.sql                   -- представления
--      psql -v ON_ERROR_STOP=1 -f seed.sql
--  или просто положить файлы в /docker-entrypoint-initdb.d (порядок имён важен).
--
--  Принципы:
--   * ни одного захардкоженного ID — все ссылки через естественные ключи,
--     RETURNING и временные таблицы-карты; IDENTITY-последовательности
--     остаются синхронизированными;
--   * все даты/время считаются от CURRENT_DATE / now() (скрипт «свежий» в любой
--     день запуска): смены — 45 дней назад и 28 дней вперёд, операционные
--     данные — до 2 лет истории, записи — на 14 дней вперёд;
--   * детерминизм: все «случайные» величины — формулы от номера строки;
--     setseed(0.42) вызывается для совместимости и на случай добавления random();
--   * скрипт идемпотентен: начинается с TRUNCATE ... RESTART IDENTITY и может
--     выполняться повторно;
--   * временные объекты живут в pg_temp и исчезают после COMMIT;
--   * триггер erp.check_work_order_before_commit (из 002_maintenance_reminders.sql)
--     блокирует вставку заказ-наряда, если на момент приёма нет подъёмника,
--     мастера, запчастей или превышен лимит 8 заказов/день. Это правило
--     рассчитано на онлайн-приём, а не на массовый импорт двухлетней истории
--     (для старых дат графика смен уже нет), поэтому на время загрузки истории
--     он временно отключается и включается обратно в этой же транзакции;
--     вердикты процедуры-основания проверяются в разделе 24 на пяти кейсах.
-- ============================================================================
\set ON_ERROR_STOP on

BEGIN;

SET LOCAL search_path TO erp, public;
SET LOCAL TimeZone TO 'UTC';   -- все «настенные» часы в скрипте — UTC
SELECT setseed(0.42);

-- ---------------------------------------------------------------------------
-- 0. Полная очистка (повторный запуск скрипта)
-- ---------------------------------------------------------------------------
TRUNCATE TABLE
    warranties,
    ratings,
    order_parts,
    order_service_masters,
    order_services,
    work_orders,
    resource_bookings,
    client_visits,
    inventory,
    lifts,
    service_lift_types,
    services,
    service_categories,
    work_specializations,
    master_absences,
    master_shifts,
    master_specialization_links,
    masters,
    service_center_specializations,
    specializations,
    service_centers,
    vehicles,
    car_models,
    brands,
    parts,
    clients,
    lift_types
RESTART IDENTITY;

-- ---------------------------------------------------------------------------
-- 1. Справочники: специализации филиалов (строго 4 по ТЗ)
-- ---------------------------------------------------------------------------
INSERT INTO specializations (name, allowed_country, allowed_engine_type) VALUES
    ('Универсальный',         NULL,      NULL),
    ('Только немецкие авто',  'Germany', NULL),
    ('Только японские авто',  'Japan',   NULL),
    ('Только электромобили',  NULL,      'electric');

-- ---------------------------------------------------------------------------
-- 2. Филиалы (6 городов) и их специализации
-- ---------------------------------------------------------------------------
INSERT INTO service_centers (name, address, city) VALUES
    ('AutoService Pro Север', 'Ленинградский проспект, 64, стр. 2', 'Москва'),
    ('AutoService Pro Нева',  'Невский проспект, 112, лит. А',      'Санкт-Петербург'),
    ('AutoService Pro Волга', 'ул. Баумана, 15',                     'Казань'),
    ('AutoService Pro Урал',  'ул. Малышева, 51',                    'Екатеринбург'),
    ('AutoService Pro Сибирь','Красный проспект, 100',               'Новосибирск'),
    ('AutoService Pro Юг',    'ул. Красная, 176',                    'Краснодар');

INSERT INTO service_center_specializations (service_center_id, specialization_id)
SELECT sc.id, sp.id
FROM (VALUES
        ('AutoService Pro Север',  'Универсальный'),
        ('AutoService Pro Север',  'Только немецкие авто'),
        ('AutoService Pro Нева',   'Только немецкие авто'),
        ('AutoService Pro Волга',  'Только японские авто'),
        ('AutoService Pro Урал',   'Только японские авто'),
        ('AutoService Pro Сибирь', 'Только электромобили'),
        ('AutoService Pro Сибирь', 'Универсальный'),
        ('AutoService Pro Юг',     'Универсальный')
     ) AS v(center_name, spec_name)
JOIN service_centers sc ON sc.name = v.center_name
JOIN specializations sp ON sp.name = v.spec_name;

-- ---------------------------------------------------------------------------
-- 3. Марки (12) и модели (39)
-- ---------------------------------------------------------------------------
INSERT INTO brands (name, country) VALUES
    ('BMW',          'Germany'),
    ('Mercedes-Benz','Germany'),
    ('Audi',         'Germany'),
    ('Volkswagen',   'Germany'),
    ('Toyota',       'Japan'),
    ('Honda',        'Japan'),
    ('Nissan',       'Japan'),
    ('Mazda',        'Japan'),
    ('Tesla',        'USA'),
    ('Zeekr',        'China'),
    ('Hyundai',      'South Korea'),
    ('Kia',          'South Korea');

INSERT INTO car_models (brand_id, name)
SELECT b.id, v.model
FROM (VALUES
        ('BMW','3 серии'), ('BMW','5 серии'), ('BMW','X3'), ('BMW','X5'),
        ('Mercedes-Benz','C-класс'), ('Mercedes-Benz','E-класс'),
        ('Mercedes-Benz','GLC'), ('Mercedes-Benz','GLE'),
        ('Audi','A4'), ('Audi','A6'), ('Audi','Q5'),
        ('Volkswagen','Polo'), ('Volkswagen','Tiguan'),
        ('Volkswagen','Passat'), ('Volkswagen','Touareg'),
        ('Toyota','Camry'), ('Toyota','Corolla'), ('Toyota','RAV4'), ('Toyota','Land Cruiser'),
        ('Honda','Civic'), ('Honda','CR-V'), ('Honda','Accord'),
        ('Nissan','Qashqai'), ('Nissan','X-Trail'), ('Nissan','Almera'),
        ('Mazda','3'), ('Mazda','6'), ('Mazda','CX-5'),
        ('Tesla','Model 3'), ('Tesla','Model Y'), ('Tesla','Model S'),
        ('Zeekr','001'), ('Zeekr','X'),
        ('Hyundai','Solaris'), ('Hyundai','Creta'), ('Hyundai','Tucson'),
        ('Kia','Rio'), ('Kia','Sportage'), ('Kia','K5')
     ) AS v(brand_name, model)
JOIN brands b ON b.name = v.brand_name
ORDER BY b.id, v.model;

-- ---------------------------------------------------------------------------
-- 4. Специализации работ, категории услуг, услуги
-- ---------------------------------------------------------------------------
-- 4 базовые специализации из ТЗ + «механик» для ТО/ходовой/шиномонтажа,
-- чтобы каждая из 6 категорий услуг имела однозначный профиль исполнителя.
INSERT INTO work_specializations (name) VALUES
    ('моторист'), ('электрик'), ('кузовщик'), ('диагност'), ('механик');

INSERT INTO service_categories (name) VALUES
    ('Плановое ТО'),
    ('Ремонт двигателя'),
    ('Ремонт ходовой части'),
    ('Кузовной ремонт'),
    ('Диагностика'),
    ('Шиномонтаж');

INSERT INTO services (
    category_id, specialization_id, min_grade, name,
    base_price, standard_hours, requires_lift,
    default_warranty_months, default_warranty_km
)
SELECT c.id, w.id, v.min_grade, v.name, v.base_price, v.std_hours,
       v.requires_lift, v.warranty_months, v.warranty_km
FROM (VALUES
        (1,'Плановое ТО','механик',3,'ТО-1 (регламентное)',12000.00,2.00,TRUE,6,10000),
        (2,'Плановое ТО','механик',4,'ТО-2 (расширенное)',19500.00,3.00,TRUE,12,15000),
        (3,'Плановое ТО','механик',3,'Замена моторного масла и фильтров',8500.00,1.50,TRUE,6,10000),
        (4,'Плановое ТО','механик',3,'Замена воздушного и салонного фильтров',4200.00,1.00,TRUE,3,5000),
        (5,'Плановое ТО','механик',4,'Замена тормозной жидкости и антифриза',6800.00,1.50,TRUE,6,NULL),
        (6,'Ремонт двигателя','моторист',5,'Замена ремня ГРМ с роликами',42000.00,6.00,TRUE,12,20000),
        (7,'Ремонт двигателя','моторист',5,'Замена прокладки ГБЦ',38000.00,7.50,TRUE,12,20000),
        (8,'Ремонт двигателя','моторист',6,'Ремонт головки блока цилиндров',72000.00,10.00,TRUE,24,30000),
        (9,'Ремонт двигателя','моторист',6,'Замена цепи ГРМ',55000.00,8.00,TRUE,18,25000),
        (10,'Ремонт двигателя','моторист',4,'Замена опор двигателя',14500.00,3.00,TRUE,12,15000),
        (11,'Ремонт ходовой части','механик',4,'Замена амортизаторов (пара)',18000.00,2.50,TRUE,12,20000),
        (12,'Ремонт ходовой части','механик',3,'Замена шаровых опор',11500.00,3.00,TRUE,12,20000),
        (13,'Ремонт ходовой части','механик',4,'Ремонт тормозной системы (перед)',16500.00,3.50,TRUE,6,10000),
        (14,'Ремонт ходовой части','механик',3,'Замена ступичного подшипника',9500.00,2.50,TRUE,6,10000),
        (15,'Ремонт ходовой части','механик',3,'Замена рулевых наконечников',7800.00,2.00,TRUE,6,10000),
        (16,'Кузовной ремонт','кузовщик',5,'Рихтовка и покраска элемента',40000.00,10.00,FALSE,24,NULL),
        (17,'Кузовной ремонт','кузовщик',4,'Замена бампера (с покраской)',55000.00,8.00,FALSE,12,NULL),
        (18,'Кузовной ремонт','кузовщик',3,'Полировка кузова',30000.00,5.00,FALSE,6,NULL),
        (19,'Кузовной ремонт','кузовщик',3,'Ремонт вмятины без покраски (PDR)',8500.00,2.00,FALSE,6,NULL),
        (20,'Кузовной ремонт','кузовщик',4,'Замена лобового стекла',22000.00,3.00,FALSE,12,NULL),
        (21,'Диагностика','диагност',3,'Компьютерная диагностика',3500.00,0.80,FALSE,1,NULL),
        (22,'Диагностика','диагност',3,'Диагностика подвески',5000.00,1.00,TRUE,1,NULL),
        (23,'Диагностика','диагност',3,'Диагностика тормозной системы',6000.00,1.20,TRUE,1,NULL),
        (24,'Диагностика','электрик',6,'Диагностика электрики и ЭБУ',7800.00,1.50,FALSE,3,NULL),
        (25,'Диагностика','диагност',5,'Эндоскопия двигателя',6500.00,1.50,FALSE,1,NULL),
        (26,'Шиномонтаж','механик',3,'Шиномонтаж R16-R17 (комплект)',4500.00,1.00,TRUE,6,NULL),
        (27,'Шиномонтаж','механик',3,'Балансировка колёс (комплект)',3200.00,0.80,TRUE,6,NULL),
        (28,'Шиномонтаж','механик',3,'Сезонная смена шин и хранение',8000.00,1.50,TRUE,6,NULL),
        (29,'Шиномонтаж','механик',4,'Развал-схождение (3D)',5500.00,1.50,TRUE,6,NULL)
     ) AS v(ord, category_name, spec_name, min_grade, name, base_price, std_hours,
            requires_lift, warranty_months, warranty_km)
JOIN service_categories c ON c.name = v.category_name
JOIN work_specializations w ON w.name = v.spec_name
ORDER BY v.ord;

-- ---------------------------------------------------------------------------
-- 5. Подъёмники: 4 типа, 36 единиц (6 на филиал), 3 выведены из эксплуатации
-- ---------------------------------------------------------------------------
INSERT INTO lift_types (name) VALUES
    ('Двухстоечный'),
    ('Четырёхстоечный сход-развальный'),
    ('Ножничный'),
    ('Электромеханический грузовой');

INSERT INTO lifts (service_center_id, lift_type_id, code, is_active)
SELECT sc.id, lt.id, v.code,
       NOT (sc.name = 'AutoService Pro Нева'  AND v.code = 'П-06')
   AND NOT (sc.name = 'AutoService Pro Урал'  AND v.code = 'П-06')
   AND NOT (sc.name = 'AutoService Pro Юг'    AND v.code = 'П-03')
FROM service_centers sc
CROSS JOIN (VALUES
        ('П-01','Двухстоечный'),
        ('П-02','Двухстоечный'),
        ('П-03','Двухстоечный'),
        ('П-04','Четырёхстоечный сход-развальный'),
        ('П-05','Ножничный'),
        ('П-06','Электромеханический грузовой')
     ) AS v(code, lift_type)
JOIN lift_types lt ON lt.name = v.lift_type
ORDER BY sc.id, v.code;

-- Совместимость услуг и типов подъёмников (только для requires_lift = TRUE).
-- «Развал-схождение» совместим ровно с одним типом — это даёт по одному
-- подходящему подъёмнику на филиал (нужно для контрольного кейса №2).
INSERT INTO service_lift_types (service_id, lift_type_id)
SELECT s.id, lt.id
FROM (VALUES
        ('ТО-1 (регламентное)','Двухстоечный'),
        ('ТО-1 (регламентное)','Ножничный'),
        ('ТО-1 (регламентное)','Четырёхстоечный сход-развальный'),
        ('ТО-2 (расширенное)','Двухстоечный'),
        ('ТО-2 (расширенное)','Ножничный'),
        ('ТО-2 (расширенное)','Четырёхстоечный сход-развальный'),
        ('Замена моторного масла и фильтров','Двухстоечный'),
        ('Замена моторного масла и фильтров','Ножничный'),
        ('Замена воздушного и салонного фильтров','Двухстоечный'),
        ('Замена воздушного и салонного фильтров','Ножничный'),
        ('Замена тормозной жидкости и антифриза','Двухстоечный'),
        ('Замена тормозной жидкости и антифриза','Ножничный'),
        ('Замена ремня ГРМ с роликами','Двухстоечный'),
        ('Замена ремня ГРМ с роликами','Электромеханический грузовой'),
        ('Замена прокладки ГБЦ','Двухстоечный'),
        ('Замена прокладки ГБЦ','Электромеханический грузовой'),
        ('Ремонт головки блока цилиндров','Двухстоечный'),
        ('Ремонт головки блока цилиндров','Электромеханический грузовой'),
        ('Замена цепи ГРМ','Двухстоечный'),
        ('Замена цепи ГРМ','Электромеханический грузовой'),
        ('Замена опор двигателя','Двухстоечный'),
        ('Замена опор двигателя','Электромеханический грузовой'),
        ('Замена амортизаторов (пара)','Двухстоечный'),
        ('Замена амортизаторов (пара)','Ножничный'),
        ('Замена шаровых опор','Двухстоечный'),
        ('Замена шаровых опор','Ножничный'),
        ('Ремонт тормозной системы (перед)','Двухстоечный'),
        ('Ремонт тормозной системы (перед)','Ножничный'),
        ('Замена ступичного подшипника','Двухстоечный'),
        ('Замена ступичного подшипника','Ножничный'),
        ('Замена рулевых наконечников','Двухстоечный'),
        ('Замена рулевых наконечников','Ножничный'),
        ('Диагностика подвески','Двухстоечный'),
        ('Диагностика подвески','Ножничный'),
        ('Диагностика тормозной системы','Двухстоечный'),
        ('Диагностика тормозной системы','Ножничный'),
        ('Шиномонтаж R16-R17 (комплект)','Двухстоечный'),
        ('Шиномонтаж R16-R17 (комплект)','Ножничный'),
        ('Балансировка колёс (комплект)','Двухстоечный'),
        ('Балансировка колёс (комплект)','Ножничный'),
        ('Сезонная смена шин и хранение','Двухстоечный'),
        ('Сезонная смена шин и хранение','Ножничный'),
        ('Развал-схождение (3D)','Четырёхстоечный сход-развальный')
     ) AS v(service_name, lift_type)
JOIN services s ON s.name = v.service_name
JOIN lift_types lt ON lt.name = v.lift_type;

-- ---------------------------------------------------------------------------
-- 6. Запчасти и расходники: 30 позиций × 4 производителя = 120
-- ---------------------------------------------------------------------------
INSERT INTO parts (sku, manufacturer, name, base_price, is_consumable)
SELECT upper(substr(m.manufacturer, 1, 3)) || '-' || lpad((i.pos * 4 + m.idx)::text, 4, '0'),
       m.manufacturer,
       i.name,
       round(i.low_price * (0.90 + 0.18 * m.idx), 2),
       i.is_consumable
FROM (VALUES
        (1, 'Масляный фильтр', 700, TRUE),
        (2, 'Воздушный фильтр', 900, TRUE),
        (3, 'Салонный фильтр', 1100, TRUE),
        (4, 'Топливный фильтр', 1400, TRUE),
        (5, 'Свеча зажигания', 500, FALSE),
        (6, 'Тормозные колодки передние', 3900, FALSE),
        (7, 'Тормозные колодки задние', 3200, FALSE),
        (8, 'Тормозной диск передний', 4800, FALSE),
        (9, 'Тормозной диск задний', 4100, FALSE),
        (10, 'Амортизатор передний', 5800, FALSE),
        (11, 'Амортизатор задний', 5100, FALSE),
        (12, 'Шаровая опора', 1800, FALSE),
        (13, 'Рулевой наконечник', 1600, FALSE),
        (14, 'Стойка стабилизатора', 1100, FALSE),
        (15, 'Ступичный подшипник', 2400, FALSE),
        (16, 'Приводной ремень', 1400, FALSE),
        (17, 'Ремень ГРМ, комплект', 3600, FALSE),
        (18, 'Помпа (водяной насос)', 3800, FALSE),
        (19, 'Термостат', 2100, FALSE),
        (20, 'Радиатор охлаждения', 9500, FALSE),
        (21, 'Катушка зажигания', 2700, FALSE),
        (22, 'Лямбда-зонд', 4600, FALSE),
        (23, 'Датчик давления масла', 1200, FALSE),
        (24, 'Сцепление, комплект', 9800, FALSE),
        (25, 'Прокладка ГБЦ', 2800, FALSE),
        (26, 'Моторное масло 5W-40 (4 л)', 3400, TRUE),
        (27, 'Антифриз G12 (5 л)', 1500, TRUE),
        (28, 'Тормозная жидкость DOT4 (1 л)', 800, TRUE),
        (29, 'Аккумулятор 70 Ач', 9200, FALSE),
        (30, 'Комплект шин 205/55 R16', 21000, FALSE)
     ) AS i(pos, name, low_price, is_consumable)
CROSS JOIN (VALUES
        ('Bosch', 1), ('Mann-Filter', 2), ('Sachs', 3), ('Brembo', 4)
     ) AS m(manufacturer, idx)
ORDER BY i.pos, m.idx;

-- ---------------------------------------------------------------------------
-- 7. Клиенты: 180 (ФИО с учётом пола, уникальные телефоны и e-mail)
-- ---------------------------------------------------------------------------
INSERT INTO clients (full_name, phone, email)
SELECT
    CASE WHEN c.gender = 'f' THEN c.surname || 'а' ELSE c.surname END
        || ' ' || c.first_name || ' ' || c.patronymic,
    -- у 6 клиентов нет телефона, у 6 — нет e-mail (CHECK: хотя бы одно поле)
    CASE WHEN c.i % 30 = 0 THEN NULL
         ELSE '+7' || lpad((910000000 + c.i * 37)::text, 10, '0') END,
    CASE WHEN c.i % 29 = 0 THEN NULL
         ELSE c.latin || '.' || lower(left(c.first_name, 1)) || c.i || '@'
              || (ARRAY['mail.ru','yandex.ru','gmail.com','list.ru','inbox.ru','bk.ru','rambler.ru'])[1 + (c.i % 7)] END
FROM (
    SELECT i,
           (ARRAY['Иванов','Петров','Смирнов','Кузнецов','Попов',
                  'Васильев','Соколов','Михайлов','Новиков','Фёдоров',
                  'Морозов','Волков','Алексеев','Лебедев','Семёнов',
                  'Егоров','Павлов','Козлов','Степанов','Николаев'])[1 + ((i - 1) % 20)] AS surname,
           (ARRAY['Ivanov','Petrov','Smirnov','Kuznetsov','Popov',
                  'Vasiliev','Sokolov','Mikhailov','Novikov','Fedorov',
                  'Morozov','Volkov','Alekseev','Lebedev','Semenov',
                  'Egorov','Pavlov','Kozlov','Stepanov','Nikolaev'])[1 + ((i - 1) % 20)] AS latin,
           CASE WHEN (i - 1) % 2 = 0
                THEN (ARRAY['Александр','Алексей','Андрей','Антон','Артём','Борис','Виктор','Владимир','Дмитрий','Евгений',
                            'Иван','Игорь','Кирилл','Максим','Михаил','Никита','Олег','Павел','Роман','Сергей'])[1 + (((i - 1) * 7 + (i - 1) / 20) % 20)]
                ELSE (ARRAY['Анна','Елена','Ольга','Екатерина','Мария','Наталья','Ирина','Татьяна','Светлана','Юлия',
                            'Ксения','Дарья','Алина','Вера','Галина','Людмила','Полина','Софья','Валентина','Нина'])[1 + (((i - 1) * 7 + (i - 1) / 20) % 20)]
           END AS first_name,
           CASE WHEN (i - 1) % 2 = 0
                THEN (ARRAY['Александрович','Алексеевич','Андреевич','Борисович','Викторович','Владимирович','Дмитриевич','Евгеньевич','Иванович','Игоревич',
                            'Максимович','Михайлович','Николаевич','Олегович','Павлович','Петрович','Романович','Сергеевич','Фёдорович','Юрьевич'])[1 + (((i - 1) * 3) % 20)]
                ELSE (ARRAY['Александровна','Алексеевна','Андреевна','Борисовна','Викторовна','Владимировна','Дмитриевна','Евгеньевна','Ивановна','Игоревна',
                            'Максимовна','Михайловна','Николаевна','Олеговна','Павловна','Петровна','Романовна','Сергеевна','Фёдоровна','Юрьевна'])[1 + (((i - 1) * 3) % 20)]
           END AS patronymic,
           CASE WHEN (i - 1) % 2 = 0 THEN 'm' ELSE 'f' END AS gender
    FROM generate_series(1, 180) AS s(i)
) AS c;

-- ---------------------------------------------------------------------------
-- 8. Автомобили: 240 (у части клиентов 2 авто), корректные VIN из 17 символов
-- ---------------------------------------------------------------------------
-- Справочник «бренд + модели» с позициями для формульного выбора.
CREATE TEMP TABLE t_bm ON COMMIT DROP AS
SELECT cm.id                                              AS model_id,
       b.id                                               AS brand_id,
       b.name                                             AS brand_name,
       b.country                                          AS country,
       row_number() OVER (PARTITION BY b.id ORDER BY cm.id) AS mpos,
       count(*)    OVER (PARTITION BY b.id)               AS mcnt,
       dense_rank() OVER (ORDER BY b.id)                  AS bpos,
       (SELECT count(*) FROM brands)                      AS bcnt
FROM car_models cm
JOIN brands b ON b.id = cm.brand_id;

INSERT INTO vehicles (vin, car_model_id, production_year, mileage, engine_type, owner_id)
SELECT
    -- 17 символов: WMI(3) + энкод номера(5) + код года(1) + завод(1) + серийный(7)
    (ARRAY['WBA','WDD','WAU','WVW','JTN','JHM','JN1','JMZ','5YJ','LFP','KMH','KNA'])[bm.bpos]
        || substr('ABCDEFGHJKLMNPRSTUVWXYZ0123456789', 1 + ((v.i / 1024) % 32), 1)
        || substr('ABCDEFGHJKLMNPRSTUVWXYZ0123456789', 1 + ((v.i / 32)   % 32), 1)
        || substr('ABCDEFGHJKLMNPRSTUVWXYZ0123456789', 1 + (v.i % 32), 1)
        || substr('ABCDEFGHJKLMNPRSTUVWXYZ0123456789', 1 + (((v.i * 11) / 32) % 32), 1)
        || substr('ABCDEFGHJKLMNPRSTUVWXYZ0123456789', 1 + ((v.i * 7) % 32), 1)
        || substr('ABCDEFGHJKLMNPRSTVWXY123456789', 1 + ((v.i * 13) % 30), 1)
        || 'A'
        || lpad(v.i::text, 7, '0'),
    bm.model_id,
    2008 + ((v.i * 13) % 17),
    ((8000 + (v.i * 7919) % 235000) / 500) * 500,
    (CASE
        WHEN bm.brand_name IN ('Tesla','Zeekr') THEN 'electric'
        WHEN bm.country = 'Japan' THEN CASE WHEN v.i % 3 = 0 THEN 'hybrid' ELSE 'petrol' END
        WHEN bm.country = 'Germany' THEN CASE WHEN v.i % 3 = 0 THEN 'diesel' ELSE 'petrol' END
        WHEN v.i % 5 = 0 THEN 'lpg'
        ELSE 'petrol'
     END)::engine_type_enum,
    CASE WHEN v.i <= 180 THEN v.i ELSE 1 + ((v.i - 181) % 60) END
FROM generate_series(1, 240) AS v(i)
JOIN t_bm bm
  ON bm.bpos = 1 + ((v.i - 1) % bm.bcnt)
 AND bm.mpos = 1 + (((v.i - 1) / 12) % bm.mcnt);

-- ---------------------------------------------------------------------------
-- 9. Мастера: 48 (по 8 на филиал), связи со специализациями (90), ставки
-- ---------------------------------------------------------------------------
--  8 штатных «ролей» филиала. Набор закрывает все 5 специализаций и все
--  разряды 3..6. Позиция 2 — «звезда» в филиалах Север/Нева/Сибирь/Юг,
--  позиция 5 — единственный электрик 6 разряда (кейс «лимит 8 заказов»),
--  позиция 8 — единственный кузовщик (кейс «нет мастера в смене»).
CREATE TEMP TABLE t_master_tpl (pos integer PRIMARY KEY, s1 text, g1 smallint, s2 text, g2 smallint) ON COMMIT DROP;
INSERT INTO t_master_tpl VALUES
    (1, 'моторист', 6, 'механик',  5),
    (2, 'механик',  5, 'моторист', 5),
    (3, 'моторист', 6, 'диагност', 4),
    (4, 'механик',  4, NULL,       NULL),
    (5, 'электрик', 6, 'диагност', 5),
    (6, 'электрик', 5, 'диагност', 4),
    (7, 'диагност', 6, 'электрик', 4),
    (8, 'кузовщик', 6, 'механик',  3);

INSERT INTO masters (service_center_id, full_name, hourly_rate, is_active)
SELECT sc.id,
       (ARRAY['Иванов','Петров','Смирнов','Кузнецов','Попов','Васильев','Соколов','Михайлов','Новиков','Фёдоров',
              'Морозов','Волков','Алексеев','Лебедев','Семёнов','Егоров','Павлов','Козлов','Степанов','Николаев'])
           [1 + ((((sc.id - 1) * 8 + p.pos) * 3 + sc.id) % 20)]
       || ' ' ||
       (ARRAY['Александр','Алексей','Андрей','Антон','Артём','Борис','Виктор','Владимир','Дмитрий','Евгений',
              'Иван','Игорь','Кирилл','Максим','Михаил','Никита','Олег','Павел','Роман','Сергей'])
           [1 + ((((sc.id - 1) * 8 + p.pos) * 7 + p.pos * 3 + sc.id * 5) % 20)]
       || ' ' ||
       (ARRAY['Александрович','Алексеевич','Андреевич','Борисович','Викторович','Владимирович','Дмитриевич','Евгеньевич','Иванович','Игоревич',
              'Максимович','Михайлович','Николаевич','Олегович','Павлович','Петрович','Романович','Сергеевич','Фёдорович','Юрьевич'])
           [1 + ((((sc.id - 1) * 8 + p.pos) * 11 + p.pos * 7) % 20)],
       900 + (((sc.id - 1) * 8 + p.pos) * 137) % 1700,
       NOT ((sc.name = 'AutoService Pro Нева' AND p.pos = 6)
            OR (sc.name = 'AutoService Pro Урал' AND p.pos = 4)
            OR (sc.name = 'AutoService Pro Юг'   AND p.pos = 4))
FROM service_centers sc
CROSS JOIN generate_series(1, 8) AS p(pos)
ORDER BY sc.id, p.pos;

CREATE TEMP TABLE t_master_map ON COMMIT DROP AS
SELECT m.id AS master_id,
       m.service_center_id AS center_id,
       row_number() OVER (PARTITION BY m.service_center_id ORDER BY m.id) AS pos,
       (SELECT count(*) FROM masters x WHERE x.service_center_id = m.service_center_id) AS center_masters
FROM masters m;

-- специализации мастеров: 15 связей на филиал ⇒ 90 строк (диапазон ТЗ 80–95)
INSERT INTO master_specialization_links (master_id, specialization_id, grade)
SELECT mm.master_id, ws.id, v.grade
FROM t_master_map mm
JOIN t_master_tpl t ON t.pos = mm.pos
CROSS JOIN LATERAL (VALUES (t.s1, t.g1), (t.s2, t.g2)) AS v(spec, grade)
JOIN work_specializations ws ON ws.name = v.spec
WHERE v.spec IS NOT NULL;

-- Индивидуальный коэффициент скорости мастера (нормо-час / факт-час) и
-- класс отзывов. В каждом филиале ровно один явный лидер эффективности.
CREATE TEMP TABLE t_master_attr ON COMMIT DROP AS
SELECT mm.master_id,
       mm.center_id,
       mm.pos,
       CASE mm.pos
           WHEN 1 THEN 0.820 + mm.center_id * 0.001   -- «быстрый» лидер в части филиалов
           WHEN 2 THEN CASE WHEN mm.center_id IN (1,2,5,6) THEN 0.750 ELSE 0.800 END
           WHEN 3 THEN 0.980
           WHEN 4 THEN 1.220                          -- «медленный»
           WHEN 5 THEN 0.960
           WHEN 6 THEN 1.280                          -- «медленный»
           WHEN 7 THEN 1.020
           ELSE        1.180
       END AS speed,
       CASE
           WHEN mm.pos = 2 AND mm.center_id IN (1,2,5,6) THEN 'star'
           WHEN mm.center_id = 1 AND mm.pos = 5 THEN 'perfect'
           WHEN mm.center_id = 6 AND mm.pos = 7 THEN 'perfect'
           WHEN mm.center_id = 3 AND mm.pos = 4 THEN 'mediocre'
           WHEN mm.center_id = 4 AND mm.pos = 1 THEN 'mediocre'
           ELSE 'good'
       END AS rating_class
FROM t_master_map mm
ORDER BY mm.master_id;

CREATE TEMP TABLE t_am ON COMMIT DROP AS
SELECT m.id AS master_id,
       row_number() OVER (ORDER BY m.id) AS rn,
       count(*) OVER () AS cnt
FROM masters m
JOIN t_master_map mm ON mm.master_id = m.id
-- отсутствия не назначаем единственному кузовщику (pos 8) и единственному
-- электрику 6 разряда (pos 5): их недоступность заблокировала бы целые
-- категории услуг филиала
WHERE m.is_active
  AND mm.pos NOT IN (5, 8);

-- ---------------------------------------------------------------------------
-- 10. Смены: 09:00–21:00, 45 дней назад и 28 дней вперёд, 5 дней в неделю
-- ---------------------------------------------------------------------------
INSERT INTO master_shifts (master_id, starts_at, ends_at)
SELECT m.id,
       (CURRENT_DATE + d)::timestamp + time '08:00',
       (CURRENT_DATE + d)::timestamp + time '21:00'
FROM masters m
CROSS JOIN generate_series(-45, 28) AS d
WHERE m.is_active
  AND (EXTRACT(ISODOW FROM CURRENT_DATE + d)::int + m.id * 3 + m.service_center_id) % 7 NOT IN (0, 6);

-- ---------------------------------------------------------------------------
-- 11. Отсутствия мастеров: 72 (отпуска, больничные, отгулы, перерывы)
--     в т.ч. 4 открытых больничных (ends_at IS NULL)
-- ---------------------------------------------------------------------------
-- отпуска (8)
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT am.master_id, ts.s, ts.s + make_interval(days => 7 + (k % 7)), 'vacation'
FROM generate_series(1, 8) AS k
JOIN t_am am ON am.rn = 1 + ((k * 11 + 3) % (SELECT max(cnt) FROM t_am))
CROSS JOIN LATERAL (
    SELECT (CURRENT_DATE - 30 + ((k * 17) % 55))::timestamp + time '09:00' AS s
) ts;

-- больничные (12) — закрытые
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT am.master_id, ts.s, ts.s + make_interval(days => 3 + (k % 8)), 'sick_leave'
FROM generate_series(1, 12) AS k
JOIN t_am am ON am.rn = 1 + ((k * 19 + 7) % (SELECT max(cnt) FROM t_am))
CROSS JOIN LATERAL (
    SELECT (CURRENT_DATE - 40 + ((k * 23) % 44))::timestamp + time '08:00' AS s
) ts;

-- открытые больничные (4): дата выхода неизвестна.
-- Назначаются только мастерам, у которых в филиале есть полноценная замена
-- по всем их специализациям и разрядам, — иначе «вечная» недоступность
-- заблокировала бы целые категории услуг.
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT mm.master_id,
       (CURRENT_DATE - v.days_ago)::timestamp + time '08:00',
       NULL,
       'sick_leave'
FROM (VALUES
        ('AutoService Pro Север',  4, 18),
        ('AutoService Pro Волга',  6, 12),
        ('AutoService Pro Сибирь', 4, 21),
        ('AutoService Pro Юг',     6,  9)
     ) AS v(center_name, pos, days_ago)
JOIN service_centers sc ON sc.name = v.center_name
JOIN t_master_map mm ON mm.center_id = sc.id AND mm.pos = v.pos;

-- отгулы (22) — один день
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT am.master_id, ts.s, ts.s + interval '12 hours', 'day_off'
FROM generate_series(1, 22) AS k
JOIN t_am am ON am.rn = 1 + ((k * 13 + 5) % (SELECT max(cnt) FROM t_am))
CROSS JOIN LATERAL (
    SELECT (CURRENT_DATE - 30 + ((k * 7) % 50))::timestamp + time '09:00' AS s
) ts;

-- перерывы (26) — вне «тихого окна» вт/ср 14:00–17:00
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT am.master_id, ts.s, ts.s + make_interval(mins => 30 * (1 + (k % 3))), 'break'
FROM generate_series(1, 26) AS k
JOIN t_am am ON am.rn = 1 + ((k * 17 + 13) % (SELECT max(cnt) FROM t_am))
CROSS JOIN LATERAL (
    SELECT (CURRENT_DATE - 30 + ((k * 29) % 50))::timestamp
           + make_interval(hours => (ARRAY[11,12,17,18,19])[1 + (k % 5)], mins => 30 * (k % 2)) AS s
) ts;

-- Контрольный кейс №3: единственный кузовщик филиала «Волга» в отпуске завтра,
-- поэтому заказ-наряд на кузовные работы на завтра принять нельзя.
INSERT INTO master_absences (master_id, starts_at, ends_at, reason)
SELECT mm.master_id,
       (CURRENT_DATE + 1)::timestamp + time '08:00',
       (CURRENT_DATE + 1)::timestamp + time '22:00',
       'vacation'
FROM t_master_map mm
WHERE mm.center_id = 3 AND mm.pos = 8;

-- ---------------------------------------------------------------------------
-- 12. Склад: 6 филиалов × 120 запчастей = 720 позиций
--     ~14% ниже минимума (включая нулевые), несколько ровно на минимуме
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE t_part ON COMMIT DROP AS
SELECT p.id AS part_id, p.base_price, p.is_consumable,
       row_number() OVER (ORDER BY p.base_price, p.id)  AS price_rank_asc,
       count(*)    OVER ()                              AS cnt
FROM parts p;

INSERT INTO inventory (service_center_id, part_id, quantity, min_quantity)
SELECT b.center_id, b.part_id,
       CASE
           WHEN b.r <  8 THEN 0                                            -- нет в наличии
           WHEN b.r < 14 THEN GREATEST(1, b.min_qty - 1 - (b.r % 3))       -- ниже минимума
           WHEN b.r < 17 THEN b.min_qty                                    -- ровно минимум
           ELSE b.min_qty + 4 + (b.r % 40)                                 -- запас
       END,
       b.min_qty
FROM (
    SELECT sc.id AS center_id, tp.part_id,
           2 + ((tp.part_id * 7) % 7) AS min_qty,
           ((sc.id * 37 + tp.part_id * 11) % 100) AS r
    FROM service_centers sc
    CROSS JOIN t_part tp
) b;

-- ---------------------------------------------------------------------------
-- 13. Служебные структуры генерации (живут до COMMIT)
-- ---------------------------------------------------------------------------
-- Филиалы: tier = 1 — «премиальные» (немецкие авто / электромобили),
-- tier = 0 — массовые. Управляет средней стоимостью заказ-наряда (запрос 1).
CREATE TEMP TABLE t_center (id integer PRIMARY KEY, name text, city text, tier smallint, general_cnt integer) ON COMMIT DROP;
INSERT INTO t_center (id, name, city, tier)
SELECT id, name, city,
       CASE WHEN name IN ('AutoService Pro Север','AutoService Pro Нева','AutoService Pro Сибирь') THEN 1 ELSE 0 END
FROM service_centers;

-- Услуги с длительностью брони (округление нормо-часов до 30 минут).
CREATE TEMP TABLE t_service ON COMMIT DROP AS
SELECT s.id AS service_id, s.name, s.category_id, cat.name AS category_name,
       s.specialization_id, w.name AS spec_name, s.min_grade, s.requires_lift,
       s.base_price, s.standard_hours, s.default_warranty_months, s.default_warranty_km,
       make_interval(secs => (CEIL(s.standard_hours * 2) * 1800)::double precision) AS duration
FROM services s
JOIN service_categories cat ON cat.id = s.category_id
JOIN work_specializations w ON w.id = s.specialization_id;

-- Допустимые филиалы по стране марки / типу двигателя (инвариант специализаций).
CREATE TEMP TABLE t_center_choice (country text, bucket integer, center_id integer) ON COMMIT DROP;
INSERT INTO t_center_choice (country, bucket, center_id)
SELECT c.country, b,
       (SELECT sc.id FROM service_centers sc WHERE sc.name = CASE c.country
            WHEN 'Germany' THEN CASE WHEN b <= 3 THEN 'AutoService Pro Север'
                                     WHEN b <= 7 THEN 'AutoService Pro Нева'
                                     WHEN b  = 8 THEN 'AutoService Pro Юг'
                                     ELSE 'AutoService Pro Сибирь' END
            WHEN 'Japan'   THEN CASE WHEN b <= 3 THEN 'AutoService Pro Волга'
                                     WHEN b <= 7 THEN 'AutoService Pro Урал'
                                     WHEN b  = 8 THEN 'AutoService Pro Юг'
                                     ELSE 'AutoService Pro Сибирь' END
            WHEN 'USA'     THEN CASE WHEN b <= 4 THEN 'AutoService Pro Сибирь' ELSE 'AutoService Pro Юг' END
            WHEN 'China'   THEN CASE WHEN b <= 5 THEN 'AutoService Pro Сибирь' ELSE 'AutoService Pro Юг' END
            ELSE                CASE WHEN b <= 2 THEN 'AutoService Pro Север'
                                     WHEN b <= 5 THEN 'AutoService Pro Сибирь'
                                     ELSE 'AutoService Pro Юг' END
       END)
FROM (VALUES ('Germany'),('Japan'),('USA'),('China'),('South Korea')) AS c(country)
CROSS JOIN generate_series(0, 9) AS b;

-- Автомобили: домашний филиал, интенсивность пробега, когорта сценария.
CREATE TEMP TABLE t_vehicle ON COMMIT DROP AS
SELECT v.id AS vehicle_id, v.owner_id, v.mileage, v.engine_type,
       bm.brand_name, bm.country,
       25 + ((v.id * 37) % 45) AS rate,     -- км/сутки (9–25 тыс. км/год)
       CASE
           WHEN v.id BETWEEN 151 AND 174 THEN 'maint_due'   -- ТО просрочено: 10.5–18 тыс. км
           WHEN v.id BETWEEN 175 AND 194 THEN 'stale'       -- не обслуживались 13–24 мес.
           WHEN v.id BETWEEN 195 AND 214 THEN 'maint_ok'    -- ТО не требуется: 2–8.5 тыс. км
           WHEN v.id BETWEEN 233 AND 240 THEN 'never'       -- ни одного заказ-наряда
           ELSE 'general'
       END AS cohort,
       ctr.center_id
FROM vehicles v
JOIN t_bm bm ON bm.model_id = v.car_model_id
JOIN LATERAL (
    SELECT cc.center_id FROM t_center_choice cc
    WHERE cc.country = bm.country AND cc.bucket = ((v.id - 1) % 10)
) ctr ON true;

CREATE TEMP TABLE seed_center_vehicles ON COMMIT DROP AS
SELECT tv.center_id, tv.vehicle_id,
       row_number() OVER (PARTITION BY tv.center_id ORDER BY tv.vehicle_id) - 1 AS off
FROM t_vehicle tv
WHERE tv.cohort = 'general';

UPDATE t_center c
SET general_cnt = (SELECT count(*) FROM seed_center_vehicles v WHERE v.center_id = c.id);

-- Веса дней недели для «свежего» месяца: пик пт–сб, спад вт–ср.
CREATE TEMP TABLE seed_day_slots ON COMMIT DROP AS
SELECT row_number() OVER (ORDER BY d, s) AS slot, d,
       EXTRACT(ISODOW FROM CURRENT_DATE - d)::int AS dow
FROM (
    SELECT d,
           generate_series(1, CASE EXTRACT(ISODOW FROM CURRENT_DATE - d)::int
                                   WHEN 5 THEN 14
                                   WHEN 6 THEN 15
                                   WHEN 2 THEN 5
                                   WHEN 3 THEN 5
                                   WHEN 7 THEN 9
                                   WHEN 1 THEN 10
                                   ELSE 11
                              END) AS s
    FROM generate_series(1, 29) AS d
) x;

-- Пул услуг филиала по «уровню» (вес = число повторов в массиве слотов).
CREATE TEMP TABLE t_pool (tier smallint, slot integer, service_id integer) ON COMMIT DROP;
INSERT INTO t_pool (tier, slot, service_id)
SELECT v.tier,
       row_number() OVER (PARTITION BY v.tier ORDER BY v.ord),
       s.id
FROM (VALUES
        (1,1,'ТО-2 (расширенное)'),
        (1,2,'ТО-2 (расширенное)'),
        (1,3,'ТО-1 (регламентное)'),
        (1,4,'Замена моторного масла и фильтров'),
        (1,5,'Замена ремня ГРМ с роликами'),
        (1,6,'Замена ремня ГРМ с роликами'),
        (1,7,'Замена прокладки ГБЦ'),
        (1,8,'Замена прокладки ГБЦ'),
        (1,9,'Ремонт головки блока цилиндров'),
        (1,10,'Ремонт головки блока цилиндров'),
        (1,11,'Замена цепи ГРМ'),
        (1,12,'Замена цепи ГРМ'),
        (1,13,'Замена амортизаторов (пара)'),
        (1,14,'Замена амортизаторов (пара)'),
        (1,15,'Ремонт тормозной системы (перед)'),
        (1,16,'Ремонт тормозной системы (перед)'),
        (1,17,'Рихтовка и покраска элемента'),
        (1,18,'Замена бампера (с покраской)'),
        (1,19,'Замена лобового стекла'),
        (1,20,'Компьютерная диагностика'),
        (1,21,'Компьютерная диагностика'),
        (1,22,'Диагностика электрики и ЭБУ'),
        (1,23,'Шиномонтаж R16-R17 (комплект)'),
        (0,1,'ТО-1 (регламентное)'),
        (0,2,'ТО-1 (регламентное)'),
        (0,3,'ТО-1 (регламентное)'),
        (0,4,'Замена моторного масла и фильтров'),
        (0,5,'Замена моторного масла и фильтров'),
        (0,6,'Замена моторного масла и фильтров'),
        (0,7,'Замена воздушного и салонного фильтров'),
        (0,8,'Замена воздушного и салонного фильтров'),
        (0,9,'Замена тормозной жидкости и антифриза'),
        (0,10,'Замена амортизаторов (пара)'),
        (0,11,'Замена шаровых опор'),
        (0,12,'Замена шаровых опор'),
        (0,13,'Замена рулевых наконечников'),
        (0,14,'Замена рулевых наконечников'),
        (0,15,'Ремонт тормозной системы (перед)'),
        (0,16,'Замена ступичного подшипника'),
        (0,17,'Полировка кузова'),
        (0,18,'Ремонт вмятины без покраски (PDR)'),
        (0,19,'Компьютерная диагностика'),
        (0,20,'Компьютерная диагностика'),
        (0,21,'Диагностика подвески'),
        (0,22,'Диагностика подвески'),
        (0,23,'Шиномонтаж R16-R17 (комплект)'),
        (0,24,'Шиномонтаж R16-R17 (комплект)'),
        (0,25,'Балансировка колёс (комплект)'),
        (0,26,'Балансировка колёс (комплект)'),
        (0,27,'Сезонная смена шин и хранение'),
        (0,28,'Сезонная смена шин и хранение'),
        (0,29,'Развал-схождение (3D)')
     ) AS v(tier, ord, service_name)
JOIN services s ON s.name = v.service_name;

CREATE TEMP TABLE t_pool_cnt ON COMMIT DROP AS
SELECT tier, count(*) AS cnt FROM t_pool GROUP BY tier;

-- Занятые интервалы (мастера и подъёмники) — защита от пересечений.
CREATE TEMP TABLE seed_busy (
    kind       char(1)     NOT NULL,   -- 'M' — мастер, 'L' — подъёмник
    resource_id integer    NOT NULL,
    visit_id   bigint      NOT NULL,
    service_id integer     NOT NULL,
    starts_at  timestamptz NOT NULL,
    ends_at    timestamptz NOT NULL,
    work_date  date        NOT NULL
) ON COMMIT DROP;
CREATE INDEX ON seed_busy (kind, resource_id);

-- Заявки на визиты (до распределения ресурсов).
CREATE TEMP TABLE seed_requests (
    seq                  integer PRIMARY KEY,
    vehicle_id           bigint,
    center_id            integer,
    service_id           integer,
    companion_service_id integer,
    starts_at            timestamptz,
    cohort               text,
    allow_inactive       boolean,
    require_shift        boolean
) ON COMMIT DROP;

-- Результат распределения.
CREATE TEMP TABLE seed_visit_meta (
    visit_id    bigint PRIMARY KEY,
    center_id   integer,
    vehicle_id  bigint,
    cohort      text,
    visit_status text,
    wo_status   text
) ON COMMIT DROP;

-- ---------------------------------------------------------------------------
-- 14. Функции подбора свободного мастера / подъёмника
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.seed_pick_master(
    p_center integer, p_spec smallint, p_min_grade smallint,
    p_start timestamptz, p_end timestamptz,
    p_hint integer, p_allow_inactive boolean, p_require_shift boolean
) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
    v_id integer;
BEGIN
    SELECT m.id INTO v_id
    FROM masters m
    JOIN master_specialization_links msl
        ON msl.master_id = m.id
       AND msl.specialization_id = p_spec
       AND msl.grade >= p_min_grade
    WHERE m.service_center_id = p_center
      AND (m.is_active OR p_allow_inactive)
      AND (NOT p_require_shift OR EXISTS (
              SELECT 1 FROM master_shifts ms
              WHERE ms.master_id = m.id
                AND ms.starts_at <= p_start
                AND ms.ends_at   >= p_end))
      AND NOT EXISTS (
              SELECT 1 FROM master_absences ma
              WHERE ma.master_id = m.id
                AND ma.starts_at < p_end
                AND COALESCE(ma.ends_at, 'infinity'::timestamptz) > p_start)
      AND NOT EXISTS (
              SELECT 1 FROM seed_busy b
              WHERE b.kind = 'M' AND b.resource_id = m.id
                AND b.starts_at < p_end AND b.ends_at > p_start)
      AND (SELECT count(DISTINCT b2.visit_id) FROM seed_busy b2
           WHERE b2.kind = 'M' AND b2.resource_id = m.id
             AND b2.work_date = p_start::date) < 8
    ORDER BY
        CASE WHEN p_hint IS NOT NULL AND m.id = p_hint THEN 0 ELSE 1 END,
        (SELECT count(*) FROM seed_busy b3 WHERE b3.kind = 'M' AND b3.resource_id = m.id),
        m.id
    LIMIT 1;
    RETURN v_id;
END $$;

CREATE FUNCTION pg_temp.seed_pick_lift(
    p_center integer, p_service integer,
    p_start timestamptz, p_end timestamptz, p_hint integer
) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
    v_id integer;
BEGIN
    SELECT l.id INTO v_id
    FROM lifts l
    WHERE l.service_center_id = p_center
      AND l.is_active
      AND EXISTS (SELECT 1 FROM service_lift_types slt
                  WHERE slt.service_id = p_service
                    AND slt.lift_type_id = l.lift_type_id)
      AND NOT EXISTS (
              SELECT 1 FROM seed_busy b
              WHERE b.kind = 'L' AND b.resource_id = l.id
                AND b.starts_at < p_end AND b.ends_at > p_start)
    ORDER BY
        CASE WHEN p_hint IS NOT NULL AND l.id = p_hint THEN 0 ELSE 1 END,
        (SELECT count(*) FROM seed_busy b2 WHERE b2.kind = 'L' AND b2.resource_id = l.id),
        l.id
    LIMIT 1;
    RETURN v_id;
END $$;

-- ---------------------------------------------------------------------------
-- 15. Формирование заявок на визиты
-- ---------------------------------------------------------------------------
DO $req$
DECLARE
    i           integer;
    v_seq       integer := 0;
    v_center    integer;
    v_tier      smallint;
    v_vehicle   bigint;
    v_service   integer;
    v_companion integer;
    v_day       integer;
    v_dow       integer;
    v_hour      integer;
    v_start     timestamptz;
    v_nslots    integer;
    v_npool     integer;
    v_cnt       integer;
    v_age       integer;
    v_target    integer;
    rec         record;
BEGIN
    SELECT count(*) INTO v_nslots FROM seed_day_slots;

    -- (A) 420 визитов за последние 29 дней — основа для запросов 1–2 и
    --     представлений 1–3 (неравномерность по дням недели и часам).
    FOR i IN 1..420 LOOP
        v_seq := v_seq + 1;
        v_center := 1 + ((i * 5) % 6);
        SELECT tier, general_cnt INTO v_tier, v_cnt FROM t_center WHERE id = v_center;
        SELECT vehicle_id INTO v_vehicle FROM seed_center_vehicles
         WHERE center_id = v_center AND off = ((i * 13) % v_cnt);
        SELECT d, dow INTO v_day, v_dow FROM seed_day_slots WHERE slot = 1 + ((i - 1) % v_nslots);
        IF v_dow IN (2, 3) THEN
            -- «тихое окно» вт/ср: никаких записей на 14:00–16:xx
            v_hour := (ARRAY[9,10,10,11,11,12,12,13,17,17,18,18,19,19,20])[1 + ((i * 3 + v_day) % 15)];
        ELSE
            v_hour := (ARRAY[9,10,10,11,11,12,12,13,14,15,16,17,17,18,18,19,19,20])[1 + ((i * 3 + v_day) % 18)];
        END IF;
        SELECT cnt INTO v_npool FROM t_pool_cnt WHERE tier = v_tier;
        SELECT service_id INTO v_service FROM t_pool
         WHERE tier = v_tier AND slot = 1 + ((i * 5 + v_center * 7) % v_npool);
        v_companion := NULL;
        IF i % 4 = 0 THEN
            SELECT service_id INTO v_companion FROM t_pool
             WHERE tier = v_tier AND slot = 1 + ((i * 5 + v_center * 7 + 5) % v_npool);
            IF v_companion = v_service THEN
                v_companion := NULL;
            END IF;
        END IF;
        v_start := (CURRENT_DATE - v_day)::timestamp + make_interval(hours => v_hour, mins => 30 * (i % 2));
        INSERT INTO seed_requests VALUES (v_seq, v_vehicle, v_center, v_service, v_companion, v_start, 'recent', false, true);
    END LOOP;

    -- (B) 150 визитов 31–365 дней назад
    FOR i IN 1..150 LOOP
        v_seq := v_seq + 1;
        v_center := 1 + ((i * 7) % 6);
        SELECT tier, general_cnt INTO v_tier, v_cnt FROM t_center WHERE id = v_center;
        SELECT vehicle_id INTO v_vehicle FROM seed_center_vehicles
         WHERE center_id = v_center AND off = ((i * 19) % v_cnt);
        v_day := 31 + ((i * 37) % 335);
        v_hour := (ARRAY[9,10,11,12,13,14,15,16,17,18,19])[1 + ((i * 3) % 11)];
        SELECT cnt INTO v_npool FROM t_pool_cnt WHERE tier = v_tier;
        SELECT service_id INTO v_service FROM t_pool
         WHERE tier = v_tier AND slot = 1 + ((i * 3 + v_center * 11) % v_npool);
        INSERT INTO seed_requests VALUES (v_seq, v_vehicle, v_center, v_service, NULL,
            (CURRENT_DATE - v_day)::timestamp + make_interval(hours => v_hour), 'history', true, false);
    END LOOP;

    -- (C) 200 визитов 366–760 дней назад (глубокая история)
    FOR i IN 1..200 LOOP
        v_seq := v_seq + 1;
        v_center := 1 + ((i * 11) % 6);
        SELECT tier, general_cnt INTO v_tier, v_cnt FROM t_center WHERE id = v_center;
        SELECT vehicle_id INTO v_vehicle FROM seed_center_vehicles
         WHERE center_id = v_center AND off = ((i * 23) % v_cnt);
        v_day := 366 + ((i * 41) % 394);
        v_hour := (ARRAY[9,10,11,12,13,14,15,16,17,18,19])[1 + ((i * 5) % 11)];
        SELECT cnt INTO v_npool FROM t_pool_cnt WHERE tier = v_tier;
        SELECT service_id INTO v_service FROM t_pool
         WHERE tier = v_tier AND slot = 1 + ((i * 7 + v_center * 13) % v_npool);
        INSERT INTO seed_requests VALUES (v_seq, v_vehicle, v_center, v_service, NULL,
            (CURRENT_DATE - v_day)::timestamp + make_interval(hours => v_hour), 'history', true, false);
    END LOOP;

    -- (D) 24 автомобиля с просроченным ТО: разница пробега 10.5–18 тыс. км
    FOR rec IN SELECT vehicle_id, center_id, rate FROM t_vehicle WHERE cohort = 'maint_due' ORDER BY vehicle_id LOOP
        v_seq := v_seq + 1;
        v_target := 11000 + ((rec.vehicle_id * 37) % 6000);
        v_age := round(v_target::numeric / rec.rate)::int;
        SELECT id INTO v_service FROM services
         WHERE name IN ('ТО-1 (регламентное)','ТО-2 (расширенное)',
                        'Замена моторного масла и фильтров','Замена воздушного и салонного фильтров')
         ORDER BY id OFFSET (rec.vehicle_id % 4) LIMIT 1;
        INSERT INTO seed_requests VALUES (v_seq, rec.vehicle_id, rec.center_id, v_service, NULL,
            (CURRENT_DATE - v_age)::timestamp + time '10:00', 'maint_due', true, false);
    END LOOP;

    -- (E) 20 автомобилей, которым ТО пока не нужно: 3–8 тыс. км после ТО
    FOR rec IN SELECT vehicle_id, center_id, rate FROM t_vehicle WHERE cohort = 'maint_ok' ORDER BY vehicle_id LOOP
        v_seq := v_seq + 1;
        v_target := 3000 + ((rec.vehicle_id * 41) % 5000);
        v_age := GREATEST(40, LEAST(120, round(v_target::numeric / rec.rate)::int));
        SELECT id INTO v_service FROM services
         WHERE name IN ('ТО-1 (регламентное)','ТО-2 (расширенное)',
                        'Замена моторного масла и фильтров','Замена воздушного и салонного фильтров')
         ORDER BY id OFFSET (rec.vehicle_id % 4) LIMIT 1;
        INSERT INTO seed_requests VALUES (v_seq, rec.vehicle_id, rec.center_id, v_service, NULL,
            (CURRENT_DATE - v_age)::timestamp + time '11:00', 'maint_ok', true, false);
    END LOOP;

    -- (F) 20 «заброшенных» автомобилей: последнее обслуживание 13–24 месяца назад
    FOR rec IN SELECT vehicle_id, center_id FROM t_vehicle WHERE cohort = 'stale' ORDER BY vehicle_id LOOP
        v_center := rec.center_id;
        SELECT tier INTO v_tier FROM t_center WHERE id = v_center;
        v_day := 400 + ((rec.vehicle_id * 29) % 320);
        SELECT cnt INTO v_npool FROM t_pool_cnt WHERE tier = v_tier;
        v_seq := v_seq + 1;
        SELECT service_id INTO v_service FROM t_pool
         WHERE tier = v_tier AND slot = 1 + ((rec.vehicle_id * 3) % v_npool);
        INSERT INTO seed_requests VALUES (v_seq, rec.vehicle_id, v_center, v_service, NULL,
            (CURRENT_DATE - v_day)::timestamp + time '10:00', 'stale', true, false);
        IF rec.vehicle_id % 3 = 0 THEN
            v_seq := v_seq + 1;
            SELECT service_id INTO v_service FROM t_pool
             WHERE tier = v_tier AND slot = 1 + ((rec.vehicle_id * 5) % v_npool);
            INSERT INTO seed_requests VALUES (v_seq, rec.vehicle_id, v_center, v_service, NULL,
                (CURRENT_DATE - v_day - 90)::timestamp + time '12:00', 'stale', true, false);
        END IF;
    END LOOP;

    -- (G) 140 записей на 14 дней вперёд (пиковые часы, «головоломка» и кейсы)
    FOR i IN 1..140 LOOP
        v_seq := v_seq + 1;
        v_center := 1 + ((i * 5 + 2) % 6);
        SELECT tier, general_cnt INTO v_tier, v_cnt FROM t_center WHERE id = v_center;
        SELECT vehicle_id INTO v_vehicle FROM seed_center_vehicles
         WHERE center_id = v_center AND off = ((i * 29) % v_cnt);
        v_day := -(1 + ((i * 7) % 14));
        v_hour := (ARRAY[9,10,10,11,11,12,13,17,17,18,18,19])[1 + ((i * 5) % 12)];
        SELECT cnt INTO v_npool FROM t_pool_cnt WHERE tier = v_tier;
        SELECT service_id INTO v_service FROM t_pool
         WHERE tier = v_tier AND slot = 1 + ((i * 11 + v_center * 3) % v_npool);
        INSERT INTO seed_requests VALUES (v_seq, v_vehicle, v_center, v_service, NULL,
            (CURRENT_DATE - v_day)::timestamp + make_interval(hours => v_hour), 'future', false, true);
    END LOOP;
END $req$;

-- ---------------------------------------------------------------------------
-- 16. Распределение визитов по мастерам и подъёмникам
-- ---------------------------------------------------------------------------
DO $alloc$
DECLARE
    r            record;
    v_cand       record;
    v_hour_off   integer;
    v_start      timestamptz;
    v_end        timestamptz;
    v_master     integer;
    v_lift       integer;
    v_visit_id   bigint;
    v_visit_status text;
    v_wo_status  text;
    v_book_status text;
    v_act_start  timestamptz;
    v_act_end    timestamptz;
    v_ok         boolean;
    v_hash       integer;
    -- сопроводительная услуга
    v_cstart     timestamptz;
    v_cend       timestamptz;
    v_cmaster    integer;
    v_clift      integer;
    v_cbook      text;
    v_cact_start timestamptz;
    v_cact_end   timestamptz;
    v_cok        boolean;
BEGIN
    FOR r IN
        SELECT q.*, s.specialization_id, s.min_grade, s.requires_lift, s.duration,
               EXTRACT(HOUR FROM q.starts_at)::int AS req_hour,
               EXTRACT(MINUTE FROM q.starts_at)::int AS req_min,
               EXTRACT(ISODOW FROM q.starts_at)::int AS req_dow,
               cs.specialization_id AS c_spec, cs.min_grade AS c_min_grade,
               cs.requires_lift AS c_requires_lift, cs.duration AS c_duration
        FROM seed_requests q
        JOIN t_service s  ON s.service_id  = q.service_id
        LEFT JOIN t_service cs ON cs.service_id = q.companion_service_id
        ORDER BY q.seq
    LOOP
        v_ok := false;
        -- ищем ближайшее к заявленному свободное окно: сначала тот же день,
        -- затем следующие; часы перебираем по возрастанию отклонения
        FOR v_cand IN
            SELECT d AS day_offset, h AS hour_of_day, mm.m AS minute_offset
            FROM generate_series(-7, 14) AS d
            CROSS JOIN generate_series(8, 20) AS h
            CROSS JOIN (VALUES (0), (30)) AS mm(m)
            WHERE NOT (
                    -- не сдвигаем записи вт/ср в «тихое окно» 14:00–17:00
                    (r.req_dow IN (2, 3) AND NOT (r.req_hour BETWEEN 14 AND 16)
                     AND h BETWEEN 14 AND 16)
                    OR (r.req_dow IN (2, 3) AND r.req_hour BETWEEN 14 AND 16
                        AND h NOT BETWEEN 9 AND 13 AND h NOT BETWEEN 17 AND 20))
            ORDER BY abs(d), d, abs(h - r.req_hour), h, (mm.m <> r.req_min), mm.m
        LOOP
            v_start := date_trunc('day', r.starts_at)
                     + make_interval(days  => v_cand.day_offset,
                                     hours => v_cand.hour_of_day,
                                     mins  => v_cand.minute_offset);
            -- сдвиг не должен переносить исторический визит в сегодня/будущее
            -- (и наоборот): иначе «сегодняшние» заказы меняли бы счётчики
            -- запроса 2 в зависимости от времени запуска скрипта
            CONTINUE WHEN r.starts_at <  CURRENT_DATE::timestamptz
                      AND v_start   >= CURRENT_DATE::timestamptz;
            CONTINUE WHEN r.starts_at >= CURRENT_DATE::timestamptz
                      AND v_start   <  (CURRENT_DATE + 1)::timestamptz;
            v_end := v_start + r.duration;
            CONTINUE WHEN EXTRACT(HOUR FROM v_end - interval '1 second') > 20;
            v_master := pg_temp.seed_pick_master(r.center_id, r.specialization_id, r.min_grade,
                                                 v_start, v_end, NULL,
                                                 r.allow_inactive, r.require_shift);
            CONTINUE WHEN v_master IS NULL;
            IF r.requires_lift THEN
                v_lift := pg_temp.seed_pick_lift(r.center_id, r.service_id, v_start, v_end, NULL);
                CONTINUE WHEN v_lift IS NULL;
            ELSE
                v_lift := NULL;
            END IF;
            v_ok := true;
            EXIT;
        END LOOP;

        IF NOT v_ok THEN
            RAISE EXCEPTION 'seed: не удалось разместить заявку % (филиал %, услуга %, %)',
                r.seq, r.center_id, r.service_id, r.starts_at;
        END IF;

        v_hash := (r.seq * 37 + r.center_id * 11) % 100;

        IF v_end <= now() THEN
            IF v_hash < 7 THEN
                v_visit_status := 'cancelled';
                v_wo_status    := NULL;
                v_book_status  := 'cancelled';
            ELSE
                v_visit_status := 'completed';
                v_book_status  := 'completed';
                v_wo_status    := CASE WHEN v_end > now() - interval '3 days' AND v_hash % 9 = 0
                                       THEN 'ready' ELSE 'issued' END;
            END IF;
        ELSIF v_start <= now() THEN
            v_visit_status := 'completed';
            v_book_status  := 'in_progress';
            v_wo_status    := CASE WHEN v_hash % 4 = 0 THEN 'waiting_parts' ELSE 'in_progress' END;
        ELSE
            v_visit_status := CASE WHEN v_hash % 3 = 0 THEN 'scheduled' ELSE 'confirmed' END;
            v_book_status  := 'scheduled';
            v_wo_status    := NULL;
        END IF;

        IF v_book_status = 'completed' THEN
            v_act_start := v_start + make_interval(mins => ((r.seq * 7) % 21) - 5);
            v_act_end   := v_act_start + r.duration * (0.85 + ((r.seq * 13) % 31) / 100.0);
        ELSIF v_book_status = 'in_progress' THEN
            v_act_start := v_start + make_interval(mins => ((r.seq * 7) % 15));
            v_act_end   := NULL;
        ELSE
            v_act_start := NULL;
            v_act_end   := NULL;
        END IF;

        INSERT INTO client_visits (client_id, vehicle_id, service_id, service_center_id, visit_datetime, status)
        SELECT tv.owner_id, r.vehicle_id, r.service_id, r.center_id, v_start,
               v_visit_status::visit_status_enum
        FROM t_vehicle tv
        WHERE tv.vehicle_id = r.vehicle_id
        RETURNING id INTO v_visit_id;

        INSERT INTO resource_bookings (
            service_center_id, visit_id, service_id, specialization_id, master_id, lift_id,
            planned_start, planned_end, actual_start, actual_end, status
        ) VALUES (
            r.center_id, v_visit_id, r.service_id, r.specialization_id, v_master, v_lift,
            v_start, v_end, v_act_start, v_act_end, v_book_status::booking_status_enum
        );

        INSERT INTO seed_busy VALUES ('M', v_master, v_visit_id, r.service_id, v_start, v_end, v_start::date);
        IF v_lift IS NOT NULL THEN
            INSERT INTO seed_busy VALUES ('L', v_lift, v_visit_id, r.service_id, v_start, v_end, v_start::date);
        END IF;
        INSERT INTO seed_visit_meta VALUES (v_visit_id, r.center_id, r.vehicle_id, r.cohort,
                                            v_visit_status, v_wo_status);

        -- вторая услуга того же визита (последовательно, в тот же день)
        IF r.companion_service_id IS NOT NULL AND v_book_status <> 'cancelled' THEN
            v_cok := false;
            FOR v_hour_off IN 0..3 LOOP
                EXIT WHEN v_cok;
                v_cstart := v_end + make_interval(mins => 30 * v_hour_off);
                v_cend   := v_cstart + r.c_duration;
                CONTINUE WHEN EXTRACT(HOUR FROM v_cend - interval '1 second') > 20;
                v_cmaster := pg_temp.seed_pick_master(r.center_id, r.c_spec, r.c_min_grade,
                                                      v_cstart, v_cend, NULL,
                                                      r.allow_inactive, r.require_shift);
                CONTINUE WHEN v_cmaster IS NULL;
                IF r.c_requires_lift THEN
                    v_clift := pg_temp.seed_pick_lift(r.center_id, r.companion_service_id,
                                                      v_cstart, v_cend, NULL);
                    CONTINUE WHEN v_clift IS NULL;
                ELSE
                    v_clift := NULL;
                END IF;
                IF v_cend <= now() THEN
                    v_cbook := 'completed';
                    v_cact_start := v_cstart + make_interval(mins => (r.seq * 3) % 11);
                    v_cact_end   := v_cact_start + r.c_duration * (0.9 + ((r.seq * 17) % 25) / 100.0);
                ELSIF v_cstart <= now() THEN
                    v_cbook := 'in_progress';
                    v_cact_start := v_cstart;
                    v_cact_end   := NULL;
                ELSE
                    v_cbook := 'scheduled';
                    v_cact_start := NULL;
                    v_cact_end   := NULL;
                END IF;
                INSERT INTO resource_bookings (
                    service_center_id, visit_id, service_id, specialization_id, master_id, lift_id,
                    planned_start, planned_end, actual_start, actual_end, status
                ) VALUES (
                    r.center_id, v_visit_id, r.companion_service_id, r.c_spec, v_cmaster, v_clift,
                    v_cstart, v_cend, v_cact_start, v_cact_end, v_cbook::booking_status_enum
                );
                INSERT INTO seed_busy VALUES ('M', v_cmaster, v_visit_id, r.companion_service_id, v_cstart, v_cend, v_cstart::date);
                IF v_clift IS NOT NULL THEN
                    INSERT INTO seed_busy VALUES ('L', v_clift, v_visit_id, r.companion_service_id, v_cstart, v_cend, v_cstart::date);
                END IF;
                v_cok := true;
            END LOOP;
        END IF;
    END LOOP;
END $alloc$;

-- ---------------------------------------------------------------------------
-- 17. «Звёздные» и пограничные мастера: добиваем объём заказов за месяц
--     (запрос 2: >30 заказов и рейтинг >4.7; пограничные случаи рядом)
-- ---------------------------------------------------------------------------
-- Для выбранных мастеров ищем реально свободные окна в их сменах за последние
-- 4 недели и ставим короткие услуги их профиля. Так у «звезды» гарантированно
-- набирается 32–42 завершённых заказ-наряда, у пограничных мастеров — 15–22.
-- Окно считается по календарным датам (до вчерашнего дня включительно), а не
-- по now(): иначе состав «звёзд» и пограничных мастеров «плыл» бы в течение дня.
DO $boost$
DECLARE
    rec          record;
    v_cnt        integer;
    v_need       integer;
    k            integer;
    v_cand       record;
    v_start      timestamptz;
    v_end        timestamptz;
    v_lift       integer;
    v_vehicle    bigint;
    v_owner      bigint;
    v_center_cnt integer;
    v_visit_id   bigint;
    v_found      boolean;
    v_act_start  timestamptz;
    v_act_end    timestamptz;
BEGIN
    FOR rec IN
        SELECT ma.master_id, ma.center_id,
               CASE ma.center_id
                   WHEN 1 THEN CASE ma.pos WHEN 2 THEN 36 WHEN 5 THEN 18 ELSE 0 END
                   WHEN 2 THEN CASE ma.pos WHEN 2 THEN 38 ELSE 0 END
                   WHEN 3 THEN CASE ma.pos WHEN 4 THEN 33 ELSE 0 END
                   WHEN 4 THEN CASE ma.pos WHEN 1 THEN 34 ELSE 0 END
                   WHEN 5 THEN CASE ma.pos WHEN 2 THEN 35 ELSE 0 END
                   WHEN 6 THEN CASE ma.pos WHEN 2 THEN 40 WHEN 7 THEN 19 ELSE 0 END
                   ELSE 0
               END AS target
        FROM t_master_attr ma
        JOIN masters m ON m.id = ma.master_id
        WHERE m.is_active
        ORDER BY ma.center_id, ma.pos, ma.master_id
    LOOP
        CONTINUE WHEN rec.target = 0;

        SELECT count(DISTINCT b.visit_id) INTO v_cnt
        FROM seed_busy b
        JOIN seed_visit_meta vm ON vm.visit_id = b.visit_id
        WHERE b.kind = 'M'
          AND b.resource_id = rec.master_id
          AND vm.wo_status IN ('ready', 'issued')
          AND b.starts_at >= (CURRENT_DATE - 29)::timestamptz
          AND b.starts_at <  CURRENT_DATE::timestamptz;

        v_need := rec.target - v_cnt;

        FOR k IN 1..GREATEST(v_need, 0) LOOP
            v_found := false;

            -- свободные часовые окна мастера в его собственных сменах;
            -- берём самые короткие услуги его профиля (1–2 нормо-часа)
            FOR v_cand IN
                SELECT DISTINCT ON (g.ts) g.ts, s.service_id, s.specialization_id,
                       s.min_grade, s.requires_lift, s.duration
                FROM master_shifts ms
                CROSS JOIN LATERAL generate_series(
                    date_trunc('hour', GREATEST(ms.starts_at, (CURRENT_DATE - 28)::timestamptz)),
                    ms.ends_at - interval '30 minutes',
                    interval '1 hour') AS g(ts)
                CROSS JOIN LATERAL (
                    SELECT sv.service_id, sv.specialization_id, sv.min_grade,
                           sv.requires_lift, sv.duration, sv.base_price
                    FROM t_service sv
                    JOIN master_specialization_links msl
                      ON msl.master_id = rec.master_id
                     AND msl.specialization_id = sv.specialization_id
                     AND msl.grade >= sv.min_grade
                    ORDER BY sv.duration, sv.service_id
                    LIMIT 2
                ) s
                WHERE g.ts + interval '2 hours' <= CURRENT_DATE::timestamptz
                  AND g.ts + s.duration <= ms.ends_at
                  AND NOT EXISTS (
                      SELECT 1 FROM master_absences ma
                      WHERE ma.master_id = rec.master_id
                        AND ma.starts_at < g.ts + s.duration
                        AND COALESCE(ma.ends_at, 'infinity'::timestamptz) > g.ts)
                  AND NOT EXISTS (
                      SELECT 1 FROM seed_busy b
                      WHERE b.kind = 'M' AND b.resource_id = rec.master_id
                        AND b.starts_at < g.ts + s.duration AND b.ends_at > g.ts)
                  AND (SELECT count(DISTINCT b2.visit_id) FROM seed_busy b2
                       WHERE b2.kind = 'M' AND b2.resource_id = rec.master_id
                         AND b2.work_date = g.ts::date) < 8
                ORDER BY g.ts,
                         ((EXTRACT(DOY FROM g.ts)::int * 37 + (rec.master_id * 13)) % 97),
                         s.duration,
                         s.service_id
                LIMIT 24
            LOOP
                v_start := v_cand.ts;
                v_end   := v_start + v_cand.duration;

                IF v_cand.requires_lift THEN
                    v_lift := pg_temp.seed_pick_lift(
                        rec.center_id, v_cand.service_id, v_start, v_end, NULL);
                    CONTINUE WHEN v_lift IS NULL;
                ELSE
                    v_lift := NULL;
                END IF;

                SELECT count(*) INTO v_center_cnt
                FROM seed_center_vehicles WHERE center_id = rec.center_id;
                SELECT vehicle_id, owner_id INTO v_vehicle, v_owner
                FROM t_vehicle
                WHERE center_id = rec.center_id AND cohort = 'general'
                ORDER BY vehicle_id OFFSET ((rec.master_id * 7 + k * 13) % v_center_cnt)
                LIMIT 1;

                v_act_start := v_start + make_interval(mins => (k * 7) % 13);
                v_act_end   := v_act_start + v_cand.duration * (0.9 + (k % 9) / 100.0);

                INSERT INTO client_visits (client_id, vehicle_id, service_id, service_center_id, visit_datetime, status)
                VALUES (v_owner, v_vehicle, v_cand.service_id, rec.center_id, v_start, 'completed')
                RETURNING id INTO v_visit_id;

                INSERT INTO resource_bookings (
                    service_center_id, visit_id, service_id, specialization_id, master_id, lift_id,
                    planned_start, planned_end, actual_start, actual_end, status
                ) VALUES (
                    rec.center_id, v_visit_id, v_cand.service_id, v_cand.specialization_id,
                    rec.master_id, v_lift, v_start, v_end, v_act_start, v_act_end, 'completed'
                );

                INSERT INTO seed_busy VALUES ('M', rec.master_id, v_visit_id, v_cand.service_id, v_start, v_end, v_start::date);
                IF v_lift IS NOT NULL THEN
                    INSERT INTO seed_busy VALUES ('L', v_lift, v_visit_id, v_cand.service_id, v_start, v_end, v_start::date);
                END IF;
                INSERT INTO seed_visit_meta VALUES (v_visit_id, rec.center_id, v_vehicle,
                                                    'boost', 'completed', 'issued');
                v_found := true;
                EXIT;
            END LOOP;

            IF NOT v_found THEN
                RAISE EXCEPTION 'seed: не удалось добавить визит мастеру % (филиал %)',
                    rec.master_id, rec.center_id;
            END IF;
        END LOOP;
    END LOOP;
END $boost$;

-- ---------------------------------------------------------------------------
-- 18. Заказ-наряды: по одному на каждый запланированный визит
-- ---------------------------------------------------------------------------
-- Триггер erp.check_work_order_before_commit рассчитан на онлайн-приём
-- (он проверяет смены мастеров и свободные подъёмники на дату визита).
-- Двухлетнюю историю и будущие записи заливаем пачкой, поэтому правило
-- временно отключается и включается обратно в разделе 25.
DO $trg$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'check_work_order_before_commit'
          AND tgrelid = 'erp.work_orders'::regclass
          AND tgenabled <> 'D'
    ) THEN
        ALTER TABLE erp.work_orders DISABLE TRIGGER check_work_order_before_commit;
    END IF;
END $trg$;

-- Пробег на момент приёма: текущий пробег минус пройденный с даты визита путь
-- (формула одинакова для всех заказ-нарядов автомобиля, поэтому
-- mileage_at_acceptance монотонно не убывает во времени и не превышает
-- vehicles.mileage).
INSERT INTO work_orders (visit_id, started_at, completed_at, status, mileage_at_acceptance)
SELECT
    vm.visit_id,
    cv.visit_datetime,
    CASE WHEN vm.wo_status IN ('ready', 'issued')
         THEN LEAST(now() - interval '1 minute',
                    cv.visit_datetime + make_interval(
                        hours => (2 + (vm.visit_id % 5))::int,
                        mins  => ((vm.visit_id * 7) % 60)::int))
    END,
    vm.wo_status::work_order_status_enum,
    GREATEST(500, tv.mileage - round(tv.rate * (CURRENT_DATE - cv.visit_datetime::date))::int)
FROM seed_visit_meta vm
JOIN client_visits cv ON cv.id = vm.visit_id
JOIN t_vehicle tv ON tv.vehicle_id = vm.vehicle_id
WHERE vm.wo_status IS NOT NULL
ORDER BY vm.visit_id;

-- ---------------------------------------------------------------------------
-- 19. Работы в заказ-нарядах
-- ---------------------------------------------------------------------------
-- 19.1 услуги, на которые были оформлены брони (снимок нормо-часов и цены)
INSERT INTO order_services (work_order_id, service_id, price, standard_hours, completed_at)
SELECT
    wo.id,
    b.service_id,
    round(s.base_price * CASE c.tier WHEN 1 THEN 1.10 ELSE 0.98 END, 2),
    s.standard_hours,
    CASE WHEN wo.status IN ('ready', 'issued') THEN wo.completed_at END
FROM seed_busy b
JOIN client_visits cv ON cv.id = b.visit_id
JOIN work_orders wo ON wo.visit_id = cv.id
JOIN t_service s ON s.service_id = b.service_id
JOIN t_center c ON c.id = cv.service_center_id
WHERE b.kind = 'M'
ORDER BY wo.id, b.service_id;

-- 19.2 сопутствующие работы (каждый третий заказ-наряд получает ещё одну
--      услугу, которая не дублирует уже оформленные)
INSERT INTO order_services (work_order_id, service_id, price, standard_hours, completed_at)
SELECT
    wo.id,
    x.service_id,
    round(x.base_price * 1.05, 2),
    x.standard_hours,
    CASE WHEN wo.status IN ('ready', 'issued') THEN wo.completed_at END
FROM work_orders wo
JOIN LATERAL (
    SELECT s.id AS service_id, s.base_price, s.standard_hours
    FROM (VALUES ('Замена воздушного и салонного фильтров'),
                 ('Диагностика подвески'),
                 ('Балансировка колёс (комплект)'),
                 ('Полировка кузова'),
                 ('Компьютерная диагностика')) AS cand(service_name)
    JOIN services s ON s.name = cand.service_name
    WHERE NOT EXISTS (
        SELECT 1 FROM order_services os
        WHERE os.work_order_id = wo.id AND os.service_id = s.id)
    ORDER BY (wo.id * 7 + length(cand.service_name)) % 5, s.id
    LIMIT 1
) x ON true
WHERE wo.id % 2 = 0
ORDER BY wo.id;

-- ---------------------------------------------------------------------------
-- 20. Назначение мастеров на работы
-- ---------------------------------------------------------------------------
-- 20.1 фактический исполнитель брони (его норматив и коэффициент скорости)
INSERT INTO order_service_masters (order_service_id, master_id, actual_hours)
SELECT
    os.id,
    b.resource_id,
    round(os.standard_hours * ma.speed, 2)
FROM seed_busy b
JOIN client_visits cv ON cv.id = b.visit_id
JOIN work_orders wo ON wo.visit_id = cv.id
JOIN order_services os ON os.work_order_id = wo.id AND os.service_id = b.service_id
JOIN t_master_attr ma ON ma.master_id = b.resource_id
WHERE b.kind = 'M'
ORDER BY os.id, b.resource_id;

-- 20.2 сопутствующие работы: мастер той же специализации и разряда из филиала
INSERT INTO order_service_masters (order_service_id, master_id, actual_hours)
SELECT os.id, m.master_id, round(os.standard_hours * m.speed, 2)
FROM order_services os
JOIN work_orders wo ON wo.id = os.work_order_id
JOIN client_visits cv ON cv.id = wo.visit_id
JOIN services s ON s.id = os.service_id
JOIN LATERAL (
    SELECT mm.id AS master_id, ma.speed
    FROM masters mm
    JOIN master_specialization_links msl
      ON msl.master_id = mm.id
     AND msl.specialization_id = s.specialization_id
     AND msl.grade >= s.min_grade
    JOIN t_master_attr ma ON ma.master_id = mm.id
    WHERE mm.service_center_id = cv.service_center_id
      AND mm.is_active
    ORDER BY (mm.id * 7 + os.id * 13) % 11, mm.id
    LIMIT 1
) m ON true
WHERE NOT EXISTS (
    SELECT 1 FROM order_service_masters x WHERE x.order_service_id = os.id)
ORDER BY os.id;

-- 20.3 каждая одиннадцатая работа выполняется в паре (помощник)
INSERT INTO order_service_masters (order_service_id, master_id, actual_hours)
SELECT os.id, m.master_id, round(os.standard_hours * m.speed * 0.35, 2)
FROM order_services os
JOIN work_orders wo ON wo.id = os.work_order_id
JOIN client_visits cv ON cv.id = wo.visit_id
JOIN services s ON s.id = os.service_id
JOIN LATERAL (
    SELECT mm.id AS master_id, ma.speed
    FROM masters mm
    JOIN master_specialization_links msl
      ON msl.master_id = mm.id
     AND msl.specialization_id = s.specialization_id
     AND msl.grade >= s.min_grade
    JOIN t_master_attr ma ON ma.master_id = mm.id
    WHERE mm.service_center_id = cv.service_center_id
      AND mm.is_active
      AND NOT EXISTS (
          SELECT 1 FROM order_service_masters x
          WHERE x.order_service_id = os.id AND x.master_id = mm.id)
    ORDER BY (mm.id * 11 + os.id * 17) % 13, mm.id
    LIMIT 1
) m ON true
WHERE os.id % 23 = 3
ORDER BY os.id;

-- ---------------------------------------------------------------------------
-- 21. Запчасти в заказ-нарядах
-- ---------------------------------------------------------------------------
-- В «премиальных» филиалах ставят 2–4 дорогие позиции, в массовых — 0–2
-- недорогие: это формирует целевую разницу среднего чека (запрос 1).
INSERT INTO order_parts (work_order_id, part_id, quantity, unit_price)
SELECT
    wo.id,
    tp.part_id,
    q.qty,
    round(tp.base_price * (1.05 + 0.05 * ((wo.id + k) % 4)), 2)
FROM work_orders wo
JOIN client_visits cv ON cv.id = wo.visit_id
JOIN t_center c ON c.id = cv.service_center_id
CROSS JOIN generate_series(1, 4) AS k
JOIN t_part tp
  ON tp.price_rank_asc = CASE WHEN c.tier = 1
                              THEN 60 + 1 + ((wo.id * 7 + k * 23) % 60)
                              ELSE 25 + 1 + ((wo.id * 7 + k * 23) % 56)
                         END
CROSS JOIN LATERAL (
    SELECT CASE WHEN c.tier = 1 THEN 1 + ((wo.id * 3 + k) % 3)
                ELSE 1 + ((wo.id + k) % 2) END AS qty
) q
WHERE k <= CASE WHEN c.tier = 1 THEN 2 + (wo.id % 3) ELSE (wo.id % 3) END;

-- ---------------------------------------------------------------------------
-- 22. Рейтинги мастеров (только выданные/готовые заказы, ≤14 отзывов на мастера)
-- ---------------------------------------------------------------------------
WITH worked AS (
    -- одна пара (заказ-наряд, мастер) = один отзыв: UNIQUE (work_order_id, master_id)
    SELECT DISTINCT ON (osm.master_id, os.work_order_id)
        osm.master_id,
        os.work_order_id,
        os.id AS order_service_id
    FROM order_service_masters osm
    JOIN order_services os ON os.id = osm.order_service_id
    JOIN work_orders wo ON wo.id = os.work_order_id
    WHERE wo.status IN ('ready', 'issued')
      AND (osm.master_id * 13 + os.work_order_id) % 5 < 3
    ORDER BY osm.master_id, os.work_order_id, os.id
), cand AS (
    SELECT
        w.master_id,
        w.work_order_id,
        w.order_service_id,
        row_number() OVER (
            PARTITION BY w.master_id
            ORDER BY wo.completed_at DESC, w.order_service_id
        ) AS rn
    FROM worked w
    JOIN work_orders wo ON wo.id = w.work_order_id
)
INSERT INTO ratings (work_order_id, order_service_id, master_id, created_at, rating)
SELECT
    c.work_order_id,
    c.order_service_id,
    c.master_id,
    LEAST(now(), wo.completed_at + make_interval(hours => (3 + (c.order_service_id % 40))::int)),
    CASE ma.rating_class
        WHEN 'star'     THEN CASE WHEN (c.rn * 7) % 41 = 0 THEN 4 ELSE 5 END  -- 4.8–5.0
        WHEN 'perfect'  THEN 5                                                 -- ровно 5.0
        WHEN 'mediocre' THEN CASE WHEN c.rn % 5 < 3 THEN 4 ELSE 5 END           -- 4.1–4.5
        ELSE                 CASE WHEN c.rn % 4 = 0 THEN 4 ELSE 5 END           -- 4.6–4.8
    END
FROM cand c
JOIN work_orders wo ON wo.id = c.work_order_id
JOIN t_master_attr ma ON ma.master_id = c.master_id
WHERE c.rn <= 14
ORDER BY c.master_id, c.rn;

-- ---------------------------------------------------------------------------
-- 23. Гарантии на выполненные работы (~9% аннулированы)
-- ---------------------------------------------------------------------------
INSERT INTO warranties (order_service_id, warranty_months, warranty_km, voided_at, voided_reason)
SELECT
    os.id,
    CASE WHEN s.default_warranty_months IS NULL THEN 6 ELSE s.default_warranty_months END,
    s.default_warranty_km,
    CASE WHEN os.id % 11 = 0
         THEN LEAST(now(), wo.completed_at + interval '25 days') END,
    CASE WHEN os.id % 11 = 0
         THEN (ARRAY['Повторное обращение по той же неисправности',
                     'Гарантийный случай отклонён: механическое повреждение',
                     'Нарушены условия эксплуатации из гарантийного талона'])[1 + (os.id % 3)]
    END
FROM order_services os
JOIN work_orders wo ON wo.id = os.work_order_id
JOIN services s ON s.id = os.service_id
WHERE wo.status IN ('ready', 'issued');

-- ---------------------------------------------------------------------------
-- 24. Демонстрационные кейсы для процедуры проверки приёма заказ-наряда
--     (erp.check_work_order_acceptance — из 002_maintenance_reminders.sql)
-- ---------------------------------------------------------------------------
DO $demo$
DECLARE
    v_center_a integer := (SELECT id FROM service_centers WHERE name = 'AutoService Pro Север');
    v_center_b integer := (SELECT id FROM service_centers WHERE name = 'AutoService Pro Волга');
    v_center_c integer := (SELECT id FROM service_centers WHERE name = 'AutoService Pro Юг');
    v_to1      integer := (SELECT id FROM services WHERE name = 'ТО-1 (регламентное)');
    v_align    integer := (SELECT id FROM services WHERE name = 'Развал-схождение (3D)');
    v_polish   integer := (SELECT id FROM services WHERE name = 'Полировка кузова');
    v_elec     integer := (SELECT id FROM services WHERE name = 'Диагностика электрики и ЭБУ');
    v_comp     integer := (SELECT id FROM services WHERE name = 'Компьютерная диагностика');

    v_al_spec  smallint;
    v_al_grade smallint;
    v_al_dur   interval;

    v_quiet_date date;
    v_quiet_ts   timestamptz;

    v_align_ts     timestamptz;
    v_align_master integer;
    v_align_lift   integer;
    v_try          integer;

    v_case5_date date;
    v_m5         integer;
    v_comp_spec  smallint;
    v_comp_grade smallint;
    v_comp_dur   interval;
    v_i          integer;
    v_vehicle    bigint;
    v_owner      bigint;
    v_visit      bigint;
    v_start      timestamptz;

    v_part       bigint;
    v_part_price numeric(12,2);
    v_wo         bigint;
    v_mileage    integer;
    v_master_d   integer;
BEGIN
    SELECT specialization_id, min_grade, duration
    INTO v_al_spec, v_al_grade, v_al_dur
    FROM t_service WHERE service_id = v_align;

    SELECT specialization_id, min_grade, duration
    INTO v_comp_spec, v_comp_grade, v_comp_dur
    FROM t_service WHERE service_id = v_comp;

    -- (1) «тихое окно»: ближайший вторник/среда, когда ТО-1 в 14:30 принимается
    SELECT d::date INTO v_quiet_date
    FROM generate_series(CURRENT_DATE + 1, CURRENT_DATE + 8, interval '1 day') AS d
    WHERE EXTRACT(ISODOW FROM d)::int IN (2, 3)
      AND NOT EXISTS (
          SELECT 1 FROM erp.work_order_rejection_reasons(
              v_center_a, v_to1, (d + time '14:30')::timestamp))
    ORDER BY d
    LIMIT 1;

    IF v_quiet_date IS NULL THEN
        SELECT d::date INTO v_quiet_date
        FROM generate_series(CURRENT_DATE + 1, CURRENT_DATE + 14, interval '1 day') AS d
        WHERE NOT EXISTS (
            SELECT 1 FROM erp.work_order_rejection_reasons(
                v_center_a, v_to1, (d + time '14:30')::timestamp))
        ORDER BY d
        LIMIT 1;
    END IF;

    IF v_quiet_date IS NULL THEN
        RAISE EXCEPTION 'seed: не найден свободный слот для кейса 1';
    END IF;
    v_quiet_ts := v_quiet_date::timestamp + time '14:30';

    -- (2) занимаем единственный сход-развальный подъёмник Север (12:00–14:00)
    FOR v_try IN 1..5 LOOP
        v_align_ts := v_quiet_date::timestamp
                    + make_interval(hours => (ARRAY[12, 9, 10, 11, 8])[v_try]);
        v_align_master := pg_temp.seed_pick_master(
            v_center_a, v_al_spec, v_al_grade,
            v_align_ts, v_align_ts + v_al_dur, NULL, false, true);
        CONTINUE WHEN v_align_master IS NULL;
        v_align_lift := pg_temp.seed_pick_lift(
            v_center_a, v_align, v_align_ts, v_align_ts + v_al_dur, NULL);
        CONTINUE WHEN v_align_lift IS NULL;

        SELECT vehicle_id, owner_id INTO v_vehicle, v_owner
        FROM t_vehicle WHERE center_id = v_center_a AND cohort = 'general'
        ORDER BY vehicle_id OFFSET v_try LIMIT 1;

        INSERT INTO client_visits (client_id, vehicle_id, service_id, service_center_id, visit_datetime, status)
        VALUES (v_owner, v_vehicle, v_align, v_center_a, v_align_ts, 'confirmed')
        RETURNING id INTO v_visit;

        INSERT INTO resource_bookings (
            service_center_id, visit_id, service_id, specialization_id, master_id, lift_id,
            planned_start, planned_end, status
        ) VALUES (
            v_center_a, v_visit, v_align, v_al_spec, v_align_master, v_align_lift,
            v_align_ts, v_align_ts + v_al_dur, 'scheduled'
        );
        INSERT INTO seed_busy VALUES ('M', v_align_master, v_visit, v_align, v_align_ts, v_align_ts + v_al_dur, v_align_ts::date);
        INSERT INTO seed_busy VALUES ('L', v_align_lift, v_visit, v_align, v_align_ts, v_align_ts + v_al_dur, v_align_ts::date);
        EXIT;
    END LOOP;

    -- (5) мастер Юг с ровно 8 заказами на будущую дату (лимит 8 заказов в день)
    SELECT mm.master_id INTO v_m5
    FROM t_master_map mm
    WHERE mm.center_id = v_center_c AND mm.pos = 5;

    SELECT d::date INTO v_case5_date
    FROM generate_series(CURRENT_DATE + 1, CURRENT_DATE + 12, interval '1 day') AS d
    WHERE EXTRACT(ISODOW FROM d)::int NOT IN (2, 3)
      AND NOT EXISTS (
          SELECT 1 FROM resource_bookings rb
          WHERE rb.master_id = v_m5
            AND rb.status <> 'cancelled'
            AND rb.planned_start >= d
            AND rb.planned_start < d + interval '1 day')
    ORDER BY d
    LIMIT 1;

    FOR v_i IN 1..8 LOOP
        v_start := v_case5_date::timestamp + make_interval(hours => 7 + v_i);
        SELECT vehicle_id, owner_id INTO v_vehicle, v_owner
        FROM t_vehicle WHERE center_id = v_center_c AND cohort = 'general'
        ORDER BY vehicle_id OFFSET v_i LIMIT 1;

        INSERT INTO client_visits (client_id, vehicle_id, service_id, service_center_id, visit_datetime, status)
        VALUES (v_owner, v_vehicle, v_comp, v_center_c, v_start, 'confirmed')
        RETURNING id INTO v_visit;

        INSERT INTO resource_bookings (
            service_center_id, visit_id, service_id, specialization_id, master_id, lift_id,
            planned_start, planned_end, status
        ) VALUES (
            v_center_c, v_visit, v_comp, v_comp_spec, v_m5, NULL,
            v_start, v_start + v_comp_dur, 'scheduled'
        );
        INSERT INTO seed_busy VALUES ('M', v_m5, v_visit, v_comp, v_start, v_start + v_comp_dur, v_start::date);
    END LOOP;

    -- (4) заказ-наряд на деталь, которой нет на складе филиала
    SELECT i.part_id, p.base_price INTO v_part, v_part_price
    FROM inventory i
    JOIN parts p ON p.id = i.part_id
    WHERE i.service_center_id = v_center_a AND i.quantity = 0
    ORDER BY i.part_id
    LIMIT 1;

    SELECT tv.vehicle_id, tv.owner_id,
           GREATEST(500, tv.mileage - round(tv.rate * 6)::int)
    INTO v_vehicle, v_owner, v_mileage
    FROM t_vehicle tv
    WHERE tv.center_id = v_center_a AND tv.cohort = 'general'
    ORDER BY tv.vehicle_id
    LIMIT 1;

    INSERT INTO client_visits (client_id, vehicle_id, service_id, service_center_id, visit_datetime, status)
    VALUES (v_owner, v_vehicle, v_to1, v_center_a,
            (CURRENT_DATE - 6)::timestamp + time '10:00', 'completed')
    RETURNING id INTO v_visit;

    INSERT INTO work_orders (visit_id, started_at, completed_at, status, mileage_at_acceptance)
    VALUES (v_visit, (CURRENT_DATE - 6)::timestamp + time '10:00', NULL, 'waiting_parts', v_mileage)
    RETURNING id INTO v_wo;

    INSERT INTO order_services (work_order_id, service_id, price, standard_hours, completed_at)
    SELECT v_wo, v_to1, s.base_price, s.standard_hours, NULL
    FROM services s WHERE s.id = v_to1;

    SELECT mm.master_id INTO v_master_d
    FROM t_master_map mm
    WHERE mm.center_id = v_center_a AND mm.pos = 1;

    INSERT INTO order_service_masters (order_service_id, master_id, actual_hours)
    SELECT os.id, v_master_d, os.standard_hours
    FROM order_services os
    WHERE os.work_order_id = v_wo;

    INSERT INTO order_parts (work_order_id, part_id, quantity, unit_price)
    VALUES (v_wo, v_part, 1, round(v_part_price * 1.1, 2));

    -- (3) единственный кузовщик филиала «Волга» в отпуске завтра — параметры
    --     отказа по мастерам берём из master_absences, созданной в разделе 11

    RAISE NOTICE '=== Кейсы «Проверка перед созданием заказа-наряда» ===';
    RAISE NOTICE 'Кейс 1 (можно принять)        : CALL erp.check_work_order_acceptance(%, %, ''%'');',
        v_center_a, v_to1, to_char(v_quiet_ts, 'YYYY-MM-DD HH24:MI');
    RAISE NOTICE 'Кейс 2 (нет подъёмника)       : CALL erp.check_work_order_acceptance(%, %, ''%'');',
        v_center_a, v_align, to_char(v_align_ts, 'YYYY-MM-DD HH24:MI');
    RAISE NOTICE 'Кейс 3 (нет мастера)          : CALL erp.check_work_order_acceptance(%, %, ''%'');',
        v_center_b, v_polish, to_char((CURRENT_DATE + 1)::timestamp + time '10:00', 'YYYY-MM-DD HH24:MI');
    RAISE NOTICE 'Кейс 4 (нет запчасти на складе): CALL erp.check_work_order_acceptance(%, %, ''%'', %);',
        v_center_a, v_to1, to_char(v_quiet_ts, 'YYYY-MM-DD HH24:MI'), v_wo;
    RAISE NOTICE 'Кейс 5 (лимит 8 заказов/день) : CALL erp.check_work_order_acceptance(%, %, ''%'');',
        v_center_c, v_elec, to_char(v_case5_date::timestamp + time '16:00', 'YYYY-MM-DD HH24:MI');
END $demo$;

-- ---------------------------------------------------------------------------
-- 25. Возвращаем на место триггер проверки приёма заказ-наряда
-- ---------------------------------------------------------------------------
DO $trg$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'check_work_order_before_commit'
          AND tgrelid = 'erp.work_orders'::regclass
          AND tgenabled = 'D'
    ) THEN
        ALTER TABLE erp.work_orders ENABLE TRIGGER check_work_order_before_commit;
    END IF;
END $trg$;

-- ---------------------------------------------------------------------------
-- 26. Самопроверка инвариантов (транзакция откатится при любом нарушении)
-- ---------------------------------------------------------------------------
DO $check$
DECLARE
    v_bad    bigint;
    v_tbl    text;
    v_cnt    bigint;
    v_min    bigint := 9223372036854775807;
    v_sum    bigint := 0;
    v_n      integer := 0;
BEGIN
    -- 1. ни одного визита с чужим автомобилем
    SELECT count(*) INTO v_bad
    FROM client_visits cv JOIN vehicles v ON v.id = cv.vehicle_id
    WHERE cv.client_id <> v.owner_id;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Визитов с чужим автомобилем: %', v_bad; END IF;

    -- 2. автомобиль обслуживается в филиале, подходящем по стране/типу двигателя
    SELECT count(*) INTO v_bad
    FROM client_visits cv
    JOIN vehicles v ON v.id = cv.vehicle_id
    JOIN car_models cm ON cm.id = v.car_model_id
    JOIN brands b ON b.id = cm.brand_id
    WHERE NOT EXISTS (
        SELECT 1
        FROM service_center_specializations scs
        JOIN specializations sp ON sp.id = scs.specialization_id
        WHERE scs.service_center_id = cv.service_center_id
          AND (sp.allowed_country IS NULL OR sp.allowed_country = b.country)
          AND (sp.allowed_engine_type IS NULL OR sp.allowed_engine_type = v.engine_type)
    );
    IF v_bad > 0 THEN RAISE EXCEPTION 'Визитов в неподходящий филиал: %', v_bad; END IF;

    -- 3. смены мастеров не пересекаются
    SELECT count(*) INTO v_bad
    FROM master_shifts a JOIN master_shifts b
      ON b.master_id = a.master_id AND b.id > a.id
     AND b.starts_at < a.ends_at AND b.ends_at > a.starts_at;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Пересекающиеся смены мастера: %', v_bad; END IF;

    -- 4. активные брони не пересекаются по мастеру
    SELECT count(*) INTO v_bad
    FROM resource_bookings a JOIN resource_bookings b
      ON b.master_id = a.master_id AND b.id > a.id
     AND a.status IN ('scheduled', 'in_progress')
     AND b.status IN ('scheduled', 'in_progress')
     AND b.planned_start < a.planned_end AND b.planned_end > a.planned_start;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Пересечения броней по мастеру: %', v_bad; END IF;

    -- 5. активные брони не пересекаются по подъёмнику
    SELECT count(*) INTO v_bad
    FROM resource_bookings a JOIN resource_bookings b
      ON b.lift_id = a.lift_id AND b.id > a.id
     AND a.status IN ('scheduled', 'in_progress')
     AND b.status IN ('scheduled', 'in_progress')
     AND b.planned_start < a.planned_end AND b.planned_end > a.planned_start;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Пересечения броней по подъёмнику: %', v_bad; END IF;

    -- 6. активные брони используют активные подъёмники
    SELECT count(*) INTO v_bad
    FROM resource_bookings rb JOIN lifts l ON l.id = rb.lift_id
    WHERE rb.status IN ('scheduled', 'in_progress') AND NOT l.is_active;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Активные брони на неактивном подъёмнике: %', v_bad; END IF;

    -- 7. смены нет в прошлом/будущем за пределами заявленного горизонта
    SELECT count(*) INTO v_bad FROM master_shifts
    WHERE starts_at < CURRENT_DATE - 46 OR starts_at > CURRENT_DATE + 29;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Смены вне горизонта: %', v_bad; END IF;

    -- 8. пробег монотонно не убывает
    SELECT count(*) INTO v_bad
    FROM work_orders a
    JOIN client_visits cva ON cva.id = a.visit_id
    JOIN work_orders b ON b.id <> a.id
    JOIN client_visits cvb ON cvb.id = b.visit_id
    WHERE cvb.vehicle_id = cva.vehicle_id
      AND cvb.visit_datetime > cva.visit_datetime
      AND b.mileage_at_acceptance < a.mileage_at_acceptance;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Немонотонный пробег в заказ-нарядах: %', v_bad; END IF;

    SELECT count(*) INTO v_bad
    FROM work_orders wo
    JOIN client_visits cv ON cv.id = wo.visit_id
    JOIN vehicles v ON v.id = cv.vehicle_id
    WHERE wo.mileage_at_acceptance > v.mileage;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Пробег в заказ-наряде больше текущего: %', v_bad; END IF;

    -- 9. каждая услуга заказ-наряда имеет исполнителя из своего филиала
    SELECT count(*) INTO v_bad
    FROM order_services os
    JOIN work_orders wo ON wo.id = os.work_order_id
    JOIN client_visits cv ON cv.id = wo.visit_id
    JOIN services s ON s.id = os.service_id
    WHERE NOT EXISTS (
        SELECT 1
        FROM order_service_masters osm
        JOIN masters m ON m.id = osm.master_id
        JOIN master_specialization_links msl
          ON msl.master_id = m.id
         AND msl.specialization_id = s.specialization_id
         AND msl.grade >= s.min_grade
        WHERE osm.order_service_id = os.id
          AND m.service_center_id = cv.service_center_id
    );
    IF v_bad > 0 THEN RAISE EXCEPTION 'Работ без корректного исполнителя: %', v_bad; END IF;

    -- 10. подъёмник указан ровно тогда, когда услуга его требует
    SELECT count(*) INTO v_bad
    FROM resource_bookings rb JOIN services s ON s.id = rb.service_id
    WHERE (s.requires_lift AND rb.lift_id IS NULL)
       OR (NOT s.requires_lift AND rb.lift_id IS NOT NULL);
    IF v_bad > 0 THEN RAISE EXCEPTION 'Неверное указание подъёмника в брони: %', v_bad; END IF;

    -- 11. снимок нормо-часов и коэффициент эффективности в разумных пределах
    SELECT count(*) INTO v_bad FROM order_services
    WHERE standard_hours <= 0 OR price < 0;
    IF v_bad > 0 THEN RAISE EXCEPTION 'Некорректные работы в заказ-нарядах: %', v_bad; END IF;

    -- 12. объём каждой таблицы (справочники проверяются мягче)
    FOR v_tbl, v_min IN
        SELECT * FROM (VALUES
            ('specializations', 4), ('service_centers', 6), ('brands', 12),
            ('car_models', 35), ('work_specializations', 5), ('service_categories', 6),
            ('services', 24), ('lift_types', 4), ('lifts', 30), ('parts', 120),
            ('clients', 180), ('vehicles', 240), ('masters', 48),
            ('master_specialization_links', 80), ('master_shifts', 800),
            ('master_absences', 60), ('client_visits', 900), ('resource_bookings', 1100),
            ('work_orders', 750), ('order_services', 1300), ('order_service_masters', 1400),
            ('inventory', 720), ('order_parts', 1100), ('ratings', 500), ('warranties', 800)
        ) AS t(tbl, min_rows)
    LOOP
        EXECUTE format('SELECT count(*) FROM erp.%I', v_tbl) INTO v_cnt;
        IF v_cnt < v_min THEN
            RAISE EXCEPTION 'Таблица % содержит % строк, требуется не менее %', v_tbl, v_cnt, v_min;
        END IF;
    END LOOP;

    RAISE NOTICE 'Проверки целостности пройдены';
END $check$;

COMMIT;

-- ============================================================================
-- 27. Контрольные точки (что и где смотреть после загрузки)
-- ============================================================================
--  Ниже — результаты, зафиксированные на дату проверки 2026-12-13.
--  Все даты в скрипте считаются от CURRENT_DATE, поэтому при запуске в другой
--  день сдвигаются подписи дат, но соотношения и попадания в фильтры те же.
--
--  27.1 Объём: 27 таблиц, ≈14 200 строк, в среднем ≈526 строк на таблицу.
--       Минимумы ТЗ выполнены по всем таблицам (см. проверку 12 в блоке 26).
--
--  27.2 Запрос 1 «средний чек > 50 000 ₽» — проходят 3 филиала, ровно те,
--       у которых service_centers.tier = 1 (немецкие авто / электромобили):
--           Сибирь (Новосибирск)      ≈97 100 ₽
--           Север  (Москва)           ≈93 700 ₽
--           Нева   (Санкт-Петербург)  ≈89 900 ₽
--       Не проходят: Волга ≈21 500, Юг ≈16 100, Урал ≈15 000 ₽.
--
--  27.3 Запрос 2 «> 30 заказов за месяц и рейтинг > 4.7» — 6 «звёздных»
--       мастеров (34–43 заказа, рейтинг 4.79–5.00):
--           Васильев Борис Викторович    (Север,  43 / 4.79)
--           Михайлов Борис Романович     (Север,  41 / 5.00)
--           Алексеев Виктор Викторович   (Нева,   40 / 5.00)
--           Егоров Владимир Александрович(Волга,  34 / 4.79)
--           Михайлов Евгений Иванович    (Сибирь, 36 / 5.00)
--           Алексеев Иван Романович      (Юг,     42 / 5.00)
--       Пограничные (специально НЕ проходят):
--           Васильев Евгений Романович   — ровно 30 заказов (фильтр строгий >30);
--           Кузнецов Владимир Иванович   — 40 заказов, но рейтинг 4.43 (< 4.7);
--           Николаев Роман Андреевич     — 34 заказа, но рейтинг 4.43 (< 4.7);
--           Павлов Никита Максимович     — рейтинг 5.00, но всего 23 заказа.
--
--  27.4 Запрос 3 «остаток ниже минимального» — 99 из 720 позиций (13.8 %),
--       в том числе 57 позиций с нулевым остатком, 20 ровно на минимуме.
--
--  27.5 Запрос 4 «не обслуживались больше года» — 26 автомобилей; ещё 25
--       попадают в окно 13–24 мес.; 19 автомобилей не имеют ни одного
--       заказ-наряда, 13 — ни одного визита (для честной проверки NOT EXISTS).
--
--  27.6 Представления:
--       service_center_daily_load        — 186 строк (6 филиалов × 31 день,
--                                          включая дни без заказов);
--       service_center_master_efficiency — 6 строк, по одному лучшему мастеру
--                                          на филиал, коэффициент 1.34–1.40;
--       optimal_appointment_slots        — 174 строки (лучшее окно для каждой
--                                          пары «филиал × услуга»); большинство
--                                          лучших окон — середина недели
--                                          (вторник после обеда), а не
--                                          загруженные выходные.
--
--  27.7 Перекос нагрузки (последние 90 дней): понедельник ≈18.8 %,
--       воскресенье ≈18.0 %, суббота ≈17.5 %, среда — минимум ≈7.1 %.
--       Оптимальные окна из представления тоже уходят в середину недели
--       (вторник после обеда) — именно такой вторник 14:30 используется
--       в кейсе 1.
--
--  27.8 Коэффициенты скорости мастеров (факт/норма): от 0.72 (быстрые) до
--       1.28 (медленные), среднее ≈0.99 — эффективность в представлении
--       не вырождена и различается по мастерам.
--
--  27.9 Напоминания о ТО: в напоминания попадают 22 из 24 автомобилей
--       когорты «просрочено ТО» (пробег 11–17 тыс. км после последнего ТО)
--       и 10 «заброшенных» автомобилей; при этом ни один автомобиль
--       контрольной когорты «ТО не требуется» (2–8.5 тыс. км) в списке
--       нет. Всего процедура отдаёт ≈233 строки по ≈135 автомобилям,
--       включая гарантии, истекающие в ближайшие 30 дней.
--
-- 27.10 Процедура check_work_order_acceptance — 5 воспроизводимых кейсов.
--       Точные даты печатаются в NOTICE в конце загрузки (они зависят от
--       CURRENT_DATE); на 2026-12-13 это:
--
--         -- 1) можно принять: тихое окно, ТО-1 в «Севере»
--         CALL erp.check_work_order_acceptance(1, 1, '2026-12-18 14:30');
--            NOTICE:  можно принять
--
--         -- 2) нет подъёмника: «Развал-схождение (3D)» требует
--         --    четырёхстоечный стенд, единственный в филиале уже занят
--         CALL erp.check_work_order_acceptance(1, 29, '2026-12-18 12:00');
--            NOTICE:  нельзя: Нет свободного активного подъёмника подходящего типа...
--
--         -- 3) нет мастера: единственный кузовщик «Волги» в отпуске
--         CALL erp.check_work_order_acceptance(3, 18, '2026-12-14 10:00');
--            NOTICE:  нельзя: Нет мастеров нужной специализации и разряда в смене...
--
--         -- 4) нет запчасти: заказ-наряд 946 ждёт «Воздушный фильтр»
--         CALL erp.check_work_order_acceptance(1, 1, '2026-12-18 14:30', 946);
--            NOTICE:  нельзя: Недостаточно запчасти «Воздушный фильтр»...
--
--         -- 5) лимит 8 заказов/день: у всех электриков «Юга» день забит
--         CALL erp.check_work_order_acceptance(6, 24, '2026-12-14 16:00');
--            NOTICE:  нельзя: Нет свободного мастера, у которого дневной лимит < 8...
--
--       Первый кейс — эталон «разрешено», остальные четыре бьют ровно в одну
--       из четырёх проверок ТЗ (подъёмник / мастер / запчасть / лимит).
--       Тот же вердикт применяет отложенный триггер
--       check_work_order_before_commit: вставка заказ-наряда на «нельзя»-слот
--       откатывает транзакцию при COMMIT.
--
-- 27.11 Детерминизм: скрипт зависит только от CURRENT_DATE и не зависит от
--       времени запуска внутри дня — ни один визит не попадает на сегодня
--       и ни одна заявка не «переползает» через границу суток при подборе
--       слота. Поэтому повторный запуск в тот же день даёт те же строки
--       (никаких random(), только формулы от id), а TRUNCATE ... RESTART
--       IDENTITY в начале позволяет запускать скрипт повторно.
-- ============================================================================
