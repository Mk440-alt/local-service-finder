# Database — Local Service Finder

MySQL 8 database for Local Service Finder: 11 tables, 1 view, double-booking protection and sample data.

![ER diagram](er_diagram.png)

## Files

| File | What it is |
| --- | --- |
| `local_service_finder.sql` | The whole database in one file: tables, keys, view, double-booking protection and sample data. **Drops and recreates** `local_service_finder`. |
| `migration_002_double_booking.sql` | Upgrade for a database created with the first version of the file (the Railway DB). Keeps all data. Run once. |
| `check_database.sql` | Checks that tables, keys, data and the protection are in place. Expected results are written above each query. |
| `check_protection.sql` | Queries that **must fail**: bad rating, duplicate email, overlapping booking and so on. Run them one by one. |
| `er_diagram.png` | ER diagram. |

## Load it

- **New local database:** MySQL Workbench → File → Open SQL Script → `local_service_finder.sql` → Run Script.
- **Existing database from the first version:** run `migration_002_double_booking.sql` once.

## Connection

The team database runs on Railway (MySQL 8), database name `local_service_finder`. Host, port, user and password are sent privately. **Never commit them.**

ASP.NET Core (Pomelo.EntityFrameworkCore.MySql). Keep the string in user secrets or an environment variable, not in `appsettings.json`:

```
Server=<host>;Port=<port>;Database=local_service_finder;User=<user>;Password=<password>;
```

If the backend is deployed as a service in the same Railway project, set `ConnectionStrings__DefaultConnection` to the following, so traffic stays inside Railway:

```
Server=${{MySQL.MYSQLHOST}};Port=${{MySQL.MYSQLPORT}};Database=local_service_finder;User=${{MySQL.MYSQLUSER}};Password=${{MySQL.MYSQLPASSWORD}};
```

## Double-booking protection

The database itself refuses two overlapping active bookings for the same worker, including two requests that arrive at the same moment.

- `bookings.worker_id` is **filled automatically** from the service by a trigger. The backend does not need to send it, and any value it sends is replaced.
- `bookings.duration_minutes` (default 60) gives the length of the appointment. `end_at` is calculated by MySQL.
- Times are on a **15-minute grid** (10:00, 10:15, …). Durations are **multiples of 15**, between 15 and 600.
- Every `pending` or `accepted` booking reserves its 15-minute slots in `booking_slots`, whose primary key is `(worker_id, slot_start)`. An overlap would need the same slot twice, which the key forbids. InnoDB checks keys with locks, so with two simultaneous requests the second waits for the first and then fails.
- `declined`, `completed` and `cancelled` bookings free their slots. Changing the time, duration or status re-reserves the slots.
- Back-to-back appointments are fine: 10:00–11:00 and 11:00–12:00.
- The backend never writes to `booking_slots`. The triggers fill and clean it.

**Error for the backend:** MySQL error **1644** (SQLSTATE `45000`) with the message `Double booking: the worker already has a booking at this time`. Map it to **HTTP 409 Conflict**. An off-grid time or a wrong duration gives error **3819** (check constraint), which maps to 400.

## Sample data

27 users (1 admin, 10 customers, 16 workers), 12 Riga districts, 7 categories, 31 services, 46 bookings, 30 reviews and 3 reports. Every test account has the password `Test1234!`, stored as a BCrypt hash that you can verify with BCrypt.Net-Next.

| Role | Email |
| --- | --- |
| Admin | `admin@example.com` |
| Customer | `anna.ozola@example.com` |
| Worker | `andris.kalnins@example.com` |
| Fake worker (open report) | `master247@example.com` |
