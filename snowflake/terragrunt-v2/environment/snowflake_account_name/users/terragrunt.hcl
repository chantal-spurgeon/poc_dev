# environment/snowflake_account_name/users/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

# Users refer to warehouses and network policies by name; these must exist first.
# Roles are granted to users in the rbac unit (granted_users), which runs after
# this one; default_role may name a role rbac has not created yet.
dependencies {
  paths = ["../security", "../warehouses"]
}

inputs = {
  users = {
    "USER1" = {
      user_type               = "PERSON"
      login_name              = "USER1"
      email                   = "user1@example.com"
      first_name              = "User"
      last_name               = "One"
      default_role            = "DATA_EDITOR"
      default_secondary_roles = ["ALL"]
      default_warehouse       = "WH_XS"
      default_namespace       = "DB_DATA.STAGING"
      network_policy          = null
      comment                 = "Example analyst / engineer"

      # Null placeholders: map(any) needs the same keys in every entry
      rsa_public_key   = null
      rsa_public_key_2 = null
    }

    "USER2" = {
      user_type               = "PERSON"
      login_name              = "USER2"
      email                   = "user2@example.com"
      first_name              = "User"
      last_name               = "Two"
      default_role            = "DATA_EDITOR"
      default_secondary_roles = ["ALL"]
      default_warehouse       = "WH_XS"
      default_namespace       = "DB_DATA.STAGING"
      network_policy          = null
      comment                 = "Example analyst / engineer"

      rsa_public_key   = null
      rsa_public_key_2 = null
    }

    # Service account: key-pair sign-in only, from the corporate network.
    "USER3" = {
      user_type               = "SERVICE"
      login_name              = "USER3"
      email                   = "data-platform@example.com"
      default_role            = "DATA_EDITOR"
      default_secondary_roles = ["ALL"]
      default_warehouse       = "WH_XS"
      default_namespace       = "DB_DATA.PROD"
      network_policy          = "CORPORATE_VPN_ONLY"
      comment                 = "Example service account (pipelines)"
      rsa_public_key          = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEArSLIeQeToXiKeza8EAE+O46/4qAK6WnNE1gqbkQbwF9LWi/6uoTxNpY/DGNbM2Qbzr1RQO7CZb3CsklGh39ry2HOTXnRAQRXiiVQgNlson9twYU9mgpVjWO9j1kK1BQdLwp//QuYoywU+Mrm32xACiUoX1TX8hz54PcjAX92RRQ+IrCTY42THTBycUu95thf3uXKSHlmy6xzdLXdFeU2Yebf73OpmBeCfHDDGYNiDOLgZnay/JfVQAKQwuwSHWCxAcgt7etZ9QJqfAhMOT4q4AB7f4C5vgAEUq4xhhPELdCa42vT6KC7WnbLGvu6Govv1sL0yK54Wk+ePflx2MXW1wIDAQAB"

      # Null placeholders for the person-only fields
      rsa_public_key_2 = null
      first_name       = null
      last_name        = null
    }
  }
}
