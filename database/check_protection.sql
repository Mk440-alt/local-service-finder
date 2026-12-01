-- =====================================================================
--  Local Service Finder — protection tests
--  Put the cursor on ONE statement and press Ctrl+Enter.
--  Every statement MUST FAIL with the error written above it.
--  A red error here = the database protects the data. Nothing is saved.
-- =====================================================================

USE local_service_finder;

-- 1. Rating must be 1-5  ->  Error 3819: Check constraint 'chk_reviews_rating' is violated
INSERT INTO reviews (booking_id, rating) VALUES (35, 6);

-- 2. Email must be unique  ->  Error 1062: Duplicate entry 'anna.ozola@example.com'
INSERT INTO users (full_name, email, password_hash) VALUES ('Test', 'anna.ozola@example.com', 'x');

-- 3. Category must exist  ->  Error 1452: Cannot add or update a child row: a foreign key constraint fails
INSERT INTO services (worker_id, category_id, title, price) VALUES (1, 99, 'Test', 10);

-- 4. Price must be > 0  ->  Error 3819: Check constraint 'chk_services_price' is violated
INSERT INTO services (worker_id, category_id, title, price) VALUES (1, 1, 'Test', 0);

-- 5. Unknown status is refused  ->  Error 1265: Data truncated for column 'status'
UPDATE bookings SET status = 'done' WHERE booking_id = 1;

-- 6. A service that has bookings cannot be deleted  ->  Error 1451: Cannot delete or update a parent row
DELETE FROM services WHERE service_id = 1;

-- ---------------------------------------------------------------------
-- Double booking (worker 1 = Andris; booking 38 = Anna, 2026-12-03 17:00-18:30)
-- ---------------------------------------------------------------------

-- 7. Another service of the SAME worker at an overlapping time
--    ->  Error 1644: Double booking: the worker already has a booking at this time
INSERT INTO bookings (customer_id, service_id, scheduled_at, duration_minutes, address) VALUES (3, 3, '2026-12-03 18:00:00', 60, 'Test address');

-- 8. Exactly the same start time  ->  Error 1644: Double booking ...
INSERT INTO bookings (customer_id, service_id, scheduled_at, duration_minutes, address) VALUES (4, 1, '2026-12-03 17:00:00', 90, 'Test address');

-- 9. Moving Liga's booking 44 onto Anna's time  ->  Error 1644: Double booking ...
UPDATE bookings SET scheduled_at = '2026-12-03 17:30:00' WHERE booking_id = 44;

-- 10. Duration must be 15-600 minutes in steps of 15  ->  Error 3819: Check constraint 'chk_bookings_duration' is violated
UPDATE bookings SET duration_minutes = 5 WHERE booking_id = 38;

-- 11. Times are on a 15-minute grid  ->  Error 3819: Check constraint 'chk_bookings_grid' is violated
INSERT INTO bookings (customer_id, service_id, scheduled_at, duration_minutes, address) VALUES (3, 3, '2026-12-20 18:10:00', 60, 'Test address');
