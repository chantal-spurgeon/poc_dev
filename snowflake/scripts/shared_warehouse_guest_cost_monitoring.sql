/* =============================================================================
   Shared-warehouse guest cost LOGGING  (no alerts, no email)
   -----------------------------------------------------------------------------
   A large warehouse is used by two service accounts (SVC_TDL, SVC_LAKE_ETL).
   A group of users ("guests")
   has temporary access. Once a day, log each guest's compute credits and the
   percent increase they caused over the service accounts' combined usage.

   Objects (all in COMMON.ADMIN):
     WH_SHARED_COST_CONFIG       which warehouse + which service accounts form the baseline
     WH_GUEST_COST_HOURLY_V      per guest per hour: credits (used by the procedure)
     WH_GUEST_COST_DAILY_LOG     the log: one row per guest per day + an _ALL_GUESTS_ row
     LOG_WH_GUEST_COST(days)     writes/refreshes the log for the last N days (idempotent)
     LOG_WH_GUEST_COST_TASK      serverless task, daily 10:05 Central

   Definitions (per warehouse, per day, Central time)
     billed_credits    = what the warehouse billed for compute that day
                         (WAREHOUSE_METERING_HISTORY.CREDITS_USED_COMPUTE)
     guest_credits     = credits the guests added:
                           - hours when neither service account ran: the
                             whole billed hour (incl. resume + idle tail),
                             split among guests by usage
                           - hours a service account also ran: only the
                             credits Snowflake attributes to guest queries
     baseline_credits  = billed_credits - all guests' guest_credits
                         (≈ what SVC_TDL + SVC_LAKE_ETL alone would have cost)
     pct_increase      = 100 * guest_credits / baseline_credits
                         On a guest row: that user's share of the increase.
                         On the _ALL_GUESTS_ row: the total increase.
                         NULL if neither service account ran that day.
   Estimates are hour-granular. Source data lags up to 8 hours, so the daily run
   refreshes the last 3 days to pick up late-arriving rows.

   Placeholders: BIG_WH, MONITORING_ALERT_ADMIN
   ============================================================================= */


/* -----------------------------------------------------------------------------
   0. Privileges
   ----------------------------------------------------------------------------- */
USE ROLE ACCOUNTADMIN;

GRANT DATABASE ROLE SNOWFLAKE.USAGE_VIEWER TO ROLE MONITORING_ALERT_ADMIN;  -- attribution + metering views
GRANT EXECUTE TASK         ON ACCOUNT TO ROLE MONITORING_ALERT_ADMIN;
GRANT EXECUTE MANAGED TASK ON ACCOUNT TO ROLE MONITORING_ALERT_ADMIN;       -- serverless task
GRANT USAGE            ON DATABASE COMMON       TO ROLE MONITORING_ALERT_ADMIN;
GRANT USAGE            ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE TABLE     ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE VIEW      ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE PROCEDURE ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE TASK      ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;

USE ROLE MONITORING_ALERT_ADMIN;
USE SCHEMA COMMON.ADMIN;


/* -----------------------------------------------------------------------------
   1. Config
   ----------------------------------------------------------------------------- */
CREATE TABLE IF NOT EXISTS COMMON.ADMIN.WH_SHARED_COST_CONFIG (
  warehouse_name   VARCHAR       NOT NULL,   -- upper case, as Snowflake stores it
  owner_user_name  VARCHAR       NOT NULL,   -- baseline service account (one row each)
  is_active        BOOLEAN       NOT NULL DEFAULT TRUE,
  added_on         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
  notes            VARCHAR
);

-- One row per baseline (service) account per warehouse. Everyone else on the
-- warehouse is a guest. To add/remove a baseline account later, add/deactivate a row.
MERGE INTO COMMON.ADMIN.WH_SHARED_COST_CONFIG t
USING (
    SELECT column1 AS warehouse_name, column2 AS owner_user_name
    FROM VALUES ('BIG_WH', 'SVC_TDL'),
                ('BIG_WH', 'SVC_LAKE_ETL')
) s
   ON t.warehouse_name = s.warehouse_name AND t.owner_user_name = s.owner_user_name
WHEN NOT MATCHED THEN INSERT (warehouse_name, owner_user_name, notes)
  VALUES (s.warehouse_name, s.owner_user_name,
          'Temporary guest access, monitoring started ' || TO_VARCHAR(CURRENT_DATE()));


/* -----------------------------------------------------------------------------
   2. Hourly guest credits (feeds the log)
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE VIEW COMMON.ADMIN.WH_GUEST_COST_HOURLY_V
  COMMENT = 'Per guest user per hour on shared warehouses: attributed and incremental credits (baseline service accounts excluded)'
AS
WITH owners AS (     -- baseline accounts (one row per warehouse/account)
    SELECT warehouse_name, owner_user_name
    FROM COMMON.ADMIN.WH_SHARED_COST_CONFIG WHERE is_active
),
wh AS (             -- monitored warehouses (one row each, so joins don't fan out)
    SELECT DISTINCT warehouse_name FROM owners
),
q AS (
    SELECT a.warehouse_name,
           DATE_TRUNC('hour', a.start_time)                          AS usage_hour,
           a.user_name,
           IFF(o.owner_user_name IS NOT NULL, 'OWNER', 'GUEST')      AS user_class,
           COUNT(*)                                                  AS query_count,
           SUM(a.credits_attributed_compute
               + COALESCE(a.credits_used_query_acceleration, 0))     AS attributed_credits
    FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_ATTRIBUTION_HISTORY a
    JOIN wh w
      ON w.warehouse_name = a.warehouse_name
    LEFT JOIN owners o
      ON o.warehouse_name = a.warehouse_name AND o.owner_user_name = a.user_name
    WHERE a.start_time >= DATEADD('day', -90, CURRENT_DATE())
    GROUP BY 1, 2, 3, 4
),
hour_totals AS (
    SELECT warehouse_name, usage_hour,
           SUM(IFF(user_class = 'OWNER', attributed_credits, 0)) AS owner_credits,
           SUM(IFF(user_class = 'GUEST', attributed_credits, 0)) AS guest_credits
    FROM q
    GROUP BY 1, 2
),
metered AS (
    SELECT m.warehouse_name, m.start_time AS usage_hour, m.credits_used_compute AS billed_credits
    FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY m
    JOIN wh w ON w.warehouse_name = m.warehouse_name
    WHERE m.start_time >= DATEADD('day', -90, CURRENT_DATE())
)
SELECT q.warehouse_name,
       q.usage_hour,
       q.user_name,
       q.query_count,
       q.attributed_credits,
       IFF(h.owner_credits = 0, 'GUEST_ONLY', 'SHARED')              AS hour_type,
       CASE
         WHEN h.owner_credits = 0 AND h.guest_credits > 0
           THEN COALESCE(m.billed_credits, q.attributed_credits) * q.attributed_credits / h.guest_credits
         ELSE q.attributed_credits
       END                                                           AS guest_credits
FROM q
JOIN hour_totals h
  ON h.warehouse_name = q.warehouse_name AND h.usage_hour = q.usage_hour
LEFT JOIN metered m
  ON m.warehouse_name = q.warehouse_name AND m.usage_hour = q.usage_hour
WHERE q.user_class = 'GUEST';


/* -----------------------------------------------------------------------------
   3. Daily log table
   ----------------------------------------------------------------------------- */
CREATE TABLE IF NOT EXISTS COMMON.ADMIN.WH_GUEST_COST_DAILY_LOG (
  usage_date         DATE          NOT NULL,
  warehouse_name     VARCHAR       NOT NULL,
  user_name          VARCHAR       NOT NULL,   -- guest user, or '_ALL_GUESTS_' for the day total
  query_count        NUMBER,
  guest_credits      NUMBER(18,6),             -- credits this guest (or all guests) added
  billed_credits     NUMBER(18,6),             -- warehouse compute billed that day
  baseline_credits   NUMBER(18,6),             -- billed minus all guests ≈ both service accounts alone
  pct_increase       NUMBER(9,2),              -- 100 * guest_credits / baseline_credits
  logged_at          TIMESTAMP_LTZ NOT NULL
)
COMMENT = 'Daily guest compute credits and % increase on shared warehouses (written by LOG_WH_GUEST_COST)';


/* -----------------------------------------------------------------------------
   4. Logging procedure (re-runnable: MERGEs the last N full days)
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE PROCEDURE COMMON.ADMIN.LOG_WH_GUEST_COST(DAYS_BACK NUMBER)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER   -- caller = task owner role; lets the proc pin the session timezone
AS
$$
BEGIN
  ALTER SESSION SET TIMEZONE = 'America/Chicago';   -- day boundaries in Central time

  MERGE INTO COMMON.ADMIN.WH_GUEST_COST_DAILY_LOG t
  USING (
      WITH cfg AS (   -- DISTINCT: config has one row per baseline account
          SELECT DISTINCT warehouse_name
          FROM COMMON.ADMIN.WH_SHARED_COST_CONFIG WHERE is_active
      ),
      guest AS (   -- per guest per day
          SELECT warehouse_name, TO_DATE(usage_hour) AS usage_date, user_name,
                 SUM(query_count) AS query_count, SUM(guest_credits) AS guest_credits
          FROM COMMON.ADMIN.WH_GUEST_COST_HOURLY_V
          WHERE usage_hour >= DATEADD('day', -:DAYS_BACK, CURRENT_DATE())
            AND usage_hour <  CURRENT_DATE()
          GROUP BY 1, 2, 3
      ),
      billed AS (  -- warehouse bill per day (includes days with no guests)
          SELECT m.warehouse_name, TO_DATE(m.start_time) AS usage_date,
                 SUM(m.credits_used_compute) AS billed_credits
          FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY m
          JOIN cfg c ON c.warehouse_name = m.warehouse_name
          WHERE m.start_time >= DATEADD('day', -:DAYS_BACK, CURRENT_DATE())
            AND m.start_time <  CURRENT_DATE()
          GROUP BY 1, 2
      ),
      totals AS (
          SELECT b.warehouse_name, b.usage_date, b.billed_credits,
                 COALESCE(SUM(g.query_count), 0)   AS all_guest_queries,
                 COALESCE(SUM(g.guest_credits), 0) AS all_guest_credits
          FROM billed b
          LEFT JOIN guest g
            ON g.warehouse_name = b.warehouse_name AND g.usage_date = b.usage_date
          GROUP BY 1, 2, 3
      ),
      rows_out AS (
          SELECT g.warehouse_name, g.usage_date, g.user_name, g.query_count, g.guest_credits
          FROM guest g
          UNION ALL
          SELECT warehouse_name, usage_date, '_ALL_GUESTS_', all_guest_queries, all_guest_credits
          FROM totals
      )
      SELECT r.usage_date, r.warehouse_name, r.user_name, r.query_count,
             r.guest_credits,
             t.billed_credits,
             t.billed_credits - t.all_guest_credits                                   AS baseline_credits,
             ROUND(100 * r.guest_credits
                   / NULLIF(t.billed_credits - t.all_guest_credits, 0), 2)           AS pct_increase
      FROM rows_out r
      JOIN totals t
        ON t.warehouse_name = r.warehouse_name AND t.usage_date = r.usage_date
  ) s
  ON  t.usage_date     = s.usage_date
  AND t.warehouse_name = s.warehouse_name
  AND t.user_name      = s.user_name
  WHEN MATCHED THEN UPDATE SET
       query_count      = s.query_count,
       guest_credits    = s.guest_credits,
       billed_credits   = s.billed_credits,
       baseline_credits = s.baseline_credits,
       pct_increase     = s.pct_increase,
       logged_at        = CURRENT_TIMESTAMP()
  WHEN NOT MATCHED THEN INSERT
       (usage_date, warehouse_name, user_name, query_count, guest_credits,
        billed_credits, baseline_credits, pct_increase, logged_at)
  VALUES
       (s.usage_date, s.warehouse_name, s.user_name, s.query_count, s.guest_credits,
        s.billed_credits, s.baseline_credits, s.pct_increase, CURRENT_TIMESTAMP());

  RETURN 'Logged last ' || DAYS_BACK || ' day(s): ' || SQLROWCOUNT || ' row(s) merged';
END;
$$;


/* -----------------------------------------------------------------------------
   5. Daily task (serverless). Refreshes the last 3 days to catch late data.
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE TASK COMMON.ADMIN.LOG_WH_GUEST_COST_TASK
  SCHEDULE = 'USING CRON 5 10 * * * America/Chicago'
  USER_TASK_MANAGED_INITIAL_WAREHOUSE_SIZE = 'XSMALL'
  TIMEZONE = 'America/Chicago'          -- day boundaries in Central time
  COMMENT  = 'Daily log of guest credits / % increase on shared warehouses'
AS
  CALL COMMON.ADMIN.LOG_WH_GUEST_COST(3);

ALTER TASK COMMON.ADMIN.LOG_WH_GUEST_COST_TASK RESUME;


/* -----------------------------------------------------------------------------
   6. Checks
      No backfill: guest access and this task go live together. The first run
      looks back 3 days; days before access simply log _ALL_GUESTS_ = 0.
   ----------------------------------------------------------------------------- */
-- Daily totals: how much the guests added
SELECT usage_date, warehouse_name, query_count, guest_credits,
       billed_credits, baseline_credits, pct_increase
FROM COMMON.ADMIN.WH_GUEST_COST_DAILY_LOG
WHERE user_name = '_ALL_GUESTS_'
ORDER BY usage_date DESC;

-- Per guest, last 30 days
SELECT user_name,
       SUM(query_count)    AS queries,
       SUM(guest_credits)  AS credits_added,
       ROUND(100 * SUM(guest_credits) / NULLIF(SUM(baseline_credits), 0), 2) AS pct_increase_30d
FROM (
    SELECT l.user_name, l.query_count, l.guest_credits, a.baseline_credits
    FROM COMMON.ADMIN.WH_GUEST_COST_DAILY_LOG l
    JOIN COMMON.ADMIN.WH_GUEST_COST_DAILY_LOG a
      ON a.usage_date = l.usage_date AND a.warehouse_name = l.warehouse_name
     AND a.user_name = '_ALL_GUESTS_'
    WHERE l.user_name <> '_ALL_GUESTS_'
      AND l.usage_date >= DATEADD('day', -30, CURRENT_DATE())
)
GROUP BY user_name
ORDER BY credits_added DESC;

-- Task run history
SELECT name, state, scheduled_time, completed_time, return_value, error_message
FROM TABLE(COMMON.INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'LOG_WH_GUEST_COST_TASK'))
ORDER BY scheduled_time DESC
LIMIT 20;


/* -----------------------------------------------------------------------------
   7. Teardown when guest access ends
   ----------------------------------------------------------------------------- */
-- ALTER TASK  COMMON.ADMIN.LOG_WH_GUEST_COST_TASK SUSPEND;
-- UPDATE COMMON.ADMIN.WH_SHARED_COST_CONFIG SET is_active = FALSE WHERE warehouse_name = 'BIG_WH';
-- (Keep WH_GUEST_COST_DAILY_LOG for the record, or drop everything:)
-- DROP TASK      COMMON.ADMIN.LOG_WH_GUEST_COST_TASK;
-- DROP PROCEDURE COMMON.ADMIN.LOG_WH_GUEST_COST(NUMBER);
-- DROP VIEW      COMMON.ADMIN.WH_GUEST_COST_HOURLY_V;
-- DROP TABLE     COMMON.ADMIN.WH_SHARED_COST_CONFIG;
