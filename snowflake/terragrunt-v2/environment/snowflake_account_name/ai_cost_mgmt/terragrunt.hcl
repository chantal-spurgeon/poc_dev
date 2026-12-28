# environment/snowflake_account_name/ai_cost_mgmt/terragrunt.hcl
#
# AI cost management: monthly AI budgets per tier role (hourly revoke, monthly
# reset), CoCo daily-limit exceptions, monthly-quota exceptions (temporary
# AI_MASTER grant), and the backend of the self-service AI usage dashboard. Same
# pattern as the monitoring unit: tables, views, procedures and tasks, with the
# SQL in sql/*.sql.tftpl.
#
# Needs, from the other units:
#   databases  DB_ADMIN with a CORTEX_CODE schema
#   rbac       the AI_COST_ADMIN role (this unit signs in as it, see account.hcl),
#              and AI_JUNIOR, AI_MASTER (owned by AI_COST_ADMIN) and
#              COCO_EXCEPTION_UI when create_ai_cost_roles = true
#
# Needs, granted BY HAND (not managed here, see README "AI cost management unit"):
#   - when rbac does not create them: AI_COST_ADMIN must own the tier roles
#     AI_JUNIOR and AI_MASTER, so the enforcement and reset procedures can
#     revoke and grant them
#   - AI_COST_ADMIN must be able to ALTER USER ... SET/UNSET the three CoCo
#     daily-limit parameters, for the exception procedures
#   - the exception UI role's USAGE on four procedures and SELECT on two views
#   - the Streamlit app owner's SELECT on the three dashboard tables
#
# EXISTING OBJECTS. To bring an account that already has these objects under
# management, import them before the first apply there (README), or Terraform
# will try to create them and fail.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

dependencies {
  paths = ["../databases", "../rbac"]
}

locals {
  # Where the objects live. Everything below is written against these. All three
  # are DB_ADMIN.CORTEX_CODE; they stay separate settings so a group of objects
  # can be moved to its own schema later (then add matching schema privileges
  # for AI_COST_ADMIN in rbac).
  ai_schema         = "DB_ADMIN.CORTEX_CODE" # budgets, enforcement log, enforcement/reset/refresh procedures
  dash_schema       = "DB_ADMIN.CORTEX_CODE" # the three dashboard tables (Time Travel off, see below)
  exceptions_schema = "DB_ADMIN.CORTEX_CODE" # CoCo and monthly-quota exception objects

  # Monthly-quota exceptions raise a user's budget by granting the higher tier
  # role for a while; the base role is what they go back to. Both must be in
  # AI_ROLE_BUDGETS and owned by AI_COST_ADMIN (README, hand grants).
  quota_exception_role = "AI_MASTER"
  quota_base_role      = "AI_JUNIOR"

  # The two tier roles above are also the only roles enforcement and the
  # dashboard check against AI_ROLE_BUDGETS; every procedure takes them from here.

  # Who the monthly reset gives a tier role back to (see reset_scope below).
  user_domain           = ""                # user names ending in this, e.g. "EXAMPLE.COM"; "" = all users
  eligible_role_pattern = "%DATA%"          # "roles" scope: members of roles LIKE this get a tier role
  eligible_role_exclude = "%READ_ONLY%"     # ...except roles LIKE this
  master_source_role    = "DATA_SCIENTISTS" # its members get quota_exception_role instead of quota_base_role

  # Users given a specific tier role whatever their other roles. People's names
  # stay out of git: list them in manual_assignments.json next to this file
  # (gitignored; copy manual_assignments.json.example). No file = nobody; a file
  # that isn't valid JSON stops the plan rather than quietly meaning nobody.
  # In an account that already uses manual assignments, create this file
  # before the first apply there.
  manual_assignments = fileexists("${get_terragrunt_dir()}/manual_assignments.json") ? jsondecode(file("${get_terragrunt_dir()}/manual_assignments.json")) : {}

  # Who the 1st-of-month reset gives a tier role back to.
  #   "roles"     = members of the eligible roles only
  #                 (sql/reset_all_ai_access.sql.tftpl)
  #   "all_users" = after the rollout: every eligible user gets AI_JUNIOR
  #                 (sql/reset_all_ai_access_all_users.sql.tftpl). Switching
  #                 and calling the reset once by hand IS the rollout (README).
  reset_scope = "roles"

  # null = serverless tasks. Set a warehouse name to run the tasks on it instead
  # (then add USAGE on it to AI_COST_ADMIN in rbac).
  warehouse = null

  # Account-level CoCo daily limit (the three CORTEX_CODE_*_DAILY_EST_CREDIT_LIMIT_PER_USER
  # parameters). The dashboard shows it to users without an exception.
  coco_default_daily = 10

  # Months of usage history the dashboard keeps in AI_DASH_USAGE_DAILY, including
  # the current month (the Activity tab can look back this far). 2 = the standard
  # version (previous + current month); 6 = the retention version. After the first
  # apply, or after raising it, load the older months once:
  #   CALL DB_ADMIN.CORTEX_CODE.REFRESH_AI_USAGE_DASHBOARD(TRUE);
  dash_keep_months = 6

  # ENFORCEMENT SWITCH. false = the enforcement and reset tasks are created
  # suspended. Revoking roles is not something a fresh deployment should start
  # doing on its own: run the procedures by hand, check AI_ENFORCEMENT_LOG, then
  # set true and apply. In an account with existing tasks (after import), set
  # this to match their state.
  enforcement_started = false

  sql_dir = "${get_terragrunt_dir()}/sql"

  sql_vars = {
    ai_schema            = local.ai_schema
    dash_schema          = local.dash_schema
    exceptions_schema    = local.exceptions_schema
    quota_exception_role = local.quota_exception_role
    quota_base_role      = local.quota_base_role
    user_domain              = upper(local.user_domain)
    eligible_role_pattern    = upper(local.eligible_role_pattern)
    eligible_role_exclude    = upper(local.eligible_role_exclude)
    master_source_role       = upper(local.master_source_role)
    manual_assignments       = local.manual_assignments
    coco_default_daily   = local.coco_default_daily
    dash_keep_months     = local.dash_keep_months
  }
}

inputs = {

  # ---------------------------------------------------------------------------
  # Tables. Types are written the way Snowflake reports them so the first plan
  # shows no difference. When importing existing tables, compare the columns
  # marked CHECK with DESC TABLE first and adjust.
  # ---------------------------------------------------------------------------
  tables = {

    # --- budgets and enforcement ---

    "${local.ai_schema}.AI_ROLE_BUDGETS" = {
      comment = "Monthly AI credit limit per tier role. Rows are data: insert them in SQL, not here."
      columns = [
        { name = "ROLE_NAME", type = "VARCHAR(16777216)" },            # CHECK when importing
        { name = "MONTHLY_CREDIT_LIMIT", type = "NUMBER(38,2)" },      # CHECK when importing
      ]
    }

    "${local.ai_schema}.AI_ENFORCEMENT_LOG" = {
      comment = "One row per revoke (ENFORCE_CORTEX_AI_LIMITS) and per re-grant (RESET_ALL_AI_ACCESS)"
      columns = [
        { name = "USER_NAME", type = "VARCHAR(16777216)" },            # CHECK when importing
        { name = "TIER_ROLE", type = "VARCHAR(16777216)" },
        { name = "ACTION", type = "VARCHAR(16777216)", comment = "REVOKED or RESET" },
        { name = "CREDITS_USED", type = "NUMBER(38,6)" },
        { name = "CREDIT_LIMIT", type = "NUMBER(38,6)" },
        # The procedures don't insert this column; it fills from the default.
        # The dashboard refresh reads it. CHECK the real name when importing.
        { name = "LOGGED_AT", type = "TIMESTAMP_LTZ(9)", default_expression = "CURRENT_TIMESTAMP()" },
      ]
    }

    # --- dashboard backend (rebuilt hourly; Time Travel off) ---

    "${local.dash_schema}.AI_DASH_USAGE_DAILY" = {
      comment                  = "Dashboard: credits per user/day/service/detail, dash_keep_months of history"
      data_retention_time_days = 0
      columns = [
        { name = "USAGE_DATE", type = "DATE" },
        { name = "USER_NAME", type = "VARCHAR(16777216)" },
        { name = "SOURCE", type = "VARCHAR(16777216)" },
        { name = "DETAIL", type = "VARCHAR(16777216)", comment = "Function and model (AI Functions), model (REST API)" },
        { name = "CREDITS", type = "NUMBER(38,6)" },
        { name = "COUNTS_TOWARD_BUDGET", type = "BOOLEAN", comment = "FALSE = shown but not counted by enforcement" },
        { name = "REFRESHED_AT", type = "TIMESTAMP_LTZ(9)" },
      ]
    }

    "${local.dash_schema}.AI_DASH_USER_STATUS" = {
      comment                  = "Dashboard: one row per user on the tier role governing their access (overwritten hourly)"
      data_retention_time_days = 0
      columns = [
        { name = "USER_NAME", type = "VARCHAR(16777216)" },
        { name = "TIER_ROLE", type = "VARCHAR(16777216)" },
        { name = "MONTHLY_CREDIT_LIMIT", type = "NUMBER(38,6)" },
        { name = "CREDITS_USED", type = "NUMBER(38,6)" },
        { name = "STATUS", type = "VARCHAR(16777216)", comment = "ACTIVE, OVER_LIMIT or REVOKED" },
        { name = "REVOKED_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "MONTH_START", type = "TIMESTAMP_LTZ(9)" },
        { name = "REFRESHED_AT", type = "TIMESTAMP_LTZ(9)" },
      ]
    }

    "${local.dash_schema}.AI_DASH_COCO_24H" = {
      comment                  = "Dashboard: CoCo credits in the last 24h per user and interface vs daily limit (overwritten hourly)"
      data_retention_time_days = 0
      columns = [
        { name = "USER_NAME", type = "VARCHAR(16777216)" },
        { name = "INTERFACE", type = "VARCHAR(16777216)" },
        { name = "CREDITS_24H", type = "NUMBER(38,6)" },
        { name = "DAILY_LIMIT", type = "NUMBER(38,0)", comment = "-1 = unlimited" },
        { name = "EXCEPTION_EXPIRES_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "REFRESHED_AT", type = "TIMESTAMP_LTZ(9)" },
      ]
    }

    # --- CoCo daily-limit exceptions ---

    "${local.exceptions_schema}.COCO_LIMIT_EXCEPTION_LOG" = {
      comment = "One row per user per approved CoCo limit exception (audit trail and source of truth)"
      columns = [
        { name = "EXCEPTION_ID", type = "NUMBER(38,0)", identity = { start = 1, step = 1 } },
        { name = "REQUEST_ID", type = "VARCHAR(16777216)", comment = "One per Accept click" },
        { name = "TARGET_TYPE", type = "VARCHAR(16777216)", comment = "USER or ROLE" },
        { name = "TARGET_NAME", type = "VARCHAR(16777216)" },
        { name = "USER_NAME", type = "VARCHAR(16777216)", comment = "The user this row's override applies to" },
        { name = "LIMIT_VALUE", type = "NUMBER(38,0)", comment = "-1 = unlimited, n = n credits per 24h" },
        { name = "APPROVED_BY", type = "VARCHAR(16777216)" },
        { name = "REASON", type = "VARCHAR(16777216)" },
        { name = "GRANTED_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "EXPIRES_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "STATUS", type = "VARCHAR(16777216)", comment = "ACTIVE, EXPIRED or REVOKED" },
        { name = "ENDED_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "ENDED_BY", type = "VARCHAR(16777216)", comment = "Revoker name, or EXPIRY_TASK" },
      ]
    }

    # --- monthly-quota exceptions ---

    "${local.exceptions_schema}.AI_QUOTA_EXCEPTION_LOG" = {
      comment = "One row per approved monthly-quota exception (temporary higher tier role); audit trail and source of truth"
      columns = [
        { name = "EXCEPTION_ID", type = "NUMBER(38,0)", identity = { start = 1, step = 1 } },
        { name = "REQUEST_ID", type = "VARCHAR(16777216)", comment = "One per Accept click" },
        { name = "USER_NAME", type = "VARCHAR(16777216)" },
        { name = "GRANTED_ROLE", type = "VARCHAR(16777216)", comment = "Tier role granted for the exception" },
        { name = "BASE_ROLE", type = "VARCHAR(16777216)", comment = "Tier role restored when it ends (unless revoked for budget this month); NULL = none" },
        { name = "APPROVED_BY", type = "VARCHAR(16777216)" },
        { name = "REASON", type = "VARCHAR(16777216)" },
        { name = "GRANTED_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "EXPIRES_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "STATUS", type = "VARCHAR(16777216)", comment = "ACTIVE, EXPIRED or REVOKED" },
        { name = "ENDED_AT", type = "TIMESTAMP_LTZ(9)" },
        { name = "ENDED_BY", type = "VARCHAR(16777216)", comment = "Revoker name, or EXPIRY_TASK" },
        { name = "END_ACTION", type = "VARCHAR(16777216)", comment = "What happened to the roles when it ended, or the last expiry error" },
      ]
    }
  }

  # ---------------------------------------------------------------------------
  # Views
  # ---------------------------------------------------------------------------
  views = {
    "${local.exceptions_schema}.COCO_LIMIT_EXCEPTIONS_ACTIVE" = {
      comment   = "Current CoCo limit exceptions, one row per user, with days remaining (for the UI)"
      statement = trimspace(templatefile("${local.sql_dir}/v_coco_limit_exceptions_active.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.AI_QUOTA_EXCEPTIONS_ACTIVE" = {
      comment   = "Current monthly-quota exceptions, one row per request, with days remaining (for the UI)"
      statement = trimspace(templatefile("${local.sql_dir}/v_ai_quota_exceptions_active.sql.tftpl", local.sql_vars))
    }
  }

  # ---------------------------------------------------------------------------
  # Procedures. Argument names are UPPER CASE (see variables.tf).
  # ---------------------------------------------------------------------------
  procedures = {

    # --- budgets and enforcement ---

    "${local.ai_schema}.ENFORCE_CORTEX_AI_LIMITS" = {
      comment    = "Revokes the tier role from users over their monthly AI budget and logs it"
      returns    = "VARCHAR"
      execute_as = "CALLER"
      body       = trimspace(templatefile("${local.sql_dir}/enforce_cortex_ai_limits.sql.tftpl", local.sql_vars))
    }

    "${local.ai_schema}.RESET_ALL_AI_ACCESS" = {
      comment    = "Monthly: grants a tier role to every eligible user without one, and logs it"
      returns    = "VARCHAR"
      execute_as = "CALLER"
      body = trimspace(templatefile(
        # Unknown reset_scope values fail here instead of silently picking one
        {
          roles     = "${local.sql_dir}/reset_all_ai_access.sql.tftpl"
          all_users = "${local.sql_dir}/reset_all_ai_access_all_users.sql.tftpl"
        }[local.reset_scope],
        local.sql_vars
      ))
    }

    # --- dashboard backend ---

    "${local.ai_schema}.REFRESH_AI_USAGE_DASHBOARD" = {
      comment    = "Hourly: rebuilds the three dashboard tables (read-only on enforcement). P_BACKFILL = TRUE reloads the full retention period"
      arguments  = [{ name = "P_BACKFILL", type = "BOOLEAN", default = "FALSE" }]
      returns    = "VARCHAR"
      execute_as = "CALLER"
      body       = trimspace(templatefile("${local.sql_dir}/refresh_ai_usage_dashboard.sql.tftpl", local.sql_vars))
    }

    # --- CoCo daily-limit exceptions ---

    "${local.exceptions_schema}.COCO_APPLY_EFFECTIVE_LIMIT" = {
      comment    = "Internal: applies one user's effective CoCo limit from their active exceptions. Do not grant to the UI."
      arguments  = [{ name = "P_USER", type = "VARCHAR" }]
      returns    = "VARCHAR"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/coco_apply_effective_limit.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.COCO_GRANT_LIMIT_EXCEPTION" = {
      comment = "Called by the UI's Accept button: grants a CoCo limit exception to a user or every user in a role"
      arguments = [
        { name = "P_TARGET_TYPE", type = "VARCHAR" },
        { name = "P_TARGET_NAME", type = "VARCHAR" },
        { name = "P_LIMIT", type = "NUMBER" },
        { name = "P_APPROVED_BY", type = "VARCHAR" },
        { name = "P_REASON", type = "VARCHAR", default = "NULL" },
        { name = "P_DAYS", type = "NUMBER", default = "30" },
      ]
      returns    = "VARIANT"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/coco_grant_limit_exception.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.COCO_REVOKE_LIMIT_EXCEPTION" = {
      comment = "Optional early end of one approved request"
      arguments = [
        { name = "P_REQUEST_ID", type = "VARCHAR" },
        { name = "P_REVOKED_BY", type = "VARCHAR" },
      ]
      returns    = "VARIANT"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/coco_revoke_limit_exception.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.COCO_EXPIRE_LIMIT_EXCEPTIONS" = {
      comment    = "Called by the expiry task: ends exceptions past their expiry and recalculates those users"
      returns    = "VARCHAR"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/coco_expire_limit_exceptions.sql.tftpl", local.sql_vars))
    }

    # --- monthly-quota exceptions ---

    "${local.exceptions_schema}.AI_APPLY_QUOTA_EXCEPTION" = {
      comment    = "Internal: grants or revokes one user's exception role from their active exceptions, restoring the base role. Do not grant to the UI."
      arguments  = [{ name = "P_USER", type = "VARCHAR" }]
      returns    = "VARCHAR"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/ai_apply_quota_exception.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.AI_GRANT_QUOTA_EXCEPTION" = {
      comment = "Called by the UI's Accept button: temporarily raises a user's monthly AI quota by granting the higher tier role"
      arguments = [
        { name = "P_USER", type = "VARCHAR" },
        { name = "P_APPROVED_BY", type = "VARCHAR" },
        { name = "P_REASON", type = "VARCHAR", default = "NULL" },
        { name = "P_DAYS", type = "NUMBER", default = "NULL" }, # NULL = until the next monthly reset
      ]
      returns    = "VARIANT"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/ai_grant_quota_exception.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.AI_REVOKE_QUOTA_EXCEPTION" = {
      comment = "Optional early end of one approved monthly-quota request"
      arguments = [
        { name = "P_REQUEST_ID", type = "VARCHAR" },
        { name = "P_REVOKED_BY", type = "VARCHAR" },
      ]
      returns    = "VARIANT"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/ai_revoke_quota_exception.sql.tftpl", local.sql_vars))
    }

    "${local.exceptions_schema}.AI_EXPIRE_QUOTA_EXCEPTIONS" = {
      comment    = "Called by the expiry task: ends monthly-quota exceptions past their expiry and recalculates those users"
      returns    = "VARCHAR"
      execute_as = "OWNER"
      body       = trimspace(templatefile("${local.sql_dir}/ai_expire_quota_exceptions.sql.tftpl", local.sql_vars))
    }
  }

  # ---------------------------------------------------------------------------
  # Tasks. started = true means resumed (running on its schedule).
  # Session timezone: the enforcement, reset and refresh procedures take "this
  # month" from the task's session TIMEZONE (account default unless set), not
  # from the cron timezone. Keep all three on the same TIMEZONE.
  # ---------------------------------------------------------------------------
  tasks = {

    # When importing, CHECK the existing task names and schedules first.
    "${local.ai_schema}.ENFORCE_CORTEX_AI_LIMITS_TASK" = {
      comment   = "Hourly: revoke tier roles from users over their monthly AI budget"
      statement = "CALL ${local.ai_schema}.ENFORCE_CORTEX_AI_LIMITS();"
      warehouse = local.warehouse
      schedule  = { using_cron = "0 * * * * America/Chicago" }
      started   = local.enforcement_started
    }

    "${local.ai_schema}.RESET_ALL_AI_ACCESS_TASK" = {
      comment   = "1st of each month: re-grant tier roles"
      statement = "CALL ${local.ai_schema}.RESET_ALL_AI_ACCESS();"
      warehouse = local.warehouse
      schedule  = { using_cron = "0 0 1 * * America/Chicago" }
      started   = local.enforcement_started
    }

    # A few minutes after enforcement, so a revoke shows up in the same hour.
    "${local.ai_schema}.REFRESH_AI_USAGE_DASHBOARD_TASK" = {
      comment   = "Hourly: refresh the AI usage dashboard tables"
      statement = "CALL ${local.ai_schema}.REFRESH_AI_USAGE_DASHBOARD();"
      warehouse = local.warehouse
      schedule  = { using_cron = "15 * * * * America/Chicago" }
      started   = true
    }

    "${local.exceptions_schema}.COCO_EXPIRE_LIMIT_EXCEPTIONS_TASK" = {
      comment   = "Hourly: end CoCo credit limit exceptions past their expiry date"
      statement = "CALL ${local.exceptions_schema}.COCO_EXPIRE_LIMIT_EXCEPTIONS();"
      warehouse = local.warehouse
      schedule  = { using_cron = "5 * * * * America/Chicago" }
      started   = true
    }

    # :10, after enforcement (:00) and the CoCo expiry (:05). On the 1st it runs
    # after the reset (00:00); AI_APPLY_QUOTA_EXCEPTION restores the base role
    # the reset skipped because the user still held the exception role.
    "${local.exceptions_schema}.AI_EXPIRE_QUOTA_EXCEPTIONS_TASK" = {
      comment   = "Hourly: end monthly-quota exceptions past their expiry date"
      statement = "CALL ${local.exceptions_schema}.AI_EXPIRE_QUOTA_EXCEPTIONS();"
      warehouse = local.warehouse
      schedule  = { using_cron = "10 * * * * America/Chicago" }
      started   = true
    }
  }
}
