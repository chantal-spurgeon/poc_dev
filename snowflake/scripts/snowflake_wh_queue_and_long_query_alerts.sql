/* =============================================================================
   Snowflake alerts
     1) Warehouse queueing      WARNING  > 5 queued queries on a warehouse
                                CRITICAL > 10 queued queries on a warehouse
     2) Long-running queries    WARNING  running > 15 minutes  (queue time excluded)
                                CRITICAL running > 30 minutes  (queue time excluded)
     3) Blocked queries         WARNING  BLOCKED on a lock > 5 minutes

   Design notes
   - All alerts are SERVERLESS (no WAREHOUSE param), so a 1-minute schedule
     does not keep a warehouse awake 24/7.
   - Detection uses the QUERY_HISTORY() *table function* (near real time).
     It is NOT a view: it won't appear in INFORMATION_SCHEMA.VIEWS or the object
     browser, but it exists in every database's INFORMATION_SCHEMA and is called
     as TABLE(COMMON.INFORMATION_SCHEMA.QUERY_HISTORY(...)). It returns
     account-wide results whichever database you call it through.
     ALERT_HISTORY() (section 4) is also a table function.
     The ACCOUNT_USAGE.QUERY_HISTORY view lags by up to ~45 min, so it's no use here.
   - QUERY_HISTORY() cannot be called from a stored procedure, so the query
     lives in the alert CONDITION. The action passes the condition's query ID to
     a procedure, which reads the results with RESULT_SCAN.
   - De-duplication: every notification is logged to ALERT_NOTIFICATION_LOG.
       * Queue: re-notify a warehouse at most every 15 min per severity;
         WARNING -> CRITICAL escalation always notifies right away.
       * Long-running: notify once per query at WARNING and once at CRITICAL.
   - All objects live in COMMON.ADMIN.
   - Replace placeholders: MONITORING_ALERT_ADMIN (role), MONITORING_EMAIL_INT,
     dba-team@yourco.com
   ============================================================================= */


/* -----------------------------------------------------------------------------
   0. Role, privileges, objects
   ----------------------------------------------------------------------------- */
USE ROLE ACCOUNTADMIN;

CREATE ROLE IF NOT EXISTS MONITORING_ALERT_ADMIN;
GRANT ROLE MONITORING_ALERT_ADMIN TO ROLE SYSADMIN;

GRANT EXECUTE ALERT         ON ACCOUNT TO ROLE MONITORING_ALERT_ADMIN;
GRANT EXECUTE MANAGED ALERT ON ACCOUNT TO ROLE MONITORING_ALERT_ADMIN;  -- serverless alerts

-- Email channel. Recipients must be verified email addresses of Snowflake users.
-- (For Slack/Teams/PagerDuty, use a TYPE = WEBHOOK integration and
--  SYSTEM$SEND_SNOWFLAKE_NOTIFICATION instead of SYSTEM$SEND_EMAIL.)
CREATE NOTIFICATION INTEGRATION IF NOT EXISTS MONITORING_EMAIL_INT
  TYPE = EMAIL
  ENABLED = TRUE
  ALLOWED_RECIPIENTS = ('dba-team@yourco.com');
GRANT USAGE ON INTEGRATION MONITORING_EMAIL_INT TO ROLE MONITORING_ALERT_ADMIN;

-- QUERY_HISTORY() only shows OTHER users' queries if the role has MONITOR (or
-- OPERATE) on the warehouse they ran on. Grant MONITOR on every existing warehouse.
-- There are no future grants for warehouses, so add this grant to your
-- warehouse-provisioning code (e.g. Terraform) for new warehouses.
SHOW WAREHOUSES;
EXECUTE IMMEDIATE $$
DECLARE
  c CURSOR FOR SELECT "name" AS wh FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
BEGIN
  FOR r IN c DO
    EXECUTE IMMEDIATE 'GRANT MONITOR ON WAREHOUSE "' || r.wh || '" TO ROLE MONITORING_ALERT_ADMIN';
  END FOR;
  RETURN 'done';
END;
$$;

-- All objects live in the existing COMMON.ADMIN schema (no new db/schema).
-- Grant only what's needed to create these objects there.
GRANT USAGE            ON DATABASE COMMON       TO ROLE MONITORING_ALERT_ADMIN;
GRANT USAGE            ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE TABLE     ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;  -- also covers the temp table
GRANT CREATE PROCEDURE ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;
GRANT CREATE ALERT     ON SCHEMA   COMMON.ADMIN TO ROLE MONITORING_ALERT_ADMIN;


USE ROLE MONITORING_ALERT_ADMIN;
USE SCHEMA COMMON.ADMIN;

CREATE TABLE IF NOT EXISTS COMMON.ADMIN.ALERT_NOTIFICATION_LOG (
  event_ts      TIMESTAMP_LTZ NOT NULL,
  alert_name    VARCHAR       NOT NULL,   -- WH_QUEUE | LONG_RUNNING_QUERY
  entity_key    VARCHAR       NOT NULL,   -- warehouse name or query_id
  severity      VARCHAR       NOT NULL,   -- WARNING | CRITICAL
  metric_value  NUMBER,                   -- queued count or running minutes
  details       VARIANT
);


/* -----------------------------------------------------------------------------
   1. WAREHOUSE QUEUE ALERT
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE PROCEDURE COMMON.ADMIN.NOTIFY_WH_QUEUE(CONDITION_QUERY_ID VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER          -- caller's rights so RESULT_SCAN can see the alert's condition query
AS
$$
DECLARE
  v_run_ts     TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP();
  v_new        INTEGER       DEFAULT 0;
  v_critical   INTEGER       DEFAULT 0;
  v_lines      VARCHAR;
  v_subject    VARCHAR;
  v_body       VARCHAR;
BEGIN
  INSERT INTO COMMON.ADMIN.ALERT_NOTIFICATION_LOG
         (event_ts, alert_name, entity_key, severity, metric_value, details)
  SELECT :v_run_ts, 'WH_QUEUE', h.warehouse_name, h.severity, h.queued_count,
         OBJECT_CONSTRUCT('oldest_queued_since', h.oldest_queued_since,
                          'running_count',       h.running_count)
  FROM (
      SELECT warehouse_name, queued_count, running_count, oldest_queued_since,
             IFF(queued_count > 10, 'CRITICAL', 'WARNING') AS severity
      FROM TABLE(RESULT_SCAN(:CONDITION_QUERY_ID))
  ) h
  WHERE NOT EXISTS (
      SELECT 1
      FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG e
      WHERE e.alert_name = 'WH_QUEUE'
        AND e.entity_key = h.warehouse_name
        AND e.event_ts  >= DATEADD('minute', -15, :v_run_ts)
        AND (e.severity = h.severity OR e.severity = 'CRITICAL')   -- escalation still notifies
  );

  SELECT COUNT(*),
         COUNT_IF(severity = 'CRITICAL'),
         LISTAGG(severity || '  ' || entity_key || ': ' || metric_value || ' queued, '
                 || details:running_count::VARCHAR || ' running, oldest queued since '
                 || TO_VARCHAR(details:oldest_queued_since::TIMESTAMP_LTZ, 'YYYY-MM-DD HH24:MI:SS TZH:TZM'),
                 '\n') WITHIN GROUP (ORDER BY metric_value DESC)
    INTO :v_new, :v_critical, :v_lines
  FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG
  WHERE alert_name = 'WH_QUEUE' AND event_ts = :v_run_ts;

  IF (v_new > 0) THEN
    v_subject := '[Snowflake ' || IFF(v_critical > 0, 'CRITICAL', 'WARNING') || '] Warehouse queueing on '
                 || CURRENT_ACCOUNT_NAME();
    v_body    := 'Queued-query thresholds: WARNING > 5, CRITICAL > 10.\n\n' || v_lines ||
                 '\n\nConsider: multi-cluster scale-out, a larger size, or MAX_CONCURRENCY_LEVEL review.';
    CALL SYSTEM$SEND_EMAIL('MONITORING_EMAIL_INT', 'dba-team@yourco.com', :v_subject, :v_body);
  END IF;

  RETURN v_new || ' new notification(s)';
END;
$$;

CREATE OR REPLACE ALERT COMMON.ADMIN.WH_QUEUE_ALERT
  SCHEDULE = '1 MINUTE'             -- serverless: no WAREHOUSE parameter
  COMMENT  = 'WARNING >5 / CRITICAL >10 queued queries per warehouse'
  IF (EXISTS (
      SELECT warehouse_name,
             COUNT_IF(UPPER(execution_status) = 'QUEUED')  AS queued_count,
             COUNT_IF(UPPER(execution_status) = 'RUNNING') AS running_count,
             MIN(IFF(UPPER(execution_status) = 'QUEUED', start_time, NULL)) AS oldest_queued_since
      FROM TABLE(COMMON.INFORMATION_SCHEMA.QUERY_HISTORY(
               END_TIME_RANGE_START => DATEADD('minute', -5, CURRENT_TIMESTAMP()),
               -- END_TIME_RANGE_END omitted on purpose: that's what includes in-flight queries
               RESULT_LIMIT         => 10000))
      WHERE UPPER(execution_status) IN ('QUEUED', 'RUNNING')
        AND warehouse_name IS NOT NULL
      GROUP BY warehouse_name
      HAVING COUNT_IF(UPPER(execution_status) = 'QUEUED') > 5
  ))
  THEN
    CALL COMMON.ADMIN.NOTIFY_WH_QUEUE(SNOWFLAKE.ALERT.GET_CONDITION_QUERY_UUID());


/* -----------------------------------------------------------------------------
   2. LONG-RUNNING QUERY ALERT
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE PROCEDURE COMMON.ADMIN.NOTIFY_LONG_RUNNING(CONDITION_QUERY_ID VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
  v_run_ts     TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP();
  v_new        INTEGER       DEFAULT 0;
  v_critical   INTEGER       DEFAULT 0;
  v_lines      VARCHAR;
  v_subject    VARCHAR;
  v_body       VARCHAR;
BEGIN
  INSERT INTO COMMON.ADMIN.ALERT_NOTIFICATION_LOG
         (event_ts, alert_name, entity_key, severity, metric_value, details)
  SELECT :v_run_ts, 'LONG_RUNNING_QUERY', h.query_id, h.severity, h.running_minutes,
         OBJECT_CONSTRUCT('user_name', h.user_name, 'role_name', h.role_name,
                          'warehouse_name', h.warehouse_name, 'warehouse_size', h.warehouse_size,
                          'start_time', h.start_time, 'queued_minutes', h.queued_minutes,
                          'query_snippet', h.query_snippet)
  FROM (
      SELECT *, IFF(running_minutes > 30, 'CRITICAL', 'WARNING') AS severity
      FROM TABLE(RESULT_SCAN(:CONDITION_QUERY_ID))
  ) h
  WHERE NOT EXISTS (                                   -- once per query per severity
      SELECT 1
      FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG e
      WHERE e.alert_name = 'LONG_RUNNING_QUERY'
        AND e.entity_key = h.query_id
        AND e.event_ts  >= DATEADD('day', -1, :v_run_ts)
        AND (e.severity = h.severity OR e.severity = 'CRITICAL')
  );

  SELECT COUNT(*),
         COUNT_IF(severity = 'CRITICAL'),
         LISTAGG(severity || '  ' || metric_value || ' min running (+'
                 || COALESCE(details:queued_minutes::VARCHAR, '0') || ' min queued) | ' || entity_key
                 || ' | user=' || details:user_name::VARCHAR
                 || ' role=' || details:role_name::VARCHAR
                 || ' wh='   || COALESCE(details:warehouse_name::VARCHAR, '-')
                 || ' ('     || COALESCE(details:warehouse_size::VARCHAR, '-') || ')'
                 || '\n    ' || COALESCE(details:query_snippet::VARCHAR, ''),
                 '\n\n') WITHIN GROUP (ORDER BY metric_value DESC)
    INTO :v_new, :v_critical, :v_lines
  FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG
  WHERE alert_name = 'LONG_RUNNING_QUERY' AND event_ts = :v_run_ts;

  IF (v_new > 0) THEN
    v_subject := '[Snowflake ' || IFF(v_critical > 0, 'CRITICAL', 'WARNING') || '] '
                 || v_new || ' long-running quer' || IFF(v_new = 1, 'y', 'ies') || ' on ' || CURRENT_ACCOUNT_NAME();
    v_body    := 'Thresholds: WARNING > 15 min, CRITICAL > 30 min of actual run time (queue time excluded).\n\n'
                 || v_lines
                 || '\n\nTo cancel: SELECT SYSTEM$CANCEL_QUERY(''<query_id>'');';
    CALL SYSTEM$SEND_EMAIL('MONITORING_EMAIL_INT', 'dba-team@yourco.com', :v_subject, :v_body);
  END IF;

  RETURN v_new || ' new notification(s)';
END;
$$;

CREATE OR REPLACE ALERT COMMON.ADMIN.LONG_RUNNING_QUERY_ALERT
  SCHEDULE = '5 MINUTE'
  COMMENT  = 'WARNING >15 min / CRITICAL >30 min running queries'
  IF (EXISTS (
      SELECT query_id, user_name, role_name, warehouse_name, warehouse_size, start_time,
             FLOOR(run_seconds / 60)    AS running_minutes,   -- actual run time, queue excluded
             FLOOR(queued_seconds / 60) AS queued_minutes,
             query_snippet
      FROM (
          SELECT query_id, user_name, role_name, warehouse_name, warehouse_size, start_time,
                 -- time waiting: warehouse overloaded + warehouse provisioning/resuming + repair
                 ( COALESCE(queued_overload_time, 0)
                 + COALESCE(queued_provisioning_time, 0)
                 + COALESCE(queued_repair_time, 0) ) / 1000                AS queued_seconds,
                 DATEDIFF('second', start_time, CURRENT_TIMESTAMP())
                   - ( COALESCE(queued_overload_time, 0)
                     + COALESCE(queued_provisioning_time, 0)
                     + COALESCE(queued_repair_time, 0) ) / 1000            AS run_seconds,
                 LEFT(REGEXP_REPLACE(query_text, '\\s+', ' '), 300)        AS query_snippet
          FROM TABLE(COMMON.INFORMATION_SCHEMA.QUERY_HISTORY(
                   END_TIME_RANGE_START => DATEADD('minute', -10, CURRENT_TIMESTAMP()),
                   RESULT_LIMIT         => 10000))
          WHERE UPPER(execution_status) = 'RUNNING'                 -- excludes QUEUED / RESUMING_WAREHOUSE
            AND start_time <= DATEADD('minute', -15, CURRENT_TIMESTAMP())   -- cheap pre-filter
            -- Optional: exclude known long ETL, e.g.
            -- AND warehouse_name NOT IN ('ETL_LARGE_WH')
      )
      WHERE run_seconds > 15 * 60
  ))
  THEN
    CALL COMMON.ADMIN.NOTIFY_LONG_RUNNING(SNOWFLAKE.ALERT.GET_CONDITION_QUERY_UUID());


/* -----------------------------------------------------------------------------
   2b. BLOCKED QUERY ALERT  (lock waits - separate root cause from queueing)
       WARNING when a query has been BLOCKED for > 5 minutes. Notifies once per query.

   How "time blocked" is measured, belt and braces:
     - TRANSACTION_BLOCKED_TIME from QUERY_HISTORY (if Snowflake fills it in mid-flight)
     - and our own record of when this alert first saw the query BLOCKED.
     The larger of the two is used. The condition returns EVERY currently blocked
     query (not just >5 min ones) so first-seen tracking starts on time.
   ----------------------------------------------------------------------------- */
CREATE TABLE IF NOT EXISTS COMMON.ADMIN.BLOCKED_QUERY_SEEN (
  query_id       VARCHAR       NOT NULL,
  first_seen_ts  TIMESTAMP_LTZ NOT NULL,
  last_seen_ts   TIMESTAMP_LTZ NOT NULL
);

CREATE OR REPLACE PROCEDURE COMMON.ADMIN.NOTIFY_BLOCKED(CONDITION_QUERY_ID VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
  v_run_ts     TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP();
  v_new        INTEGER       DEFAULT 0;
  v_lines      VARCHAR;
  v_subject    VARCHAR;
  v_body       VARCHAR;
BEGIN
  -- Snapshot the condition results once (RESULT_SCAN is used twice below)
  CREATE OR REPLACE TEMPORARY TABLE COMMON.ADMIN.BLOCKED_NOW AS
    SELECT * FROM TABLE(RESULT_SCAN(:CONDITION_QUERY_ID));

  -- Track first time seen BLOCKED. If a query was unblocked (not seen for >3 min)
  -- and is blocked again, restart its clock.
  MERGE INTO COMMON.ADMIN.BLOCKED_QUERY_SEEN s
  USING COMMON.ADMIN.BLOCKED_NOW b
     ON s.query_id = b.query_id
  WHEN MATCHED AND s.last_seen_ts < DATEADD('minute', -3, :v_run_ts) THEN
       UPDATE SET first_seen_ts = :v_run_ts, last_seen_ts = :v_run_ts
  WHEN MATCHED THEN
       UPDATE SET last_seen_ts = :v_run_ts
  WHEN NOT MATCHED THEN
       INSERT (query_id, first_seen_ts, last_seen_ts) VALUES (b.query_id, :v_run_ts, :v_run_ts);

  INSERT INTO COMMON.ADMIN.ALERT_NOTIFICATION_LOG
         (event_ts, alert_name, entity_key, severity, metric_value, details)
  SELECT :v_run_ts, 'BLOCKED_QUERY', h.query_id, 'WARNING', h.blocked_minutes,
         OBJECT_CONSTRUCT('user_name', h.user_name, 'role_name', h.role_name,
                          'warehouse_name', h.warehouse_name, 'start_time', h.start_time,
                          'transaction_id', h.transaction_id, 'query_snippet', h.query_snippet)
  FROM (
      SELECT b.*,
             FLOOR(GREATEST(COALESCE(b.blocked_seconds, 0),
                            DATEDIFF('second', s.first_seen_ts, :v_run_ts)) / 60) AS blocked_minutes
      FROM COMMON.ADMIN.BLOCKED_NOW b
      JOIN COMMON.ADMIN.BLOCKED_QUERY_SEEN s ON s.query_id = b.query_id
  ) h
  WHERE h.blocked_minutes >= 5
    AND NOT EXISTS (
      SELECT 1 FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG e
      WHERE e.alert_name = 'BLOCKED_QUERY'
        AND e.entity_key = h.query_id
        AND e.event_ts  >= DATEADD('day', -1, :v_run_ts)
  );

  -- Housekeeping for the tracking table
  DELETE FROM COMMON.ADMIN.BLOCKED_QUERY_SEEN
  WHERE last_seen_ts < DATEADD('day', -1, :v_run_ts);

  SELECT COUNT(*),
         LISTAGG('BLOCKED ' || metric_value || ' min | ' || entity_key
                 || ' | txn=' || COALESCE(details:transaction_id::VARCHAR, '-')
                 || ' user=' || details:user_name::VARCHAR
                 || ' role=' || details:role_name::VARCHAR
                 || ' wh='   || COALESCE(details:warehouse_name::VARCHAR, '-')
                 || '\n    ' || COALESCE(details:query_snippet::VARCHAR, ''),
                 '\n\n') WITHIN GROUP (ORDER BY metric_value DESC)
    INTO :v_new, :v_lines
  FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG
  WHERE alert_name = 'BLOCKED_QUERY' AND event_ts = :v_run_ts;

  IF (v_new > 0) THEN
    v_subject := '[Snowflake WARNING] ' || v_new || ' quer' || IFF(v_new = 1, 'y', 'ies')
                 || ' blocked on locks > 5 min on ' || CURRENT_ACCOUNT_NAME();
    v_body    := 'These queries have been waiting on a lock held by another transaction for 5+ minutes.\n\n'
                 || v_lines
                 || '\n\nFind the blocker:  SHOW LOCKS IN ACCOUNT;   SHOW TRANSACTIONS IN ACCOUNT;'
                 || '\nAbort a stuck txn: SELECT SYSTEM$ABORT_TRANSACTION(<transaction_id>);';
    CALL SYSTEM$SEND_EMAIL('MONITORING_EMAIL_INT', 'dba-team@yourco.com', :v_subject, :v_body);
  END IF;

  RETURN v_new || ' new notification(s)';
END;
$$;

CREATE OR REPLACE ALERT COMMON.ADMIN.BLOCKED_QUERY_ALERT
  SCHEDULE = '1 MINUTE'
  COMMENT  = 'WARNING when a query is BLOCKED (lock wait) > 5 min'
  IF (EXISTS (
      SELECT query_id, transaction_id, user_name, role_name, warehouse_name, start_time,
             COALESCE(transaction_blocked_time, 0) / 1000       AS blocked_seconds,
             LEFT(REGEXP_REPLACE(query_text, '\\s+', ' '), 300) AS query_snippet
      FROM TABLE(COMMON.INFORMATION_SCHEMA.QUERY_HISTORY(
               END_TIME_RANGE_START => DATEADD('minute', -5, CURRENT_TIMESTAMP()),
               RESULT_LIMIT         => 10000))
      WHERE UPPER(execution_status) = 'BLOCKED'
  ))
  THEN
    CALL COMMON.ADMIN.NOTIFY_BLOCKED(SNOWFLAKE.ALERT.GET_CONDITION_QUERY_UUID());


/* -----------------------------------------------------------------------------
   3. Turn on (alerts are created SUSPENDED)
   ----------------------------------------------------------------------------- */
ALTER ALERT COMMON.ADMIN.WH_QUEUE_ALERT           RESUME;
ALTER ALERT COMMON.ADMIN.LONG_RUNNING_QUERY_ALERT RESUME;
ALTER ALERT COMMON.ADMIN.BLOCKED_QUERY_ALERT      RESUME;


/* -----------------------------------------------------------------------------
   4. Validate & operate
   ----------------------------------------------------------------------------- */
-- a) Run each condition SELECT by hand as MONITORING_ALERT_ADMIN and compare
--    with SHOW WAREHOUSES ("queued" column) to confirm you see everyone's queries.
-- b) Long-running test: from another session run  CALL SYSTEM$WAIT(16, 'MINUTES');
--    and confirm a WARNING arrives within ~5 min of the 15-minute mark.
--    Queue-exclusion test: while a query that WAS queued is still running, check
--    that queued_overload_time is non-zero for it in QUERY_HISTORY(). If it's still
--    0/NULL mid-flight on your account, queued time won't be subtracted for in-flight
--    queries (it'll behave like the old start-time version) - tell me and I'll switch
--    to a "first seen RUNNING" tracking table instead.
-- d) Blocked test: session 1:  BEGIN; UPDATE scratch_tbl SET c = c;   (leave open)
--                  session 2:  UPDATE scratch_tbl SET c = c;   -> BLOCKED
--    Expect an email ~5-6 min later, then ROLLBACK session 1.
--    (Set LOCK_TIMEOUT on session 2 > 600 s, or it may give up first;
--     the default is 43200 s.)
-- c) Queue test: on a scratch XS warehouse set MAX_CONCURRENCY_LEVEL = 1 and fire
--    7+ concurrent heavy queries (e.g. against SNOWFLAKE_SAMPLE_DATA).

-- Alert execution history / errors
SELECT name, state, scheduled_time, completed_time, sql_error_message
FROM TABLE(COMMON.INFORMATION_SCHEMA.ALERT_HISTORY(
       SCHEDULED_TIME_RANGE_START => DATEADD('hour', -2, CURRENT_TIMESTAMP())))
ORDER BY scheduled_time DESC;

-- What was sent
SELECT * FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG ORDER BY event_ts DESC LIMIT 100;

-- Housekeeping (run occasionally or from a weekly task)
-- DELETE FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG WHERE event_ts < DATEADD('day', -90, CURRENT_TIMESTAMP());


/* -----------------------------------------------------------------------------
   5. Flattened view of the notification log (for engineers investigating)
      One row per notification, JSON details as columns.
      user_name is NULL for WH_QUEUE rows (that alert is per warehouse).
      is_highest_severity = TRUE on the most severe/latest row per query/warehouse
      event, so "one row per query" is just: WHERE is_highest_severity.
   ----------------------------------------------------------------------------- */
CREATE OR REPLACE VIEW COMMON.ADMIN.ALERT_NOTIFICATION_LOG_V
  COMMENT = 'ALERT_NOTIFICATION_LOG with details JSON flattened into columns'
AS
SELECT event_ts,
       alert_name,                                     -- WH_QUEUE | LONG_RUNNING_QUERY | BLOCKED_QUERY
       severity,
       entity_key,                                     -- warehouse (WH_QUEUE) or query_id
       IFF(alert_name = 'WH_QUEUE', NULL, entity_key)  AS query_id,
       metric_value,                                   -- queued count | run minutes | minutes blocked
       details:user_name::STRING                       AS user_name,
       details:role_name::STRING                       AS role_name,
       COALESCE(details:warehouse_name::STRING,
                IFF(alert_name = 'WH_QUEUE', entity_key, NULL)) AS warehouse_name,
       details:warehouse_size::STRING                  AS warehouse_size,
       details:start_time::TIMESTAMP_LTZ               AS query_start,
       details:queued_minutes::NUMBER                  AS queued_minutes,      -- long-running
       details:transaction_id::NUMBER                  AS transaction_id,      -- blocked
       details:running_count::NUMBER                   AS running_count,       -- queue
       details:oldest_queued_since::TIMESTAMP_LTZ      AS oldest_queued_since, -- queue
       details:query_snippet::STRING                   AS query_snippet,
       ROW_NUMBER() OVER (PARTITION BY alert_name, entity_key, TO_DATE(event_ts)
                          ORDER BY IFF(severity = 'CRITICAL', 1, 2), event_ts DESC) = 1
                                                       AS is_highest_severity,
       details                                         AS details_raw
FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG
WHERE alert_name IN ('WH_QUEUE', 'LONG_RUNNING_QUERY', 'BLOCKED_QUERY');

-- Read access for engineers (replace ENGINEER_ROLE):
-- GRANT USAGE  ON DATABASE COMMON                          TO ROLE ENGINEER_ROLE;
-- GRANT USAGE  ON SCHEMA   COMMON.ADMIN                    TO ROLE ENGINEER_ROLE;
-- GRANT SELECT ON VIEW     COMMON.ADMIN.ALERT_NOTIFICATION_LOG_V TO ROLE ENGINEER_ROLE;

-- Example: one user's alerts, last 30 days, one row per query
-- SELECT * FROM COMMON.ADMIN.ALERT_NOTIFICATION_LOG_V
-- WHERE user_name = UPPER('<user_name>')
--   AND is_highest_severity
--   AND event_ts >= DATEADD('day', -30, CURRENT_TIMESTAMP())
-- ORDER BY event_ts DESC;
