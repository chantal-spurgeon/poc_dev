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
  unit_runners = distinct(compact(["USER1", local.tf_user]))

  # Compute pools the monitoring tasks read. MONITOR lets SHOW COMPUTE POOLS list
  # them; OPERATE lets SUSPEND_POOL_IF_IDLE suspend one. Every pool here must
  # exist, or the apply fails. Keep the monitoring unit's idle_suspend_pool in
  # this list.
  monitored_compute_pools = ["SYSTEM_COMPUTE_POOL_CPU"]

  # AI cost management roles. true = create them here (a new or test account).
  # false = they already exist: leave them alone, or import them first (README,
  # "AI cost management unit") and then set true.
  create_ai_cost_roles = true

  ai_cost_roles = {
    # Tier roles. The enforcement and reset procedures grant and revoke them, so
    # AI_COST_ADMIN owns them (owner_role). CORTEX_USER is what a tier role gives:
    # it only limits anything once CORTEX_USER is revoked from PUBLIC (by hand,
    # README).
    "AI_JUNIOR" = {
      comment                = "AI tier role: standard monthly AI budget (granted and revoked by AI_COST_ADMIN procedures)"
      granted_database_roles = ["SNOWFLAKE.CORTEX_USER"]
      owner_role             = "AI_COST_ADMIN"
    }
    "AI_MASTER" = {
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

    # Built-in role: only its inherited roles are managed here.
    "SYSADMIN" = {
      comment       = "Built-in system administrator role"
      granted_roles = ["DATA_EDITOR", "SECURITY_ADMIN_CUSTOM", "MONITOR_ADMIN", "AI_COST_ADMIN"]
      granted_users = []
    }

    # Works with data in DB_DATA: owns STAGING, reads and writes PROD.
    "DATA_EDITOR" = {
      comment       = "Read and write data in DB_DATA"
      granted_roles = []
      granted_users = ["USER1", "USER2", "USER3"]

      warehouse_privileges   = { "WH_XS" = ["USAGE", "OPERATE", "MONITOR"] }
      integration_privileges = { "S3_DATA_LAKE" = ["USAGE"] }
      database_privileges    = { "DB_DATA" = ["USAGE"] }

      schema_privileges = {
        "DB_DATA.STAGING" = ["OWNERSHIP", "USAGE"]
        "DB_DATA.PROD"    = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
      }

      all_table_privileges     = { "DB_DATA.PROD" = ["SELECT", "INSERT", "UPDATE", "DELETE"] }
      all_view_privileges      = { "DB_DATA.PROD" = ["SELECT"] }
      all_procedure_privileges = { "DB_DATA.PROD" = ["USAGE"] }
      all_function_privileges  = { "DB_DATA.PROD" = ["USAGE"] }
      all_task_privileges      = { "DB_DATA.PROD" = ["MONITOR", "OPERATE"] }
      all_stage_privileges     = { "DB_DATA.PROD" = ["READ", "WRITE"] }

      future_table_privileges     = { "DB_DATA.PROD" = ["SELECT", "INSERT", "UPDATE", "DELETE"] }
      future_view_privileges      = { "DB_DATA.PROD" = ["SELECT"] }
      future_procedure_privileges = { "DB_DATA.PROD" = ["USAGE"] }
      future_function_privileges  = { "DB_DATA.PROD" = ["USAGE"] }
      future_task_privileges      = { "DB_DATA.PROD" = ["MONITOR", "OPERATE"] }
      future_stage_privileges     = { "DB_DATA.PROD" = ["READ", "WRITE"] }
    }

    # Owns the monitoring tables, views, procedures and tasks, and is the role the
    # monitoring unit signs in with. Everything it needs is listed here and nothing
    # more. Add the people who should be able to run that unit to unit_runners.
    "MONITOR_ADMIN" = {
      comment            = "Owner of the standard monitoring objects"
      granted_users      = local.unit_runners
      account_privileges = ["EXECUTE TASK", "EXECUTE MANAGED TASK"]

      # The telemetry rollup and the pool suspend task read the event table view.
      granted_application_roles = ["SNOWFLAKE.EVENTS_VIEWER"]

      # SHOW COMPUTE POOLS only lists pools the role has a privilege on.
      compute_pool_privileges = { for p in local.monitored_compute_pools : p => ["MONITOR", "OPERATE"] }

      database_privileges = {
        "DB_ADMIN"  = ["USAGE"]
        "SNOWFLAKE" = ["IMPORTED PRIVILEGES"] # reads ACCOUNT_USAGE (query history, credits)
      }
      schema_privileges = {
        "DB_ADMIN.MONITORS" = ["USAGE", "CREATE TABLE", "CREATE VIEW", "CREATE PROCEDURE", "CREATE TASK"]
      }
    }

    # Owns the AI cost management objects (budgets, enforcement, CoCo limit
    # exceptions, dashboard backend) and is the role the ai_cost_mgmt unit signs
    # in with. It owns AI_JUNIOR and AI_MASTER when create_ai_cost_roles is true
    # (otherwise transfer them by hand). The right to ALTER USER the three CoCo
    # daily-limit parameters is NOT granted here, on purpose (README, "AI cost
    # management unit").
    "AI_COST_ADMIN" = {
      comment            = "Owner of the AI cost management objects"
      granted_users      = local.unit_runners
      account_privileges = ["EXECUTE TASK", "EXECUTE MANAGED TASK"]

      database_privileges = {
        "DB_ADMIN"  = ["USAGE"]
        "SNOWFLAKE" = ["IMPORTED PRIVILEGES"] # reads ACCOUNT_USAGE (AI usage, grants, users)
      }
      schema_privileges = {
        "DB_ADMIN.CORTEX_CODE" = ["USAGE", "CREATE TABLE", "CREATE VIEW", "CREATE PROCEDURE", "CREATE TASK"]
      }
    }

    # Microsoft Entra ID SCIM provisioning (integrations unit, scim_integrations).
    # Owns the users and roles Entra creates. Uncomment both entries together
    # with the SCIM example; ACCOUNTADMIN creates the integration, so it must
    # hold the role.
    # "AAD_PROVISIONER" = {
    #   comment            = "Owner of users and roles provisioned by Microsoft Entra ID (SCIM)"
    #   account_privileges = ["CREATE USER", "CREATE ROLE"]
    # }
    # "ACCOUNTADMIN" = {
    #   granted_roles = ["AAD_PROVISIONER"]
    # }

    # Read-only view of security metadata. SNOWFLAKE.SECURITY_VIEWER shows the
    # security views without the power to change anything (unlike inheriting
    # SECURITYADMIN).
    "SECURITY_ADMIN_CUSTOM" = {
      comment                = "Read-only access to security metadata"
      granted_roles          = []
      granted_database_roles = ["SNOWFLAKE.SECURITY_VIEWER"]
      granted_users          = ["USER1"]
    }
  },
  # A for expression, not "cond ? map : {}": HCL rejects a conditional whose two
  # sides are objects of different shapes.
  { for k, v in local.ai_cost_roles : k => v if local.create_ai_cost_roles })
}
