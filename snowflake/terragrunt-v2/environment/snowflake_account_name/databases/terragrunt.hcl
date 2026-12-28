# environment/snowflake_account_name/databases/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

inputs = {
  databases = {

    # Main data database. STAGING is transient (landing and transformation, no
    # Fail-safe); PROD holds curated tables and uses managed access, so only the
    # schema owner and MANAGE GRANTS can grant on its objects.
    "DB_DATA" = {
      comment                  = "Main data database"
      data_retention_time_days = 1

      schemas = {
        "STAGING" = {
          comment        = "Landing and transformation area"
          is_transient   = true
          managed_access = false
        }
        "PROD" = {
          comment        = "Curated, production-ready data"
          managed_access = true
        }
      }
    }

    # Admin objects: monitoring, alerts and AI cost management.
    #   MONITORS     filled by the monitoring unit
    #   CORTEX_CODE  filled by the ai_cost_mgmt unit (AI budgets, enforcement,
    #                CoCo and monthly-quota exceptions, the AI usage dashboard)
    "DB_ADMIN" = {
      comment = "Admin objects: monitoring, alerts and AI cost management"
      schemas = {
        "MONITORS" = {
          comment = "Monitoring tables, views, procedures and tasks"
        }
        "CORTEX_CODE" = {
          comment = "AI budgets, enforcement, limit exceptions and the AI usage dashboard backend"
        }
        # Network rules and secrets for external access (integrations unit).
        # Uncomment together with the external access example there.
        # "INTEGRATIONS" = {
        #   comment = "Network rules and secrets used by integrations"
        # }
      }
    }

    # Example read-only replica of a database in another account.
    # "DB_DATA_REPLICA" = {
    #   comment                  = "Disaster recovery replica of DB_DATA"
    #   data_retention_time_days = 1
    #   is_replica               = true
    #   primary_database_path    = "MY_ORG.PRIMARY_ACCOUNT.DB_DATA"
    #   schemas                  = {}
    # }
  }
}
