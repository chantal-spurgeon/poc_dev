# environment/snowflake_account_name/security/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

inputs = {
  network_policies = {
    "CORPORATE_VPN_ONLY" = {
      allowed_ip_list = ["192.168.1.0/24", "10.0.0.0/8"]
      comment         = "Allows sign-in only from the corporate network ranges (placeholder ranges)"
    }
  }
}

