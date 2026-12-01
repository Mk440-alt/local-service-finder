-- =====================================================================
--  Local Service Finder — migration 002: appointment duration +
--  database-level double-booking protection
--
--  For a database that was created with the FIRST version of
--  local_service_finder.sql (e.g. the Railway database).
--  Keeps all existing data. Run once (Workbench: Run Script).
--
--  Adds to bookings: worker_id (filled automatically from the service),
--  duration_minutes, end_at (generated), index, FK to worker_profiles,
--  CHECKs (15-minute grid, duration); new table booking_slots;
--  procedure sp_reserve_booking_slots and four triggers on bookings.
-- =====================================================================

USE local_service_finder;
SET @old_safe_updates = @@SQL_SAFE_UPDATES;
SET SQL_SAFE_UPDATES = 0;

-- 1. new columns (worker_id NULL for a moment, until it is filled)
ALTER TABLE bookings
  ADD COLUMN worker_id INT NULL AFTER service_id,
  ADD COLUMN duration_minutes SMALLINT NOT NULL DEFAULT 60 AFTER scheduled_at;

-- 2. fill them for the existing bookings (updated_at is kept as it was)
UPDATE bookings b
JOIN services s ON s.service_id = b.service_id
SET b.worker_id = s.worker_id,
    b.duration_minutes = CASE s.category_id
                           WHEN 1 THEN 90   -- Plumbing
                           WHEN 2 THEN 90   -- Electrical
                           WHEN 3 THEN 180  -- Cleaning
                           WHEN 4 THEN 480  -- Painting
                           WHEN 5 THEN 120  -- Furniture Assembly
                           WHEN 6 THEN 90   -- Appliance Repair
                           ELSE 60          -- Urgent Home Help and others
                         END,
    b.updated_at = b.updated_at;

-- 3. constraints, generated column and index
ALTER TABLE bookings
  MODIFY COLUMN worker_id INT NOT NULL,
  ADD COLUMN end_at DATETIME GENERATED ALWAYS AS (scheduled_at + INTERVAL duration_minutes MINUTE) STORED AFTER duration_minutes,
  ADD KEY ix_bookings_worker_time (worker_id, scheduled_at, end_at),
  ADD CONSTRAINT fk_bookings_worker FOREIGN KEY (worker_id)
    REFERENCES worker_profiles (worker_id) ON DELETE RESTRICT,
  ADD CONSTRAINT chk_bookings_duration CHECK (duration_minutes BETWEEN 15 AND 600 AND duration_minutes % 15 = 0),
  ADD CONSTRAINT chk_bookings_grid CHECK (MINUTE(scheduled_at) % 15 = 0 AND SECOND(scheduled_at) = 0);

SET SQL_SAFE_UPDATES = @old_safe_updates;

-- 4. table with the reserved 15-minute slots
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

-- 5. slots for the bookings that are already pending/accepted
INSERT INTO booking_slots (worker_id, slot_start, booking_id)
WITH RECURSIVE n AS (SELECT 0 AS k UNION ALL SELECT k + 1 FROM n WHERE k < 39)
SELECT b.worker_id, b.scheduled_at + INTERVAL (n.k * 15) MINUTE, b.booking_id
FROM bookings b
JOIN n ON n.k * 15 < b.duration_minutes
WHERE b.status IN ('pending', 'accepted');

-- 6. procedure + triggers (same as in local_service_finder.sql)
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
