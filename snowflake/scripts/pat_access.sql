-- Last time PATs used
SELECT user_name,
       name                                   AS token_name,
       status,
       additional_details:ROLE_RESTRICTION    AS role_restriction,
       created_on,
       last_used_on,
       expiration_date
FROM snowflake.account_usage.credentials
WHERE type = 'PAT'
  AND user_name = 'OTHER_USER'
ORDER BY last_used_on DESC NULLS LAST;

-- What queries ran with PAT
SELECT l.event_timestamp,
       l.user_name,
       l.client_ip,
       l.reported_client_type,
       s.session_id,
       q.role_name,
       COUNT(q.query_id)        AS query_count,
       MAX(q.start_time)        AS last_query
FROM snowflake.account_usage.login_history l
JOIN snowflake.account_usage.sessions s
  ON s.login_event_id = l.event_id
LEFT JOIN snowflake.account_usage.query_history q
  ON q.session_id = s.session_id
WHERE l.user_name = 'OTHER_USER'
  AND l.first_authentication_factor = 'PROGRAMMATIC_ACCESS_TOKEN'
  AND l.is_success = 'YES'
  AND l.event_timestamp >= DATEADD(day, -30, CURRENT_TIMESTAMP())
GROUP BY ALL
ORDER BY l.event_timestamp DESC;
