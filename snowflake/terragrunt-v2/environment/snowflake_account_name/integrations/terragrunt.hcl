# environment/snowflake_account_name/integrations/terragrunt.hcl
#
# Account-level integrations. Signs in as ACCOUNTADMIN (CREATE INTEGRATION).
#
# Only the storage integrations are active. The other examples are commented
# out because they need an identity provider, a mail-enabled user, an outside
# API or a catalog this account doesn't have. To turn one on: fill in the real
# values, uncomment it, and uncomment anything listed under "Needs". Every
# example name below is a placeholder. README, "Integrations", has the steps
# each one needs outside Terraform.
#
# Secrets are never written here: they are read from environment variables
# with get_env(), so they don't end up in git.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

# Network rules and secrets (external access) live in a schema.
dependencies {
  paths = ["../databases"]
}

inputs = {

  # ---------------------------------------------------------------------------
  # Storage integrations (active). Placeholder role ARN and buckets: replace
  # with real ones before using a stage.
  # ---------------------------------------------------------------------------
  storage_integrations = {
    "S3_DATA_LAKE" = {
      provider                  = "S3"
      type                      = "EXTERNAL_STAGE"
      storage_aws_role_arn      = "arn:aws:iam::123456789012:role/snowflake-access-role"
      storage_allowed_locations = ["s3://example-data-lake/raw/"]
      comment                   = "S3 data lake (external stages)"
    }

    "GCS_DATA_LAKE" = {
      provider                  = "GCS"
      type                      = "EXTERNAL_STAGE"
      storage_aws_role_arn      = null # map(any) needs the same keys in every entry
      storage_allowed_locations = ["gcs://example-data-lake/raw/"]
      comment                   = "GCS data lake (external stages)"
    }
  }

  # ---------------------------------------------------------------------------
  # 1. Azure authentication (Microsoft Entra ID)
  #
  # SSO: SAML2. Values come from the Entra enterprise application (Single
  # sign-on > SAML): Login URL, Microsoft Entra Identifier, and the Base64
  # signing certificate on one line without the BEGIN/END lines.
  # ---------------------------------------------------------------------------
  # saml2_integrations = {
  #   "ENTRA_ID_SSO" = {
  #     saml2_provider                      = "CUSTOM"
  #     saml2_issuer                        = "https://sts.windows.net/<tenant-id>/"
  #     saml2_sso_url                       = "https://login.microsoftonline.com/<tenant-id>/saml2"
  #     saml2_x509_cert                     = "MIIC8D...one-line-base64...="
  #     saml2_enable_sp_initiated           = "true"
  #     saml2_sp_initiated_login_page_label = "Sign in with Entra ID"
  #     saml2_snowflake_acs_url             = "https://<org>-<account>.snowflakecomputing.com/fed/login"
  #     saml2_snowflake_issuer_url          = "https://<org>-<account>.snowflakecomputing.com"
  #     comment                             = "Microsoft Entra ID single sign-on"
  #   }
  # }

  # Provisioning: SCIM. Entra ID creates and updates users and roles in
  # Snowflake; they are owned by AAD_PROVISIONER.
  # Needs: the AAD_PROVISIONER role in rbac (commented there) and, for
  # network_policy, a policy that allows Entra's IP ranges (README).
  # scim_integrations = {
  #   "ENTRA_ID_PROVISIONING" = {
  #     scim_client = "AZURE"
  #     run_as_role = "AAD_PROVISIONER"
  #     # network_policy = "ENTRA_SCIM_POLICY"
  #     comment     = "Microsoft Entra ID user and role provisioning"
  #   }
  # }

  # ---------------------------------------------------------------------------
  # 2. Email
  #
  # For SYSTEM$SEND_EMAIL / SYSTEM$SEND_SNOWFLAKE_NOTIFICATION (alerts and the
  # monitoring tasks). Recipients must be verified emails of users in this
  # account. Leave allowed_recipients out to allow any verified address.
  # ---------------------------------------------------------------------------
  # email_integrations = {
  #   "EMAIL_ALERTS" = {
  #     allowed_recipients = ["data-platform@example.com"]
  #     comment            = "Alerts and monitoring notifications"
  #   }
  # }

  # ---------------------------------------------------------------------------
  # 3. External access
  #
  # Lets procedures, UDFs, notebooks and apps call an outside API: an EGRESS
  # network rule for the host, a secret for its key, and the integration that
  # allows both. Needs: the DB_ADMIN.INTEGRATIONS schema (commented in the
  # databases unit) and the secret value in the EXAMPLE_API_KEY environment
  # variable.
  # ---------------------------------------------------------------------------
  # network_rules = {
  #   "DB_ADMIN.INTEGRATIONS.EXAMPLE_API_EGRESS" = {
  #     type       = "HOST_PORT"
  #     mode       = "EGRESS"
  #     value_list = ["api.example.com:443"]
  #     comment    = "Outbound HTTPS to the example API"
  #   }
  # }
  #
  # generic_secrets = {
  #   "DB_ADMIN.INTEGRATIONS.EXAMPLE_API_KEY" = {
  #     secret_string = get_env("EXAMPLE_API_KEY")
  #     comment       = "API key for the example API"
  #   }
  # }
  #
  # external_access_integrations = {
  #   "EXAMPLE_API_ACCESS" = {
  #     allowed_network_rules = ["DB_ADMIN.INTEGRATIONS.EXAMPLE_API_EGRESS"]
  #     allowed_secrets       = ["DB_ADMIN.INTEGRATIONS.EXAMPLE_API_KEY"]
  #     comment               = "Outbound access to the example API"
  #   }
  # }

  # ---------------------------------------------------------------------------
  # 4. OAuth
  #
  # External OAuth: Snowflake accepts Entra ID tokens, e.g. Power BI SSO or a
  # custom app. The audience is the Entra application ID URI of the Snowflake
  # OAuth resource app (Power BI uses the one shown).
  # ---------------------------------------------------------------------------
  # external_oauth_integrations = {
  #   "ENTRA_ID_OAUTH" = {
  #     external_oauth_type                             = "AZURE"
  #     external_oauth_issuer                           = "https://sts.windows.net/<tenant-id>/"
  #     external_oauth_jws_keys_url                     = ["https://login.microsoftonline.com/<tenant-id>/discovery/v2.0/keys"]
  #     external_oauth_audience_list                    = ["https://analysis.windows.net/powerbi/connector/Snowflake"]
  #     external_oauth_token_user_mapping_claim         = ["upn"]
  #     external_oauth_snowflake_user_mapping_attribute = "LOGIN_NAME"
  #     external_oauth_any_role_mode                    = "DISABLE"
  #     comment                                         = "Entra ID tokens (Power BI, custom apps)"
  #   }
  # }

  # Snowflake OAuth for a custom client: Snowflake issues the tokens to an app
  # you register (BI tool, internal web app). The client ID and secret are
  # read afterwards with SYSTEM$SHOW_OAUTH_CLIENT_SECRETS.
  # oauth_custom_client_integrations = {
  #   "EXAMPLE_APP_OAUTH" = {
  #     oauth_client_type            = "CONFIDENTIAL"
  #     oauth_redirect_uri           = "https://app.example.com/oauth/callback"
  #     oauth_issue_refresh_tokens   = "true"
  #     oauth_refresh_token_validity = 86400
  #     blocked_roles_list           = ["SYSADMIN"] # ACCOUNTADMIN, SECURITYADMIN, ORGADMIN are blocked by default
  #     comment                      = "Example custom OAuth client"
  #   }
  # }

  # ---------------------------------------------------------------------------
  # 5. Catalog (Apache Iceberg REST)
  #
  # Reads Iceberg tables managed by an outside catalog: Snowflake Open Catalog
  # / Apache Polaris (OAUTH), AWS Glue Iceberg REST (SIGV4) or another REST
  # catalog (BEARER). The credentials come from environment variables.
  # ---------------------------------------------------------------------------
  # catalog_integrations = {
  #   "OPEN_CATALOG" = {
  #     catalog_namespace = "analytics"
  #     rest_config = {
  #       catalog_uri  = "https://<account>.snowflakecomputing.com/polaris/api/catalog"
  #       catalog_name = "example_catalog"
  #     }
  #     auth_type            = "OAUTH"
  #     oauth_allowed_scopes = ["PRINCIPAL_ROLE:ALL"]
  #     comment              = "Snowflake Open Catalog"
  #   }
  #
  #   "GLUE_CATALOG" = {
  #     catalog_namespace = "analytics"
  #     rest_config = {
  #       catalog_uri      = "https://glue.us-east-1.amazonaws.com/iceberg"
  #       catalog_name     = "123456789012"
  #       catalog_api_type = "AWS_GLUE"
  #     }
  #     auth_type            = "SIGV4"
  #     sigv4_iam_role       = "arn:aws:iam::123456789012:role/snowflake-glue-role"
  #     sigv4_signing_region = "us-east-1"
  #     comment              = "AWS Glue Iceberg REST catalog"
  #   }
  # }
  #
  # catalog_integration_secrets = {
  #   "OPEN_CATALOG" = {
  #     oauth_client_id     = get_env("OPEN_CATALOG_CLIENT_ID")
  #     oauth_client_secret = get_env("OPEN_CATALOG_CLIENT_SECRET")
  #   }
  # }
}
