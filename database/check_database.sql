-- =====================================================================
--  Local Service Finder — database check
--  Run AFTER local_service_finder.sql.
--  Run the whole file at once (lightning icon) and compare every
--  result tab with the "Expected" comment above the query.
-- =====================================================================

USE local_service_finder;

-- ---------------------------------------------------------------------
-- 1. Are all tables and the view there?
--    Expected: 11 rows — 10 'BASE TABLE' + v_worker_summary 'VIEW'
-- ---------------------------------------------------------------------
SHOW FULL TABLES;

-- ---------------------------------------------------------------------
-- 2. Is the sample data loaded?
--    Expected: areas 12, availability 93, bookings 46, categories 7,
--    reports 3, reviews 30, services 31, users 27, worker_photos 8,
--    worker_profiles 16
-- ---------------------------------------------------------------------
SELECT 'areas' AS table_name, COUNT(*) AS row_count FROM areas
UNION ALL SELECT 'availability',    COUNT(*) FROM availability
UNION ALL SELECT 'bookings',        COUNT(*) FROM bookings
UNION ALL SELECT 'categories',      COUNT(*) FROM categories
UNION ALL SELECT 'reports',         COUNT(*) FROM reports
UNION ALL SELECT 'reviews',         COUNT(*) FROM reviews
UNION ALL SELECT 'services',        COUNT(*) FROM services
UNION ALL SELECT 'users',           COUNT(*) FROM users
UNION ALL SELECT 'worker_photos',   COUNT(*) FROM worker_photos
UNION ALL SELECT 'worker_profiles', COUNT(*) FROM worker_profiles;

-- ---------------------------------------------------------------------
-- 3. Do the relationships (foreign keys) really exist?
--    Expected: 12 rows, e.g. bookings.customer_id -> users.user_id RESTRICT,
--    reviews.booking_id -> bookings.booking_id CASCADE,
--    reports.resolved_by -> users.user_id SET NULL
-- ---------------------------------------------------------------------
SELECT k.TABLE_NAME, k.COLUMN_NAME, k.REFERENCED_TABLE_NAME, k.REFERENCED_COLUMN_NAME, r.DELETE_RULE
FROM information_schema.KEY_COLUMN_USAGE k
JOIN information_schema.REFERENTIAL_CONSTRAINTS r
  ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME
WHERE k.TABLE_SCHEMA = 'local_service_finder' AND k.REFERENCED_TABLE_NAME IS NOT NULL
ORDER BY k.TABLE_NAME, k.COLUMN_NAME;

-- ---------------------------------------------------------------------
-- 4. Does the data follow the rules?
--    Expected: role counts admin 1, customer 10, worker 16;
--    booking statuses completed 32, accepted 5, pending 5, declined 2, cancelled 2;
--    reviews_on_not_completed = 0; workers_without_worker_role = 0
-- ---------------------------------------------------------------------
SELECT role, COUNT(*) AS users FROM users GROUP BY role ORDER BY role;

SELECT status, COUNT(*) AS bookings FROM bookings GROUP BY status ORDER BY COUNT(*) DESC;

SELECT COUNT(*) AS reviews_on_not_completed
FROM reviews r JOIN bookings b ON b.booking_id = r.booking_id
WHERE b.status <> 'completed';

SELECT COUNT(*) AS workers_without_worker_role
FROM worker_profiles w JOIN users u ON u.user_id = w.user_id
WHERE u.role <> 'worker';

-- ---------------------------------------------------------------------
-- 5. Do the view and the search work?
--    Expected (view): 16 rows; first Kristīne Siliņa 3 reviews 5.00,
--    Andris Kalniņš 4 reviews 4.75; the last two (Artūrs Zvirbulis,
--    Master 24/7 All Services) have 0 reviews and NULL rating
--    Expected (search): Andris Kalniņš, Leak and tap repair, 35.00 hour
-- ---------------------------------------------------------------------
SELECT worker_id, full_name, area_name, is_verified, min_price, review_count, avg_rating
FROM v_worker_summary
ORDER BY avg_rating DESC, review_count DESC;

SELECT v.full_name, v.area_name, s.title, s.price, s.price_unit, v.avg_rating
FROM services s
JOIN v_worker_summary v ON v.worker_id = s.worker_id
JOIN categories c       ON c.category_id = s.category_id
WHERE c.name = 'Plumbing' AND v.area_name = 'Purvciems' AND s.price <= 50 AND s.is_active = TRUE
ORDER BY v.avg_rating DESC;

-- ---------------------------------------------------------------------
-- 6. Are the logins ready?
--    Expected: 3 rows, hash_start = $2b$11$, hash_length = 60
-- ---------------------------------------------------------------------
SELECT email, role, SUBSTRING(password_hash, 1, 7) AS hash_start, LENGTH(password_hash) AS hash_length
FROM users
WHERE email IN ('admin@example.com', 'anna.ozola@example.com', 'andris.kalnins@example.com');

-- A change that is undone at the end (data stays as it was):
-- Expected: booking 38 shows 'accepted', after ROLLBACK it is 'pending' again
START TRANSACTION;
UPDATE bookings SET status = 'accepted' WHERE booking_id = 38;
SELECT booking_id, status FROM bookings WHERE booking_id = 38;
ROLLBACK;
SELECT booking_id, status FROM bookings WHERE booking_id = 38;

-- ---------------------------------------------------------------------
-- 7. Double-booking protection is installed and lets valid bookings in
--    Expected (triggers): 4 rows — after_insert, after_update,
--    before_insert, before_update
--    Expected (reserved slots): 90 rows in booking_slots (the 10 pending/
--    accepted bookings reserve one row per 15 minutes)
--    Expected (test booking): worker_id = 1 (filled automatically),
--    start 2026-12-03 18:30:00, end_at 19:30:00, 4 reserved slots.
--    It starts exactly when Anna's booking 38 (17:00-18:30) ends, so it is
--    allowed. ROLLBACK removes it again.
-- ---------------------------------------------------------------------
SELECT TRIGGER_NAME, EVENT_MANIPULATION, ACTION_TIMING
FROM information_schema.TRIGGERS
WHERE TRIGGER_SCHEMA = 'local_service_finder'
ORDER BY TRIGGER_NAME;

SELECT COUNT(*) AS reserved_slots FROM booking_slots;

START TRANSACTION;
INSERT INTO bookings (customer_id, service_id, scheduled_at, duration_minutes, address)
VALUES (3, 3, '2026-12-03 18:30:00', 60, 'Test address');
SELECT b.booking_id, b.worker_id, b.scheduled_at, b.end_at,
       (SELECT COUNT(*) FROM booking_slots s WHERE s.booking_id = b.booking_id) AS slots
FROM bookings b WHERE b.booking_id = LAST_INSERT_ID();
ROLLBACK;

-- Next: run check_protection.sql
