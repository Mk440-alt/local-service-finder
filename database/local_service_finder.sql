-- =====================================================================
--  Local Service Finder — database (tables + relationships + sample data)
--  MySQL 8.0+
--  Run this ONE file (MySQL Workbench: File > Open SQL Script > Run Script).
--  It creates the database, all tables, keys, the view v_worker_summary,
--  the double-booking protection (procedure + triggers) and test data.
--
--  Every test account has the password:  Test1234!
--  (stored as a BCrypt hash, cost 11 — verify with BCrypt.Net-Next)
-- =====================================================================

-- WARNING: the next line deletes the whole database and all its data.
-- If your hosting gives you a ready-made database (e.g. "railway"),
-- delete the DROP/CREATE lines and change USE to that database name.
DROP DATABASE IF EXISTS local_service_finder;
CREATE DATABASE local_service_finder
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;
USE local_service_finder;
SET NAMES utf8mb4;

-- ---------------------------------------------------------------------
-- 1. users — every account: customers, workers and admins
-- ---------------------------------------------------------------------
CREATE TABLE users (
  user_id        INT           NOT NULL AUTO_INCREMENT,
  full_name      VARCHAR(100)  NOT NULL,
  email          VARCHAR(255)  NOT NULL,
  phone          VARCHAR(20)   NULL,
  password_hash  VARCHAR(255)  NOT NULL,                 -- BCrypt hash, never the plain password
  role           ENUM('customer','worker','admin') NOT NULL DEFAULT 'customer',
  is_active      BOOLEAN       NOT NULL DEFAULT TRUE,    -- FALSE = blocked / deactivated (soft delete)
  created_at     DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id),
  UNIQUE KEY uq_users_email (email)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 2. areas — districts used by the "search by area" filter
-- ---------------------------------------------------------------------
CREATE TABLE areas (
  area_id  INT          NOT NULL AUTO_INCREMENT,
  name     VARCHAR(60)  NOT NULL,
  city     VARCHAR(60)  NOT NULL DEFAULT 'Riga',
  PRIMARY KEY (area_id),
  UNIQUE KEY uq_areas_city_name (city, name)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 3. categories — plumbing, electrical, cleaning, ... (managed by admin)
-- ---------------------------------------------------------------------
CREATE TABLE categories (
  category_id  INT           NOT NULL AUTO_INCREMENT,
  name         VARCHAR(60)   NOT NULL,
  description  VARCHAR(255)  NULL,
  PRIMARY KEY (category_id),
  UNIQUE KEY uq_categories_name (name)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 4. worker_profiles — extra data for users with role = 'worker' (1:1)
-- ---------------------------------------------------------------------
CREATE TABLE worker_profiles (
  worker_id         INT            NOT NULL AUTO_INCREMENT,
  user_id           INT            NOT NULL,
  area_id           INT            NOT NULL,
  bio               TEXT           NULL,
  experience_years  TINYINT        NOT NULL DEFAULT 0,
  latitude          DECIMAL(9,6)   NULL,                 -- for the map API
  longitude         DECIMAL(9,6)   NULL,
  photo_url         VARCHAR(500)   NULL,
  is_verified       BOOLEAN        NOT NULL DEFAULT FALSE, -- set to TRUE by an admin
  created_at        DATETIME       NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (worker_id),
  UNIQUE KEY uq_worker_profiles_user (user_id),
  KEY ix_worker_profiles_area (area_id),
  CONSTRAINT fk_worker_profiles_user FOREIGN KEY (user_id)
    REFERENCES users (user_id) ON DELETE CASCADE,
  CONSTRAINT fk_worker_profiles_area FOREIGN KEY (area_id)
    REFERENCES areas (area_id) ON DELETE RESTRICT,
  CONSTRAINT chk_worker_profiles_experience CHECK (experience_years BETWEEN 0 AND 60)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 5. worker_photos — photos of previous work shown on the profile
-- ---------------------------------------------------------------------
CREATE TABLE worker_photos (
  photo_id     INT           NOT NULL AUTO_INCREMENT,
  worker_id    INT           NOT NULL,
  image_url    VARCHAR(500)  NOT NULL,
  caption      VARCHAR(150)  NULL,
  uploaded_at  DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (photo_id),
  CONSTRAINT fk_worker_photos_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 6. services — what a worker offers, in which category, for what price
--    (replaces the separate "Prices" table from the idea slides)
-- ---------------------------------------------------------------------
CREATE TABLE services (
  service_id   INT            NOT NULL AUTO_INCREMENT,
  worker_id    INT            NOT NULL,
  category_id  INT            NOT NULL,
  title        VARCHAR(100)   NOT NULL,
  description  TEXT           NULL,
  price        DECIMAL(8,2)   NOT NULL,                  -- EUR
  price_unit   ENUM('hour','job','m2') NOT NULL DEFAULT 'hour',
  is_active    BOOLEAN        NOT NULL DEFAULT TRUE,
  PRIMARY KEY (service_id),
  KEY ix_services_worker (worker_id),
  KEY ix_services_category_price (category_id, price),
  CONSTRAINT fk_services_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE CASCADE,
  CONSTRAINT fk_services_category FOREIGN KEY (category_id)
    REFERENCES categories (category_id) ON DELETE RESTRICT,
  CONSTRAINT chk_services_price CHECK (price > 0)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 7. availability — weekly working hours of a worker
--    day_of_week: 1 = Monday ... 7 = Sunday
-- ---------------------------------------------------------------------
CREATE TABLE availability (
  availability_id  INT      NOT NULL AUTO_INCREMENT,
  worker_id        INT      NOT NULL,
  day_of_week      TINYINT  NOT NULL,
  start_time       TIME     NOT NULL,
  end_time         TIME     NOT NULL,
  PRIMARY KEY (availability_id),
  UNIQUE KEY uq_availability_slot (worker_id, day_of_week, start_time),
  CONSTRAINT fk_availability_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE CASCADE,
  CONSTRAINT chk_availability_day CHECK (day_of_week BETWEEN 1 AND 7),
  CONSTRAINT chk_availability_time CHECK (end_time > start_time)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 8. bookings — a customer requests one service of a worker
--    pending -> accepted -> completed   (or declined / cancelled)
--
--    Double-booking protection (see booking_slots and the triggers at the
--    end of this file):
--    * worker_id is filled AUTOMATICALLY from services.worker_id
--      (the backend does not have to send it)
--    * end_at = scheduled_at + duration_minutes, calculated by MySQL
--    * times are on a 15-minute grid (10:00, 10:15, ...), durations are
--      multiples of 15 minutes
--    * every pending/accepted booking reserves its 15-minute slots in
--      booking_slots, whose primary key (worker_id, slot_start) makes two
--      overlapping active bookings of one worker impossible — also for two
--      requests that arrive at the same moment -> MySQL error 1644
-- ---------------------------------------------------------------------
CREATE TABLE bookings (
  booking_id           INT           NOT NULL AUTO_INCREMENT,
  customer_id          INT           NOT NULL,
  service_id           INT           NOT NULL,
  worker_id            INT           NOT NULL,             -- set by trigger from the service
  scheduled_at         DATETIME      NOT NULL,             -- start of the appointment
  duration_minutes     SMALLINT      NOT NULL DEFAULT 60,
  end_at               DATETIME      GENERATED ALWAYS AS (scheduled_at + INTERVAL duration_minutes MINUTE) STORED,
  address              VARCHAR(255)  NOT NULL,
  problem_description  TEXT          NULL,
  status               ENUM('pending','accepted','declined','completed','cancelled') NOT NULL DEFAULT 'pending',
  created_at           DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at           DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (booking_id),
  KEY ix_bookings_customer (customer_id),
  KEY ix_bookings_service (service_id),
  KEY ix_bookings_status (status),
  KEY ix_bookings_worker_time (worker_id, scheduled_at, end_at),
  CONSTRAINT fk_bookings_customer FOREIGN KEY (customer_id)
    REFERENCES users (user_id) ON DELETE RESTRICT,
  CONSTRAINT fk_bookings_service FOREIGN KEY (service_id)
    REFERENCES services (service_id) ON DELETE RESTRICT,
  CONSTRAINT fk_bookings_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE RESTRICT,
  CONSTRAINT chk_bookings_duration CHECK (duration_minutes BETWEEN 15 AND 600 AND duration_minutes % 15 = 0),
  CONSTRAINT chk_bookings_grid CHECK (MINUTE(scheduled_at) % 15 = 0 AND SECOND(scheduled_at) = 0)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 8b. booking_slots — 15-minute slots reserved by active bookings
--     Filled and cleaned ONLY by the triggers on bookings; the backend
--     never writes here. PRIMARY KEY (worker_id, slot_start) = one active
--     booking per worker per 15 minutes.
-- ---------------------------------------------------------------------
CREATE TABLE booking_slots (
  worker_id   INT       NOT NULL,
  slot_start  DATETIME  NOT NULL,
  booking_id  INT       NOT NULL,
  PRIMARY KEY (worker_id, slot_start),
  KEY ix_booking_slots_booking (booking_id),
  CONSTRAINT fk_booking_slots_booking FOREIGN KEY (booking_id)
    REFERENCES bookings (booking_id) ON DELETE CASCADE,
  CONSTRAINT fk_booking_slots_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 9. reviews — one review per booking, only after status = 'completed'
--    (the "completed" rule is checked in the backend)
-- ---------------------------------------------------------------------
CREATE TABLE reviews (
  review_id   INT       NOT NULL AUTO_INCREMENT,
  booking_id  INT       NOT NULL,
  rating      TINYINT   NOT NULL,
  comment     TEXT      NULL,
  created_at  DATETIME  NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (review_id),
  UNIQUE KEY uq_reviews_booking (booking_id),
  CONSTRAINT fk_reviews_booking FOREIGN KEY (booking_id)
    REFERENCES bookings (booking_id) ON DELETE CASCADE,
  CONSTRAINT chk_reviews_rating CHECK (rating BETWEEN 1 AND 5)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- 10. reports — complaints about a worker, handled by an admin
-- ---------------------------------------------------------------------
CREATE TABLE reports (
  report_id    INT       NOT NULL AUTO_INCREMENT,
  reporter_id  INT       NOT NULL,
  worker_id    INT       NOT NULL,
  reason       ENUM('fake_profile','no_show','bad_behavior','wrong_price','other') NOT NULL,
  details      TEXT      NULL,
  status       ENUM('open','resolved','dismissed') NOT NULL DEFAULT 'open',
  resolved_by  INT       NULL,                           -- admin user_id
  created_at   DATETIME  NOT NULL DEFAULT CURRENT_TIMESTAMP,
  resolved_at  DATETIME  NULL,
  PRIMARY KEY (report_id),
  KEY ix_reports_reporter (reporter_id),
  KEY ix_reports_worker (worker_id),
  KEY ix_reports_resolved_by (resolved_by),
  KEY ix_reports_status (status),
  CONSTRAINT fk_reports_reporter FOREIGN KEY (reporter_id)
    REFERENCES users (user_id) ON DELETE CASCADE,
  CONSTRAINT fk_reports_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE CASCADE,
  CONSTRAINT fk_reports_resolved_by FOREIGN KEY (resolved_by)
    REFERENCES users (user_id) ON DELETE SET NULL
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------
-- View: one row per active worker with rating, review count and lowest price.
-- Use it for the search results page instead of repeating the joins.
-- ---------------------------------------------------------------------
CREATE VIEW v_worker_summary AS
SELECT
  w.worker_id,
  u.full_name,
  a.area_id,
  a.name                    AS area_name,
  w.experience_years,
  w.is_verified,
  w.latitude,
  w.longitude,
  w.photo_url,
  (SELECT MIN(s2.price)
     FROM services s2
    WHERE s2.worker_id = w.worker_id AND s2.is_active = TRUE) AS min_price,
  COUNT(r.review_id)        AS review_count,
  ROUND(AVG(r.rating), 2)   AS avg_rating
FROM worker_profiles w
JOIN users u            ON u.user_id    = w.user_id
JOIN areas a            ON a.area_id    = w.area_id
LEFT JOIN services s    ON s.worker_id  = w.worker_id
LEFT JOIN bookings b    ON b.service_id = s.service_id
LEFT JOIN reviews r     ON r.booking_id = b.booking_id
WHERE u.is_active = TRUE
GROUP BY w.worker_id, u.full_name, a.area_id, a.name, w.experience_years,
         w.is_verified, w.latitude, w.longitude, w.photo_url;

-- ---------------------------------------------------------------------
-- Double-booking protection
--
-- An active (pending/accepted) booking reserves one row in booking_slots
-- for every 15 minutes it lasts. Two overlapping active bookings of the
-- same worker would need the same (worker_id, slot_start) row, which the
-- primary key forbids. InnoDB checks keys with locks, so if two requests
-- arrive at the same moment the second waits for the first and then fails.
-- Error for the backend: MySQL error 1644, SQLSTATE 45000 -> HTTP 409.
-- Touching appointments are allowed (10:00-11:00 and 11:00-12:00).
-- ---------------------------------------------------------------------
DELIMITER $$

CREATE PROCEDURE sp_reserve_booking_slots(
  IN p_booking_id INT,
  IN p_worker_id  INT,
  IN p_start      DATETIME,
  IN p_minutes    INT
)
BEGIN
  DECLARE v_slot DATETIME;
  DECLARE EXIT HANDLER FOR 1062
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'Double booking: the worker already has a booking at this time';

  SET v_slot = p_start;
  WHILE v_slot < p_start + INTERVAL p_minutes MINUTE DO
    INSERT INTO booking_slots (worker_id, slot_start, booking_id)
    VALUES (p_worker_id, v_slot, p_booking_id);
    SET v_slot = v_slot + INTERVAL 15 MINUTE;
  END WHILE;
END$$

-- worker_id always comes from the service, whatever the client sends
CREATE TRIGGER trg_bookings_before_insert
BEFORE INSERT ON bookings
FOR EACH ROW
BEGIN
  DECLARE v_worker INT DEFAULT NULL;
  SELECT worker_id INTO v_worker FROM services WHERE service_id = NEW.service_id;
  IF v_worker IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refers to a service that does not exist';
  END IF;
  SET NEW.worker_id = v_worker;
END$$

CREATE TRIGGER trg_bookings_after_insert
AFTER INSERT ON bookings
FOR EACH ROW
BEGIN
  IF NEW.status IN ('pending', 'accepted') THEN
    CALL sp_reserve_booking_slots(NEW.booking_id, NEW.worker_id, NEW.scheduled_at, NEW.duration_minutes);
  END IF;
END$$

CREATE TRIGGER trg_bookings_before_update
BEFORE UPDATE ON bookings
FOR EACH ROW
BEGIN
  DECLARE v_worker INT DEFAULT NULL;
  SELECT worker_id INTO v_worker FROM services WHERE service_id = NEW.service_id;
  IF v_worker IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Booking refers to a service that does not exist';
  END IF;
  SET NEW.worker_id = v_worker;
END$$

-- re-reserve the slots when the time, the worker or the status changes;
-- declined / completed / cancelled bookings free their slots
CREATE TRIGGER trg_bookings_after_update
AFTER UPDATE ON bookings
FOR EACH ROW
BEGIN
  IF NEW.scheduled_at <> OLD.scheduled_at
     OR NEW.duration_minutes <> OLD.duration_minutes
     OR NEW.worker_id <> OLD.worker_id
     OR NEW.status <> OLD.status THEN
    DELETE FROM booking_slots WHERE booking_id = NEW.booking_id;
    IF NEW.status IN ('pending', 'accepted') THEN
      CALL sp_reserve_booking_slots(NEW.booking_id, NEW.worker_id, NEW.scheduled_at, NEW.duration_minutes);
    END IF;
  END IF;
END$$

DELIMITER ;

-- =====================================================================
--  SAMPLE DATA
-- =====================================================================

-- Areas (12)
INSERT INTO areas (area_id, name, city) VALUES
  (1, 'Centrs', 'Riga'),
  (2, 'Āgenskalns', 'Riga'),
  (3, 'Purvciems', 'Riga'),
  (4, 'Imanta', 'Riga'),
  (5, 'Teika', 'Riga'),
  (6, 'Ķengarags', 'Riga'),
  (7, 'Pļavnieki', 'Riga'),
  (8, 'Mežciems', 'Riga'),
  (9, 'Ziepniekkalns', 'Riga'),
  (10, 'Jugla', 'Riga'),
  (11, 'Sarkandaugava', 'Riga'),
  (12, 'Zolitūde', 'Riga');

-- Categories (7)
INSERT INTO categories (category_id, name, description) VALUES
  (1, 'Plumbing', 'Leaks, taps, toilets, pipes and water heaters'),
  (2, 'Electrical', 'Sockets, lighting, wiring and fuse boxes'),
  (3, 'Cleaning', 'Home, office and after-renovation cleaning'),
  (4, 'Painting', 'Walls, ceilings and small decoration work'),
  (5, 'Furniture Assembly', 'Assembling and mounting furniture, shelves and TVs'),
  (6, 'Appliance Repair', 'Washing machines, fridges, ovens and dishwashers'),
  (7, 'Urgent Home Help', 'Same-day help with urgent problems at home');

-- Users (27): user 1 = admin, users 2-11 = customers, users 12-27 = workers
INSERT INTO users (user_id, full_name, email, phone, password_hash, role, is_active, created_at) VALUES
  (1, 'Admin User', 'admin@example.com', '+37120000001', '$2b$11$NmLaz82c.IMiK3/8mYweqe4lYuwIAmWeAdB2jLwNxiOSWTiPcfTQ2', 'admin', TRUE, '2026-09-01 09:00:00'),
  (2, 'Anna Ozola', 'anna.ozola@example.com', '+37120000002', '$2b$11$uHpJji4QlBts50Jx9M08we9pFajiJMbfNeZPo0zxB24ORO7U30xMO', 'customer', TRUE, '2026-09-05 10:00:00'),
  (3, 'Jānis Liepa', 'janis.liepa@example.com', '+37120000003', '$2b$11$z7BaOEL06Q7bN46exl7x1OSh5HNTkW000D6x2PzxCY0ZJk2fxnpBW', 'customer', TRUE, '2026-09-09 11:00:00'),
  (4, 'Līga Kalniņa', 'liga.kalnina@example.com', '+37120000004', '$2b$11$jg/CR48sXf8591Cjm4K2fuWTh3ogqghK6auR/uKSNAHUe.anCmNNS', 'customer', TRUE, '2026-09-13 12:00:00'),
  (5, 'Mārtiņš Liepiņš', 'martins.liepins@example.com', '+37120000005', '$2b$11$V07Gg9tKWyQ3/J.3IXdNDe2Uha3ZCZ2sSyxRxt6cNmE.GwENWjPs.', 'customer', TRUE, '2026-09-17 13:00:00'),
  (6, 'Elena Petrova', 'elena.petrova@example.com', '+37120000006', '$2b$11$rR.m8Pa6OjIzSPlyvRXu/.zYegci.eCptrRcWmgF6/1pa0d5IabmO', 'customer', TRUE, '2026-09-21 14:00:00'),
  (7, 'Kristaps Krūmiņš', 'kristaps.krumins@example.com', '+37120000007', '$2b$11$vHEqrBB6nk3nN95TRY1p4OZ0CZP4e6/2tfKd9CK2XHysoi/3NWRw.', 'customer', TRUE, '2026-09-25 15:00:00'),
  (8, 'Sofia Ivanova', 'sofia.ivanova@example.com', '+37120000008', '$2b$11$GxCXUDE3W7AOZPSVvg0zIu9SC6IxEM6CCYyAmo/TuAU1V9A2BwcXK', 'customer', TRUE, '2026-09-29 16:00:00'),
  (9, 'Dmitrijs Volkovs', 'dmitrijs.volkovs@example.com', '+37120000009', '$2b$11$lVqUf59zi5Un72NhKZb.JuEIOKi1zhFSfIi6Yw8.m3cHiPu9K1.jq', 'customer', TRUE, '2026-10-03 17:00:00'),
  (10, 'Laura Zariņa', 'laura.zarina@example.com', '+37120000010', '$2b$11$oyVBrSrZMhZjgOKfK1TLFenlfdm2zZI1p9Vx8kjG8f.dEKhlnjr26', 'customer', TRUE, '2026-10-07 18:00:00'),
  (11, 'Tom Wilson', 'tom.wilson@example.com', '+37120000011', '$2b$11$VLmhGjmSfeG/yez/FKcAl.XKmZmeWFfZBAl9uH14apmOD.VLNktJ2', 'customer', TRUE, '2026-10-11 19:00:00'),
  (12, 'Andris Kalniņš', 'andris.kalnins@example.com', '+37120000012', '$2b$11$Kqm4CxmZ50NtevjrF1BioeHVKeHqidk.z5D6pJH.U9n2JlHUqXFPq', 'worker', TRUE, '2026-09-03 12:00:00'),
  (13, 'Edgars Ozoliņš', 'edgars.ozolins@example.com', '+37120000013', '$2b$11$NkzmApXFMSNNCOrkB0OrzuyEfeuPKT53tXZTE5iQxVfG9mkSsSEPu', 'worker', TRUE, '2026-09-04 12:00:00'),
  (14, 'Ilze Jansone', 'ilze.jansone@example.com', '+37120000014', '$2b$11$aOVBweQbAAh7zfmPJUCfpe1JGEDlsyf513G/vr.t4TikK3.3MBKMW', 'worker', TRUE, '2026-09-05 12:00:00'),
  (15, 'Raimonds Vītols', 'raimonds.vitols@example.com', '+37120000015', '$2b$11$d6FaRxsbhpXtr446lWSyRuq7N7Uzee3NkhsGJC0c.lF4dUc2XctVm', 'worker', TRUE, '2026-09-06 12:00:00'),
  (16, 'Aleksandrs Smirnovs', 'aleksandrs.smirnovs@example.com', '+37120000016', '$2b$11$yCUIktfPKAZlDwuSLIQvoej.ndCtg0ODH.qW638INE.yhrTb0EsDW', 'worker', TRUE, '2026-09-07 12:00:00'),
  (17, 'Valdis Bērziņš', 'valdis.berzins@example.com', '+37120000017', '$2b$11$WSjjirPvW/70rTBUmQSBM.EG9CQseJUGmNmKZvQT4rvlfslHdOVQK', 'worker', TRUE, '2026-09-08 12:00:00'),
  (18, 'Inese Kļaviņa', 'inese.klavina@example.com', '+37120000018', '$2b$11$kZRdOLn8LHufkNq69Ndr4eYIB1oinM2GvpW0CS/C0W1SABia36Um2', 'worker', TRUE, '2026-09-09 12:00:00'),
  (19, 'Gints Lācis', 'gints.lacis@example.com', '+37120000019', '$2b$11$J9lfaTn1on9xmUX5aqqyuOcQy5LHqPIXnFZ8FU7lXlOtqUjgAxwpe', 'worker', TRUE, '2026-09-10 12:00:00'),
  (20, 'Sergejs Kozlovs', 'sergejs.kozlovs@example.com', '+37120000020', '$2b$11$O1goNmg2fQgboQNgj4xxAepk3b9J4TuADTId.lM98RovZYU7Tc/Qi', 'worker', TRUE, '2026-09-11 12:00:00'),
  (21, 'Artūrs Zvirbulis', 'arturs.zvirbulis@example.com', '+37120000021', '$2b$11$9Y0roFxU/geOoz67p/CaNeHGifKTtw4156dQ/DM2306kjkaZ.WE.y', 'worker', TRUE, '2026-09-12 12:00:00'),
  (22, 'Oskars Rozenbergs', 'oskars.rozenbergs@example.com', '+37120000022', '$2b$11$4htIW/KRoa5YTlIzPLBgz.FTTP5BV6c8N/M57rMMStBEc32f7ZEgu', 'worker', TRUE, '2026-09-13 12:00:00'),
  (23, 'Kristīne Siliņa', 'kristine.silina@example.com', '+37120000023', '$2b$11$b6ppqm7e8neC8PA7se5Xte/yAAcuzhDzjx5ZtM3PCR3wrcXsdBcfi', 'worker', TRUE, '2026-09-14 12:00:00'),
  (24, 'Roberts Eglītis', 'roberts.eglitis@example.com', '+37120000024', '$2b$11$kZEyGk7Jn8mpsVHUevLZBuBrSdpECVPqkl8FM87qRJ76Ie0JpEAdu', 'worker', TRUE, '2026-09-15 12:00:00'),
  (25, 'Normunds Pētersons', 'normunds.petersons@example.com', '+37120000025', '$2b$11$OZg8PnswWRRQOFChkUPgrObl4QIZt4nQhWb2n2iJFS0F40EzvaILu', 'worker', TRUE, '2026-09-16 12:00:00'),
  (26, 'Viktors Pavlovs', 'viktors.pavlovs@example.com', '+37120000026', '$2b$11$EVRy8BkasJ5yRnQD6.FKreom5sRsw2n6In3FBvoslldktt21igzLK', 'worker', TRUE, '2026-09-17 12:00:00'),
  (27, 'Master 24/7 All Services', 'master247@example.com', '+37120000027', '$2b$11$WJ01XTca9ZtS004sYl27JOFeA5b7FIGyJfWfiTynvn/DzbUZf2fyW', 'worker', TRUE, '2026-09-18 12:00:00');

-- Worker profiles (16): worker 16 is a fake profile reported to the admin
INSERT INTO worker_profiles (worker_id, user_id, area_id, bio, experience_years, latitude, longitude, photo_url, is_verified, created_at) VALUES
  (1, 12, 3, 'Plumber with 12 years of experience. Leaks, taps, water heaters and emergency call-outs.', 12, 56.961726, 24.194383, '/uploads/avatars/worker-1.jpg', TRUE, '2026-09-03 12:00:00'),
  (2, 13, 1, 'Certified electrician. Sockets, switches and lighting in apartments and offices.', 9, 56.948126, 24.110732, '/uploads/avatars/worker-2.jpg', TRUE, '2026-09-04 12:00:00'),
  (3, 14, 5, 'Careful and fast cleaning of apartments, including after renovation.', 6, 56.965675, 24.175813, '/uploads/avatars/worker-3.jpg', TRUE, '2026-09-05 12:00:00'),
  (4, 15, 2, 'Painter. Walls, ceilings and quick room refresh before moving in.', 15, 56.945426, 24.084009, '/uploads/avatars/worker-4.jpg', TRUE, '2026-09-06 12:00:00'),
  (5, 16, 6, 'Repair of washing machines and fridges at your home.', 11, 56.913725, 24.184747, '/uploads/avatars/worker-5.jpg', TRUE, '2026-09-07 12:00:00'),
  (6, 17, 4, 'Plumbing installation: toilets, sinks, pipes.', 8, 56.957103, 23.985272, '/uploads/avatars/worker-6.jpg', TRUE, '2026-09-08 12:00:00'),
  (7, 18, 7, 'Office and window cleaning, weekdays.', 4, 56.927991, 24.216581, '/uploads/avatars/worker-7.jpg', TRUE, '2026-09-09 12:00:00'),
  (8, 19, 9, 'Furniture assembly of any brand, wall mounting of TVs and shelves.', 5, 56.896853, 24.112861, '/uploads/avatars/worker-8.jpg', TRUE, '2026-09-10 12:00:00'),
  (9, 20, 8, 'Electrician. Fuse boxes, wiring checks and power outage call-outs.', 13, 56.977089, 24.216737, '/uploads/avatars/worker-9.jpg', TRUE, '2026-09-11 12:00:00'),
  (10, 21, 10, 'Young painter, good prices.', 3, 56.982919, 24.264595, NULL, FALSE, '2026-09-12 12:00:00'),
  (11, 22, 11, 'Kitchen cabinets, doors and small home repairs.', 7, 56.990223, 24.134685, '/uploads/avatars/worker-11.jpg', TRUE, '2026-09-13 12:00:00'),
  (12, 23, 12, 'Deep cleaning of kitchens and bathrooms.', 5, 56.940148, 23.980643, '/uploads/avatars/worker-12.jpg', TRUE, '2026-09-14 12:00:00'),
  (13, 24, 1, 'Dishwasher, oven and stove repair.', 10, 56.946491, 24.103780, '/uploads/avatars/worker-13.jpg', TRUE, '2026-09-15 12:00:00'),
  (14, 25, 5, '20 years in plumbing. Bathroom renovation and blocked drains.', 20, 56.970488, 24.162731, '/uploads/avatars/worker-14.jpg', TRUE, '2026-09-16 12:00:00'),
  (15, 26, 2, 'Electrician, small jobs.', 2, 56.938645, 24.065562, NULL, FALSE, '2026-09-17 12:00:00'),
  (16, 27, 1, 'Any job, any time, cheapest prices in Riga!!! Prepayment only.', 30, 56.952469, 24.097517, NULL, FALSE, '2026-09-18 12:00:00');

-- Worker photos (8) — file paths are placeholders
INSERT INTO worker_photos (photo_id, worker_id, image_url, caption, uploaded_at) VALUES
  (1, 1, '/uploads/work/1/kitchen-tap.jpg', 'New kitchen mixer', '2026-09-04 12:00:00'),
  (2, 1, '/uploads/work/1/water-heater.jpg', 'Water heater installed in a bathroom', '2026-09-04 12:00:00'),
  (3, 3, '/uploads/work/3/after-renovation.jpg', 'Living room after renovation cleaning', '2026-09-06 12:00:00'),
  (4, 4, '/uploads/work/4/bedroom-walls.jpg', 'Bedroom walls, two coats', '2026-09-07 12:00:00'),
  (5, 4, '/uploads/work/4/ceiling.jpg', 'Ceiling repainted', '2026-09-07 12:00:00'),
  (6, 8, '/uploads/work/8/wardrobe.jpg', 'PAX wardrobe assembled', '2026-09-11 12:00:00'),
  (7, 11, '/uploads/work/11/kitchen.jpg', 'Kitchen cabinets installed', '2026-09-14 12:00:00'),
  (8, 13, '/uploads/work/13/dishwasher.jpg', 'Dishwasher pump replaced', '2026-09-16 12:00:00');

-- Services (31)
INSERT INTO services (service_id, worker_id, category_id, title, description, price, price_unit, is_active) VALUES
  (1, 1, 1, 'Leak and tap repair', 'Finding and fixing leaks, replacing taps and mixers.', 35.00, 'hour', TRUE),
  (2, 1, 1, 'Water heater installation', 'Removing the old boiler and installing a new one.', 120.00, 'job', TRUE),
  (3, 1, 7, 'Emergency leak call-out', 'Arrival within 2 hours, evenings and weekends.', 55.00, 'hour', TRUE),
  (4, 2, 2, 'Socket and switch replacement', NULL, 40.00, 'hour', TRUE),
  (5, 2, 2, 'Lighting installation', 'Ceiling lights, LED strips and spotlights.', 45.00, 'hour', TRUE),
  (6, 3, 3, 'Apartment cleaning', 'Regular cleaning with my own products.', 18.00, 'hour', TRUE),
  (7, 3, 3, 'After-renovation cleaning', 'Dust, paint and plaster removal.', 3.50, 'm2', TRUE),
  (8, 4, 4, 'Wall and ceiling painting', 'Price includes priming, paint is extra.', 9.00, 'm2', TRUE),
  (9, 4, 4, 'Small room refresh', 'One room up to 15 m2 in two days.', 220.00, 'job', TRUE),
  (10, 5, 6, 'Washing machine repair', 'Diagnostics and labour, parts are extra.', 45.00, 'job', TRUE),
  (11, 5, 6, 'Fridge repair', 'Diagnostics and labour, parts are extra.', 50.00, 'job', TRUE),
  (12, 6, 1, 'Toilet and sink installation', NULL, 60.00, 'job', TRUE),
  (13, 6, 1, 'Pipe replacement', NULL, 38.00, 'hour', TRUE),
  (14, 7, 3, 'Office cleaning', NULL, 20.00, 'hour', TRUE),
  (15, 7, 3, 'Window cleaning', 'Both sides of the window and the frames.', 2.50, 'm2', TRUE),
  (16, 8, 5, 'Furniture assembly', 'IKEA, JYSK and other brands.', 25.00, 'hour', TRUE),
  (17, 8, 5, 'TV and shelf wall mounting', NULL, 35.00, 'job', TRUE),
  (18, 9, 2, 'Fuse box and wiring check', NULL, 50.00, 'hour', TRUE),
  (19, 9, 7, 'Power outage call-out', 'Same-day arrival.', 65.00, 'hour', TRUE),
  (20, 10, 4, 'Wall painting', NULL, 7.50, 'm2', TRUE),
  (21, 11, 5, 'Kitchen cabinet assembly', NULL, 30.00, 'hour', TRUE),
  (22, 11, 7, 'Door lock and handle repair', NULL, 45.00, 'job', TRUE),
  (23, 12, 3, 'Deep apartment cleaning', NULL, 22.00, 'hour', TRUE),
  (24, 13, 6, 'Dishwasher repair', 'Diagnostics and labour, parts are extra.', 55.00, 'job', TRUE),
  (25, 13, 6, 'Oven and stove repair', NULL, 55.00, 'job', TRUE),
  (26, 14, 1, 'Bathroom plumbing renovation', NULL, 40.00, 'hour', TRUE),
  (27, 14, 7, 'Blocked drain unblocking', 'Same-day arrival, evenings included.', 70.00, 'job', TRUE),
  (28, 15, 2, 'Socket installation', NULL, 30.00, 'hour', TRUE),
  (29, 15, 2, 'Lamp and chandelier mounting', NULL, 25.00, 'job', TRUE),
  (30, 16, 1, 'Any plumbing job', NULL, 5.00, 'hour', TRUE),
  (31, 16, 2, 'Any electrical job', NULL, 5.00, 'hour', TRUE);

-- Availability (93 weekly slots)
INSERT INTO availability (availability_id, worker_id, day_of_week, start_time, end_time) VALUES
  (1, 1, 1, '08:00:00', '18:00:00'),
  (2, 1, 2, '08:00:00', '18:00:00'),
  (3, 1, 3, '08:00:00', '18:00:00'),
  (4, 1, 4, '08:00:00', '18:00:00'),
  (5, 1, 5, '08:00:00', '18:00:00'),
  (6, 1, 6, '10:00:00', '16:00:00'),
  (7, 1, 7, '10:00:00', '16:00:00'),
  (8, 2, 1, '08:00:00', '18:00:00'),
  (9, 2, 2, '08:00:00', '18:00:00'),
  (10, 2, 3, '08:00:00', '18:00:00'),
  (11, 2, 4, '08:00:00', '18:00:00'),
  (12, 2, 5, '08:00:00', '18:00:00'),
  (13, 3, 1, '09:00:00', '17:00:00'),
  (14, 3, 2, '09:00:00', '17:00:00'),
  (15, 3, 3, '09:00:00', '17:00:00'),
  (16, 3, 4, '09:00:00', '17:00:00'),
  (17, 3, 5, '09:00:00', '17:00:00'),
  (18, 3, 6, '09:00:00', '17:00:00'),
  (19, 4, 1, '08:00:00', '18:00:00'),
  (20, 4, 2, '08:00:00', '18:00:00'),
  (21, 4, 3, '08:00:00', '18:00:00'),
  (22, 4, 4, '08:00:00', '18:00:00'),
  (23, 4, 5, '08:00:00', '18:00:00'),
  (24, 5, 1, '09:00:00', '17:00:00'),
  (25, 5, 2, '09:00:00', '17:00:00'),
  (26, 5, 3, '09:00:00', '17:00:00'),
  (27, 5, 4, '09:00:00', '17:00:00'),
  (28, 5, 5, '09:00:00', '17:00:00'),
  (29, 5, 6, '09:00:00', '17:00:00'),
  (30, 6, 1, '08:00:00', '18:00:00'),
  (31, 6, 2, '08:00:00', '18:00:00'),
  (32, 6, 3, '08:00:00', '18:00:00'),
  (33, 6, 4, '08:00:00', '18:00:00'),
  (34, 6, 5, '08:00:00', '18:00:00'),
  (35, 7, 1, '08:00:00', '18:00:00'),
  (36, 7, 2, '08:00:00', '18:00:00'),
  (37, 7, 3, '08:00:00', '18:00:00'),
  (38, 7, 4, '08:00:00', '18:00:00'),
  (39, 7, 5, '08:00:00', '18:00:00'),
  (40, 8, 1, '09:00:00', '17:00:00'),
  (41, 8, 2, '09:00:00', '17:00:00'),
  (42, 8, 3, '09:00:00', '17:00:00'),
  (43, 8, 4, '09:00:00', '17:00:00'),
  (44, 8, 5, '09:00:00', '17:00:00'),
  (45, 8, 6, '09:00:00', '17:00:00'),
  (46, 9, 1, '08:00:00', '18:00:00'),
  (47, 9, 2, '08:00:00', '18:00:00'),
  (48, 9, 3, '08:00:00', '18:00:00'),
  (49, 9, 4, '08:00:00', '18:00:00'),
  (50, 9, 5, '08:00:00', '18:00:00'),
  (51, 9, 6, '10:00:00', '16:00:00'),
  (52, 9, 7, '10:00:00', '16:00:00'),
  (53, 10, 1, '08:00:00', '18:00:00'),
  (54, 10, 2, '08:00:00', '18:00:00'),
  (55, 10, 3, '08:00:00', '18:00:00'),
  (56, 10, 4, '08:00:00', '18:00:00'),
  (57, 10, 5, '08:00:00', '18:00:00'),
  (58, 11, 1, '09:00:00', '17:00:00'),
  (59, 11, 2, '09:00:00', '17:00:00'),
  (60, 11, 3, '09:00:00', '17:00:00'),
  (61, 11, 4, '09:00:00', '17:00:00'),
  (62, 11, 5, '09:00:00', '17:00:00'),
  (63, 11, 6, '09:00:00', '17:00:00'),
  (64, 12, 1, '09:00:00', '17:00:00'),
  (65, 12, 2, '09:00:00', '17:00:00'),
  (66, 12, 3, '09:00:00', '17:00:00'),
  (67, 12, 4, '09:00:00', '17:00:00'),
  (68, 12, 5, '09:00:00', '17:00:00'),
  (69, 12, 6, '09:00:00', '17:00:00'),
  (70, 13, 1, '08:00:00', '18:00:00'),
  (71, 13, 2, '08:00:00', '18:00:00'),
  (72, 13, 3, '08:00:00', '18:00:00'),
  (73, 13, 4, '08:00:00', '18:00:00'),
  (74, 13, 5, '08:00:00', '18:00:00'),
  (75, 14, 1, '08:00:00', '18:00:00'),
  (76, 14, 2, '08:00:00', '18:00:00'),
  (77, 14, 3, '08:00:00', '18:00:00'),
  (78, 14, 4, '08:00:00', '18:00:00'),
  (79, 14, 5, '08:00:00', '18:00:00'),
  (80, 14, 6, '10:00:00', '16:00:00'),
  (81, 14, 7, '10:00:00', '16:00:00'),
  (82, 15, 1, '08:00:00', '18:00:00'),
  (83, 15, 2, '08:00:00', '18:00:00'),
  (84, 15, 3, '08:00:00', '18:00:00'),
  (85, 15, 4, '08:00:00', '18:00:00'),
  (86, 15, 5, '08:00:00', '18:00:00'),
  (87, 16, 1, '00:00:00', '23:59:00'),
  (88, 16, 2, '00:00:00', '23:59:00'),
  (89, 16, 3, '00:00:00', '23:59:00'),
  (90, 16, 4, '00:00:00', '23:59:00'),
  (91, 16, 5, '00:00:00', '23:59:00'),
  (92, 16, 6, '00:00:00', '23:59:00'),
  (93, 16, 7, '00:00:00', '23:59:00');

-- Bookings (46)
INSERT INTO bookings (booking_id, customer_id, service_id, worker_id, scheduled_at, duration_minutes, address, problem_description, status, created_at, updated_at) VALUES
  (1, 3, 4, 2, '2026-09-25 14:00:00', 90, 'Krišjāņa Barona iela 58-3, Riga', 'Three sockets in the living room do not work.', 'completed', '2026-09-19 11:00:00', '2026-09-25 17:00:00'),
  (2, 2, 1, 1, '2026-09-22 10:00:00', 90, 'Brīvības iela 101-12, Riga', 'Kitchen tap is dripping all the time.', 'completed', '2026-09-20 04:00:00', '2026-09-22 13:00:00'),
  (3, 6, 1, 1, '2026-09-28 18:00:00', 90, 'Maskavas iela 240-8, Riga', 'Shower mixer leaks.', 'completed', '2026-09-22 17:00:00', '2026-09-28 21:00:00'),
  (4, 8, 16, 8, '2026-09-30 17:00:00', 120, 'Ulbrokas iela 19-60, Riga', 'Assemble a desk and two shelves.', 'completed', '2026-09-25 09:00:00', '2026-09-30 20:00:00'),
  (5, 4, 6, 3, '2026-10-01 09:00:00', 180, 'Lāčplēša iela 77-21, Riga', '2-room apartment, about 4 hours.', 'completed', '2026-09-29 06:00:00', '2026-10-01 12:00:00'),
  (6, 6, 26, 14, '2026-10-02 08:00:00', 90, 'Maskavas iela 240-8, Riga', 'Move the washing machine connection.', 'completed', '2026-09-29 23:00:00', '2026-10-02 11:00:00'),
  (7, 5, 8, 4, '2026-10-03 08:00:00', 480, 'Deglava iela 52-14, Riga', 'Bedroom walls, about 40 m2.', 'completed', '2026-09-30 01:00:00', '2026-10-03 11:00:00'),
  (8, 10, 5, 2, '2026-10-08 10:00:00', 90, 'Gertrūdes iela 33-7, Riga', 'Install a ceiling light in the bedroom.', 'completed', '2026-10-02 01:00:00', '2026-10-08 13:00:00'),
  (9, 6, 10, 5, '2026-10-06 11:00:00', 90, 'Maskavas iela 240-8, Riga', 'Washing machine does not drain water.', 'completed', '2026-10-03 04:00:00', '2026-10-06 14:00:00'),
  (10, 7, 6, 3, '2026-10-11 10:00:00', 180, 'Kurzemes prospekts 3-45, Riga', 'Weekly cleaning, 2 rooms.', 'completed', '2026-10-06 02:00:00', '2026-10-11 13:00:00'),
  (11, 7, 16, 8, '2026-10-09 16:00:00', 120, 'Kurzemes prospekts 3-45, Riga', 'Wardrobe and bed from IKEA.', 'completed', '2026-10-07 07:00:00', '2026-10-09 19:00:00'),
  (12, 8, 12, 6, '2026-10-12 10:00:00', 90, 'Ulbrokas iela 19-60, Riga', 'Replace an old toilet.', 'completed', '2026-10-09 05:00:00', '2026-10-12 13:00:00'),
  (13, 11, 20, 10, '2026-10-14 09:00:00', 480, 'Tērbatas iela 65-11, Riga', 'Paint the hallway, about 20 m2.', 'cancelled', '2026-10-09 05:00:00', '2026-10-10 05:00:00'),
  (14, 9, 28, 15, '2026-10-15 13:00:00', 90, 'Slokas iela 41-2, Riga', 'Install two new sockets in the kitchen.', 'completed', '2026-10-11 07:00:00', '2026-10-15 16:00:00'),
  (15, 8, 3, 1, '2026-10-18 21:00:00', 60, 'Ulbrokas iela 19-60, Riga', 'Water is leaking from the ceiling.', 'completed', '2026-10-12 15:00:00', '2026-10-19 00:00:00'),
  (16, 10, 23, 12, '2026-10-18 09:00:00', 180, 'Gertrūdes iela 33-7, Riga', 'Deep cleaning of kitchen and bathroom.', 'completed', '2026-10-13 08:00:00', '2026-10-18 12:00:00'),
  (17, 4, 8, 4, '2026-10-20 08:00:00', 480, 'Lāčplēša iela 77-21, Riga', 'Living room walls, 35 m2.', 'completed', '2026-10-14 00:00:00', '2026-10-20 11:00:00'),
  (18, 11, 24, 13, '2026-10-21 15:00:00', 90, 'Tērbatas iela 65-11, Riga', 'Dishwasher shows error E24.', 'completed', '2026-10-16 06:00:00', '2026-10-21 18:00:00'),
  (19, 2, 18, 9, '2026-10-24 10:00:00', 90, 'Brīvības iela 101-12, Riga', 'Fuse trips when the oven is on.', 'completed', '2026-10-19 05:00:00', '2026-10-24 13:00:00'),
  (20, 5, 23, 12, '2026-10-25 09:00:00', 180, 'Deglava iela 52-14, Riga', 'Kitchen deep cleaning.', 'completed', '2026-10-21 08:00:00', '2026-10-25 12:00:00'),
  (21, 3, 27, 14, '2026-10-27 19:00:00', 60, 'Krišjāņa Barona iela 58-3, Riga', 'Bathroom drain is completely blocked.', 'completed', '2026-10-23 11:00:00', '2026-10-27 22:00:00'),
  (22, 11, 13, 6, '2026-11-02 10:00:00', 90, 'Tērbatas iela 65-11, Riga', 'Replace old pipes in the bathroom.', 'completed', '2026-10-27 09:00:00', '2026-11-02 13:00:00'),
  (23, 9, 6, 3, '2026-11-01 09:00:00', 180, 'Slokas iela 41-2, Riga', 'Cleaning before moving out.', 'completed', '2026-10-28 00:00:00', '2026-11-01 12:00:00'),
  (24, 4, 21, 11, '2026-11-03 10:00:00', 120, 'Lāčplēša iela 77-21, Riga', 'Assemble 6 kitchen cabinets.', 'completed', '2026-10-31 08:00:00', '2026-11-03 13:00:00'),
  (25, 2, 4, 2, '2026-11-05 15:00:00', 90, 'Brīvības iela 101-12, Riga', 'Replace a broken light switch.', 'completed', '2026-11-03 10:00:00', '2026-11-05 18:00:00'),
  (26, 6, 15, 7, '2026-11-07 11:00:00', 180, 'Maskavas iela 240-8, Riga', '8 windows in the apartment.', 'completed', '2026-11-04 02:00:00', '2026-11-07 14:00:00'),
  (27, 10, 10, 5, '2026-11-09 12:00:00', 90, 'Gertrūdes iela 33-7, Riga', 'Washing machine makes a loud noise.', 'completed', '2026-11-06 06:00:00', '2026-11-09 15:00:00'),
  (28, 11, 1, 1, '2026-11-10 09:00:00', 90, 'Tērbatas iela 65-11, Riga', 'Toilet cistern keeps running.', 'completed', '2026-11-06 07:00:00', '2026-11-10 12:00:00'),
  (29, 5, 24, 13, '2026-11-12 14:00:00', 90, 'Deglava iela 52-14, Riga', 'Dishwasher leaks water.', 'completed', '2026-11-09 13:00:00', '2026-11-12 17:00:00'),
  (30, 10, 26, 14, '2026-11-12 08:00:00', 90, 'Gertrūdes iela 33-7, Riga', 'Full bathroom plumbing renovation.', 'declined', '2026-11-10 00:00:00', '2026-11-10 05:00:00'),
  (31, 7, 27, 14, '2026-11-16 20:00:00', 60, 'Kurzemes prospekts 3-45, Riga', 'Kitchen sink is blocked.', 'completed', '2026-11-11 18:00:00', '2026-11-16 23:00:00'),
  (32, 5, 6, 3, '2026-11-15 10:00:00', 180, 'Deglava iela 52-14, Riga', 'Regular cleaning every Saturday.', 'declined', '2026-11-12 07:00:00', '2026-11-12 12:00:00'),
  (33, 3, 23, 12, '2026-11-14 10:00:00', 180, 'Krišjāņa Barona iela 58-3, Riga', 'Bathroom limescale removal.', 'completed', '2026-11-12 09:00:00', '2026-11-14 13:00:00'),
  (34, 10, 30, 16, '2026-11-18 10:00:00', 90, 'Gertrūdes iela 33-7, Riga', 'Leaking pipe under the kitchen sink.', 'cancelled', '2026-11-16 02:00:00', '2026-11-17 02:00:00'),
  (35, 2, 7, 3, '2026-11-20 09:00:00', 180, 'Brīvības iela 101-12, Riga', 'Cleaning after kitchen renovation, 12 m2.', 'completed', '2026-11-17 03:00:00', '2026-11-20 12:00:00'),
  (36, 7, 2, 1, '2026-11-25 12:00:00', 90, 'Kurzemes prospekts 3-45, Riga', 'Replace an 80 L water heater.', 'completed', '2026-11-20 05:00:00', '2026-11-25 15:00:00'),
  (37, 7, 19, 9, '2026-12-01 18:00:00', 60, 'Kurzemes prospekts 3-45, Riga', 'Power keeps tripping in the evening.', 'pending', '2026-11-28 09:00:00', '2026-11-28 09:00:00'),
  (38, 2, 1, 1, '2026-12-03 17:00:00', 90, 'Brīvības iela 101-12, Riga', 'Bathroom sink drain leaks under the cabinet.', 'pending', '2026-11-28 13:00:00', '2026-11-28 13:00:00'),
  (39, 5, 5, 2, '2026-12-02 10:00:00', 90, 'Deglava iela 52-14, Riga', 'Install 6 spotlights in the hallway.', 'accepted', '2026-11-28 18:00:00', '2026-11-28 22:00:00'),
  (40, 8, 9, 4, '2026-12-03 09:00:00', 480, 'Ulbrokas iela 19-60, Riga', 'Refresh a 12 m2 children''s room.', 'accepted', '2026-11-28 18:00:00', '2026-11-29 04:00:00'),
  (41, 11, 11, 5, '2026-12-04 14:00:00', 90, 'Tērbatas iela 65-11, Riga', 'Fridge is not cooling.', 'accepted', '2026-11-28 18:00:00', '2026-11-28 22:00:00'),
  (42, 10, 17, 8, '2026-12-05 11:00:00', 120, 'Gertrūdes iela 33-7, Riga', 'Mount a 55-inch TV on a concrete wall.', 'accepted', '2026-11-28 18:00:00', '2026-11-28 23:00:00'),
  (43, 9, 25, 13, '2026-12-07 16:00:00', 90, 'Slokas iela 41-2, Riga', 'Two oven burners do not heat.', 'accepted', '2026-11-28 18:00:00', '2026-11-29 05:00:00'),
  (44, 4, 2, 1, '2026-12-08 10:00:00', 90, 'Lāčplēša iela 77-21, Riga', 'New 50 L water heater, old one leaks.', 'pending', '2026-11-28 18:00:00', '2026-11-28 18:00:00'),
  (45, 3, 23, 12, '2026-12-10 09:00:00', 180, 'Krišjāņa Barona iela 58-3, Riga', 'Cleaning before guests arrive, 3 rooms.', 'pending', '2026-11-28 18:00:00', '2026-11-28 18:00:00'),
  (46, 8, 22, 11, '2026-12-04 15:00:00', 60, 'Ulbrokas iela 19-60, Riga', 'Front door lock is stuck.', 'pending', '2026-11-28 18:00:00', '2026-11-28 18:00:00');

-- Reviews (30) — only for completed bookings
INSERT INTO reviews (review_id, booking_id, rating, comment, created_at) VALUES
  (1, 2, 5, 'Fixed the leaking kitchen tap in 40 minutes. Very polite and tidy.', '2026-09-23 12:00:00'),
  (2, 1, 5, 'Replaced three sockets quickly and explained everything.', '2026-09-26 16:00:00'),
  (3, 3, 5, 'Quick and clean work, fair price.', '2026-09-29 20:00:00'),
  (4, 4, 5, 'Fast and careful, took away all the packaging.', '2026-10-01 19:00:00'),
  (5, 5, 5, 'The apartment was spotless. Will book again.', '2026-10-02 11:00:00'),
  (6, 6, 5, 'Real expert, solved it in one visit.', '2026-10-03 10:00:00'),
  (7, 7, 4, 'Good quality work, but finished one day later than planned.', '2026-10-04 10:00:00'),
  (8, 9, 5, 'Washing machine works again, fair price.', '2026-10-07 13:00:00'),
  (9, 8, 5, 'Professional and friendly, everything works perfectly.', '2026-10-09 12:00:00'),
  (10, 11, 5, 'Assembled a wardrobe and a bed in 3 hours. Great job!', '2026-10-10 18:00:00'),
  (11, 10, 5, 'Always on time and very thorough.', '2026-10-12 12:00:00'),
  (12, 12, 3, 'The work is fine, but he was almost an hour late.', '2026-10-13 12:00:00'),
  (13, 14, 2, 'The final price was higher than on the profile and he didn''t explain why.', '2026-10-16 15:00:00'),
  (14, 16, 5, 'Kristīne did a fantastic job, the kitchen looks brand new.', '2026-10-19 11:00:00'),
  (15, 15, 5, 'Came late in the evening and stopped the leak. Thank you!', '2026-10-19 23:00:00'),
  (16, 17, 5, 'Perfectly even walls, very clean work.', '2026-10-21 10:00:00'),
  (17, 18, 4, 'Fixed the dishwasher, had to order a part so it took two visits.', '2026-10-22 17:00:00'),
  (18, 19, 5, 'Found the problem in the fuse box that two others couldn''t find.', '2026-10-25 12:00:00'),
  (19, 20, 5, 'Oven and hood look like new.', '2026-10-26 11:00:00'),
  (20, 21, 5, 'Came the same evening and unblocked the drain. Lifesaver.', '2026-10-28 21:00:00'),
  (21, 23, 4, 'Good job, a few spots on the windows were missed.', '2026-11-02 11:00:00'),
  (22, 22, 4, 'Solid work, took longer than expected.', '2026-11-03 12:00:00'),
  (23, 24, 4, 'Neat work, kitchen cabinets are straight and solid.', '2026-11-04 12:00:00'),
  (24, 25, 4, 'Good work, a bit expensive for one switch.', '2026-11-06 17:00:00'),
  (25, 26, 5, 'Windows are crystal clear, very careful with the frames.', '2026-11-08 13:00:00'),
  (26, 27, 5, 'Replaced the bearings, now it is quiet.', '2026-11-10 14:00:00'),
  (27, 28, 4, 'Fixed it, but had to come back for a missing part.', '2026-11-11 11:00:00'),
  (28, 29, 5, 'Found the leak fast and explained the cause.', '2026-11-13 16:00:00'),
  (29, 33, 5, 'Excellent result, friendly and fast.', '2026-11-15 12:00:00'),
  (30, 31, 4, 'Unblocked it quickly, but left a bit of mess.', '2026-11-17 22:00:00');

-- Reports (3)
INSERT INTO reports (report_id, reporter_id, worker_id, reason, details, status, resolved_by, created_at, resolved_at) VALUES
  (1, 10, 16, 'fake_profile', 'Asked for prepayment by bank transfer before the visit and stopped answering.', 'open', NULL, '2026-11-17 21:15:00', NULL),
  (2, 11, 10, 'no_show', 'Booked for 14 October, the worker did not come and did not call.', 'resolved', 1, '2026-10-14 12:30:00', '2026-10-15 10:00:00'),
  (3, 9, 15, 'wrong_price', 'The final price was higher than the price on the profile.', 'dismissed', 1, '2026-10-16 09:40:00', '2026-10-17 11:20:00');
