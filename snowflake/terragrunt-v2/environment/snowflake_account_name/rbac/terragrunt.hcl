# environment/snowflake_account_name/rbac/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

dependencies {
  paths = ["../databases", "../integrations", "../users", "../warehouses"]
}

locals {
  account = read_terragrunt_config(find_in_parent_folders("account.hcl"))

  # The user Terraform signs in as (TF_VAR_snowflake_user). The monitoring and
  # ai_cost_mgmt units sign in as MONITOR_ADMIN and AI_COST_ADMIN, so this user
  # must hold both roles or those units cannot connect.
  tf_user = upper(local.account.locals.user)

  # Who gets MONITOR_ADMIN and AI_COST_ADMIN: the Terraform user plus anyone
  # else who should run those units. compact() drops the Terraform user when
  # TF_VAR_snowflake_user is not set, so a plan without it still works.
  unit_runners = distinct(compact(["BANGCHAN8", local.tf_user]))

  # Compute pools the monitoring tasks read. MONITOR lets SHOW COMPUTE POOLS list
  # them; OPERATE lets SUSPEND_POOL_IF_IDLE suspend one. Every pool here must
  # exist, or the apply fails. Keep the monitoring unit's idle_suspend_pool in
  # this list.
  monitored_compute_pools = ["SYSTEM_COMPUTE_POOL_CPU"]

  # AI cost management roles. true = create them here (a new or test account).
  # false = they already exist (prod): leave them alone, or import them first
  # (README, "AI cost management unit") and then set true.
  create_ai_cost_roles = true

  ai_cost_roles = {
    # Tier roles. The enforcement and reset procedures grant and revoke them, so
    # AI_COST_ADMIN owns them (owner_role). CORTEX_USER is what a tier role gives:
    # it only limits anything once CORTEX_USER is revoked from PUBLIC (by hand,
    # README).
    "AI_EXPLORER" = {
      comment                = "AI tier role: standard monthly AI budget (granted and revoked by AI_COST_ADMIN procedures)"
      granted_database_roles = ["SNOWFLAKE.CORTEX_USER"]
      owner_role             = "AI_COST_ADMIN"
    }
    "AI_DATA_SCIENCE" = {
      comment                = "AI tier role: higher monthly AI budget; also the monthly-quota exception role"
      granted_database_roles = ["SNOWFLAKE.CORTEX_USER"]
      owner_role             = "AI_COST_ADMIN"
    }

    # The role the exception approval UI runs as. Its USAGE on the exception
    # procedures and SELECT on the two _ACTIVE views are still granted by hand
    # after the ai_cost_mgmt unit has created them (README).
    "COCO_EXCEPTION_UI" = {
      comment = "Exception approval UI: calls the CoCo and monthly-quota exception procedures"
    }
  }
}

inputs = {
  account_roles = merge({
    "SYSADMIN" = {
      comment               = "Native Snowflake system administrator role"
      granted_roles         = ["PRODUCER8", "SECURITY_ADMIN_CUSTOM8", "MONITOR_ADMIN", "AI_COST_ADMIN"]
      granted_users         = []
    },

    "PRODUCER8" = {
      comment       = "Role for 3RACHA"
      granted_roles = []
      granted_users = ["BANGCHAN8"]

      warehouse_privileges   = { "PRODUCER8_WH" = ["USAGE", "OPERATE", "MONITOR"] }
      integration_privileges = { "AWS_S3_DATA_LAKE8" = ["USAGE"] }
      database_privileges    = { "DB_STRAY_KIDS8" = ["USAGE"] }

      schema_privileges = {
        "DB_STRAY_KIDS8.CHANS_LAPTOP" = ["OWNERSHIP", "USAGE"],
        "DB_STRAY_KIDS8.COMEBACKS"    = ["USAGE", "MODIFY", "CREATE TABLE"],
      }

      all_table_privileges     = { "DB_STRAY_KIDS8.COMEBACKS" = ["SELECT", "INSERT", "DELETE", "UPDATE"] }
      all_view_privileges      = { "DB_STRAY_KIDS8.COMEBACKS" = ["SELECT", "INSERT", "DELETE", "UPDATE"] }
      all_procedure_privileges = { "DB_STRAY_KIDS8.COMEBACKS" = ["USAGE"] }
      all_function_privileges  = { "DB_STRAY_KIDS8.COMEBACKS" = ["USAGE"] }
      all_task_privileges      = { "DB_STRAY_KIDS8.COMEBACKS" = ["OWNERSHIP"] }
      all_stage_privileges     = { "DB_STRAY_KIDS8.COMEBACKS" = ["READ", "WRITE"] }

      future_table_privileges     = { "DB_STRAY_KIDS8.COMEBACKS" = ["SELECT", "INSERT", "DELETE", "UPDATE"] }
      future_view_privileges      = { "DB_STRAY_KIDS8.COMEBACKS" = ["SELECT", "INSERT", "DELETE", "UPDATE"] }
      future_procedure_privileges = { "DB_STRAY_KIDS8.COMEBACKS" = ["USAGE"] }
      future_function_privileges  = { "DB_STRAY_KIDS8.COMEBACKS" = ["USAGE"] }
      future_task_privileges      = { "DB_STRAY_KIDS8.COMEBACKS" = ["OWNERSHIP"] }
      future_stage_privileges     = { "DB_STRAY_KIDS8.COMEBACKS" = ["READ", "WRITE"] }
    },

    # Owns the monitoring tables, views, procedures and tasks, and is the role the
    # monitoring unit signs in with. Everything it needs is listed here and nothing
    # more. Add the people who should be able to run that unit to granted_users.
    "MONITOR_ADMIN" = {
      comment            = "Owner of the standard monitoring objects"
      granted_users      = local.unit_runners
      account_privileges = ["EXECUTE TASK", "EXECUTE MANAGED TASK"]

      # The telemetry rollup and the pool suspend task read the event table view.
      granted_application_roles = ["SNOWFLAKE.EVENTS_VIEWER"]

      # SHOW COMPUTE POOLS only lists pools the role has a privilege on.
      compute_pool_privileges = { for p in local.monitored_compute_pools : p => ["MONITOR", "OPERATE"] }

      database_privileges = {
        "ADMIN_DB" = ["USAGE"]
        "SNOWFLAKE" = ["IMPORTED PRIVILEGES"] # reads ACCOUNT_USAGE (query history, credits)
      }
      schema_privileges = {
        "ADMIN_DB.FINOPS" = ["USAGE", "CREATE TABLE", "CREATE VIEW", "CREATE PROCEDURE", "CREATE TASK"]
      }
    },

    # Owns the AI cost management objects (budgets, enforcement, CoCo limit
    # exceptions, dashboard backend) and is the role the ai_cost_mgmt unit signs
    # in with. It owns AI_EXPLORER and AI_DATA_SCIENCE when create_ai_cost_roles
    # is true (otherwise transfer them by hand). The right to ALTER USER the
    # three CoCo daily-limit parameters is NOT granted here, on purpose (README,
    # "AI cost management unit").
    "AI_COST_ADMIN" = {
      comment            = "Owner of the AI cost management objects"
      granted_users      = local.unit_runners
      account_privileges = ["EXECUTE TASK", "EXECUTE MANAGED TASK"]

      database_privileges = {
        "AI_COST_MGMT" = ["USAGE"]
        "SNOWFLAKE"    = ["IMPORTED PRIVILEGES"] # reads ACCOUNT_USAGE (AI usage, grants, users)
      }
      schema_privileges = {
        "AI_COST_MGMT.PUBLIC"    = ["USAGE", "CREATE TABLE", "CREATE VIEW", "CREATE PROCEDURE", "CREATE TASK"]
        "AI_COST_MGMT.DASHBOARD" = ["USAGE", "CREATE TABLE"]
      }
    },

    "SECURITY_ADMIN_CUSTOM8" = {
      comment       = "Custom operational role designed to monitor security metrics"
      # SNOWFLAKE.SECURITY_VIEWER lets the role see security views without being able to change anything.
      # (It used to inherit SECURITYADMIN, which gave SYSADMIN and BANGCHAN8 full security admin.)
      granted_roles          = []
      granted_database_roles = ["SNOWFLAKE.SECURITY_VIEWER"]
      granted_users = ["BANGCHAN8"]
    }
  },
  # A for expression, not "cond ? map : {}": HCL rejects a conditional whose two
  # sides are objects of different shapes.
  { for k, v in local.ai_cost_roles : k => v if local.create_ai_cost_roles })
}
