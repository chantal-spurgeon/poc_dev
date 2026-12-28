# environment/snowflake_account_name/warehouses/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

# Names say the size. All start suspended and suspend after a short idle time
# (Snowflake bills a 60-second minimum each time a warehouse resumes).
inputs = {
  warehouses = {
    "WH_XS" = {
      warehouse_size      = "XSMALL"
      warehouse_type      = "STANDARD"
      auto_suspend        = 60
      auto_resume         = true
      initially_suspended = true
      min_cluster_count   = 1
      max_cluster_count   = 1
      comment             = "Extra-small: default warehouse for ad hoc queries and light ELT"
    }

    "WH_SM" = {
      warehouse_size      = "SMALL"
      warehouse_type      = "STANDARD"
      auto_suspend        = 120
      auto_resume         = true
      initially_suspended = true
      min_cluster_count   = 1
      max_cluster_count   = 5
      scaling_policy      = "STANDARD"
      comment             = "Small, multi-cluster: dashboards and reporting concurrency"
    }

    "WH_LARGE" = {
      warehouse_size      = "LARGE"
      warehouse_type      = "SNOWPARK-OPTIMIZED"
      auto_suspend        = 60
      auto_resume         = true
      initially_suspended = true
      min_cluster_count   = 1
      max_cluster_count   = 2
      scaling_policy      = "ECONOMY"
      comment             = "Large, Snowpark-optimized (16x memory per node): Snowpark and ML workloads"
    }
  }
}
