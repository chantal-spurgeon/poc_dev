# terragrunt-v2/integrations.tf
#
# Security, notification, external access and catalog integrations, plus the
# network rules and secrets external access needs. Every input defaults to {},
# so nothing here is created until a unit fills one in (the integrations unit
# has commented examples). Integrations need CREATE INTEGRATION, which is why
# the integrations unit signs in as ACCOUNTADMIN.
#
# Secrets (OAuth client secrets, bearer tokens, generic secret strings) never go
# in a .hcl file: the unit reads them from environment variables with get_env()
# and passes them in the *_secrets inputs, which are marked sensitive.
#
# Preview resources (must be listed in preview_features_enabled in root.hcl):
#   snowflake_email_notification_integration, snowflake_external_access_integration

# ==============================================================================
# INPUTS
# ==============================================================================

# SAML2 single sign-on, e.g. Microsoft Entra ID (saml2_provider = "CUSTOM").
# The string flags take "true"/"false"; leave them out for Snowflake's default.
variable "saml2_integrations" {
  type = map(object({
    saml2_provider                      = string # OKTA, ADFS or CUSTOM (Entra ID uses CUSTOM)
    saml2_issuer                        = string # Entra: Microsoft Entra Identifier
    saml2_sso_url                       = string # Entra: Login URL
    saml2_x509_cert                     = string # IdP signing certificate, one line, no BEGIN/END lines
    enabled                             = optional(string)
    saml2_enable_sp_initiated           = optional(string)
    saml2_sp_initiated_login_page_label = optional(string)
    saml2_force_authn                   = optional(string)
    saml2_sign_request                  = optional(string)
    saml2_requested_nameid_format       = optional(string)
    saml2_post_logout_redirect_url      = optional(string)
    saml2_snowflake_acs_url             = optional(string)
    saml2_snowflake_issuer_url          = optional(string)
    allowed_user_domains                = optional(set(string))
    allowed_email_patterns              = optional(set(string))
    comment                             = optional(string)
  }))
  description = "SAML2 security integrations (SSO)."
  default     = {}
}

# SCIM user and role provisioning, e.g. from Microsoft Entra ID.
variable "scim_integrations" {
  type = map(object({
    scim_client    = string # OKTA, AZURE or GENERIC
    run_as_role    = string # AAD_PROVISIONER for AZURE; the role must exist and be granted to the creating role
    enabled        = optional(bool, true)
    network_policy = optional(string)
    sync_password  = optional(string) # "true"/"false"
    comment        = optional(string)
  }))
  description = "SCIM security integrations (provisioning)."
  default     = {}
}

# External OAuth: Snowflake accepts tokens issued by your IdP (e.g. Entra ID
# tokens from Power BI or custom apps).
variable "external_oauth_integrations" {
  type = map(object({
    external_oauth_type                             = string # OKTA, AZURE, PING_FEDERATE or CUSTOM
    external_oauth_issuer                           = string
    external_oauth_token_user_mapping_claim         = set(string) # e.g. ["upn"]
    external_oauth_snowflake_user_mapping_attribute = string      # LOGIN_NAME or EMAIL_ADDRESS
    enabled                                         = optional(bool, true)
    external_oauth_jws_keys_url                     = optional(set(string)) # AZURE: up to 3
    external_oauth_audience_list                    = optional(set(string))
    external_oauth_any_role_mode                    = optional(string) # DISABLE, ENABLE or ENABLE_FOR_PRIVILEGE
    external_oauth_allowed_roles_list               = optional(set(string))
    external_oauth_blocked_roles_list               = optional(set(string))
    external_oauth_scope_mapping_attribute          = optional(string)
    comment                                         = optional(string)
  }))
  description = "External OAuth security integrations."
  default     = {}
}

# Snowflake OAuth for custom clients: Snowflake issues the tokens to an app you
# register. String flags take "true"/"false".
variable "oauth_custom_client_integrations" {
  type = map(object({
    oauth_client_type            = string # CONFIDENTIAL or PUBLIC
    oauth_redirect_uri           = string
    enabled                      = optional(string)
    oauth_issue_refresh_tokens   = optional(string)
    oauth_refresh_token_validity = optional(number) # seconds
    oauth_enforce_pkce           = optional(string)
    oauth_use_secondary_roles    = optional(string) # IMPLICIT or NONE
    pre_authorized_roles_list    = optional(set(string))
    blocked_roles_list           = optional(set(string))
    network_policy               = optional(string)
    comment                      = optional(string)
  }))
  description = "Snowflake OAuth security integrations for custom clients."
  default     = {}
}

# Email notification integrations, used by SYSTEM$SEND_EMAIL and
# SYSTEM$SEND_SNOWFLAKE_NOTIFICATION (alerts, monitoring tasks). Recipients
# must be verified email addresses of users in the account.
variable "email_integrations" {
  type = map(object({
    enabled            = optional(bool, true)
    allowed_recipients = optional(set(string)) # unset = any verified address in the account
    comment            = optional(string)
  }))
  description = "Email notification integrations (preview resource)."
  default     = {}
}

# Network rules, keyed "DATABASE.SCHEMA.NAME". External access uses EGRESS +
# HOST_PORT rules (e.g. "api.example.com:443").
variable "network_rules" {
  type = map(object({
    type       = string # HOST_PORT, IPV4, ...
    mode       = string # EGRESS, INGRESS, ...
    value_list = set(string)
    comment    = optional(string)
  }))
  description = "Network rules, keyed DATABASE.SCHEMA.NAME."
  default     = {}
}

# Generic string secrets (API keys, tokens), keyed "DATABASE.SCHEMA.NAME".
# Sensitive: fill from get_env() in the unit, never from a literal.
variable "generic_secrets" {
  type = map(object({
    secret_string = string
    comment       = optional(string)
  }))
  description = "Generic string secrets, keyed DATABASE.SCHEMA.NAME."
  default     = {}
  sensitive   = true
}

# External access integrations: let UDFs, procedures, notebooks and apps reach
# outside hosts through the listed network rules and secrets.
variable "external_access_integrations" {
  type = map(object({
    allowed_network_rules  = list(string)           # fully qualified, e.g. DB_ADMIN.INTEGRATIONS.EXAMPLE_API_EGRESS
    allowed_secrets        = optional(list(string)) # fully qualified secret names; unset = none allowed
    enabled                = optional(bool, true)
    comment                = optional(string)
  }))
  description = "External access integrations (preview resource)."
  default     = {}
}

# Catalog integrations for Apache Iceberg REST catalogs (Snowflake Open
# Catalog / Polaris, AWS Glue Iceberg REST, Unity, ...). auth_type picks one
# of OAUTH, BEARER or SIGV4; the credentials go in catalog_integration_secrets.
variable "catalog_integrations" {
  type = map(object({
    enabled                  = optional(bool, true)
    catalog_namespace        = optional(string)
    refresh_interval_seconds = optional(number)
    comment                  = optional(string)
    rest_config = object({
      catalog_uri            = string
      prefix                 = optional(string)
      catalog_name           = optional(string)
      catalog_api_type       = optional(string) # PUBLIC, AWS_GLUE, ...
      access_delegation_mode = optional(string) # VENDED_CREDENTIALS or EXTERNAL_VOLUME_CREDENTIALS
    })
    auth_type            = string # OAUTH, BEARER or SIGV4
    oauth_token_uri      = optional(string)
    oauth_allowed_scopes = optional(list(string))
    sigv4_iam_role       = optional(string)
    sigv4_signing_region = optional(string)
    sigv4_external_id    = optional(string)
  }))
  description = "Iceberg REST catalog integrations."
  default     = {}

  validation {
    condition     = alltrue([for k, v in var.catalog_integrations : contains(["OAUTH", "BEARER", "SIGV4"], upper(v.auth_type))])
    error_message = "catalog_integrations: auth_type must be OAUTH, BEARER or SIGV4."
  }
}

# Credentials for catalog_integrations, same keys. OAUTH needs oauth_client_id
# and oauth_client_secret; BEARER needs bearer_token.
variable "catalog_integration_secrets" {
  type = map(object({
    oauth_client_id     = optional(string)
    oauth_client_secret = optional(string)
    bearer_token        = optional(string)
  }))
  description = "Catalog integration credentials (sensitive), keyed like catalog_integrations."
  default     = {}
  sensitive   = true
}

# ==============================================================================
# SAML2 (SSO)
# ==============================================================================
resource "snowflake_saml2_integration" "saml2" {
  for_each = var.saml2_integrations

  name                                = upper(each.key)
  saml2_provider                      = each.value.saml2_provider
  saml2_issuer                        = each.value.saml2_issuer
  saml2_sso_url                       = each.value.saml2_sso_url
  saml2_x509_cert                     = each.value.saml2_x509_cert
  enabled                             = each.value.enabled
  saml2_enable_sp_initiated           = each.value.saml2_enable_sp_initiated
  saml2_sp_initiated_login_page_label = each.value.saml2_sp_initiated_login_page_label
  saml2_force_authn                   = each.value.saml2_force_authn
  saml2_sign_request                  = each.value.saml2_sign_request
  saml2_requested_nameid_format       = each.value.saml2_requested_nameid_format
  saml2_post_logout_redirect_url      = each.value.saml2_post_logout_redirect_url
  saml2_snowflake_acs_url             = each.value.saml2_snowflake_acs_url
  saml2_snowflake_issuer_url          = each.value.saml2_snowflake_issuer_url
  allowed_user_domains                = each.value.allowed_user_domains
  allowed_email_patterns              = each.value.allowed_email_patterns
  comment                             = each.value.comment
}

# ==============================================================================
# SCIM (PROVISIONING)
# ==============================================================================
resource "snowflake_scim_integration" "scim" {
  for_each = var.scim_integrations

  name           = upper(each.key)
  scim_client    = upper(each.value.scim_client)
  run_as_role    = each.value.run_as_role
  enabled        = each.value.enabled
  network_policy = each.value.network_policy
  sync_password  = each.value.sync_password
  comment        = each.value.comment
}

# ==============================================================================
# EXTERNAL OAUTH
# ==============================================================================
resource "snowflake_external_oauth_integration" "external_oauth" {
  for_each = var.external_oauth_integrations

  name                                            = upper(each.key)
  enabled                                         = each.value.enabled
  external_oauth_type                             = upper(each.value.external_oauth_type)
  external_oauth_issuer                           = each.value.external_oauth_issuer
  external_oauth_token_user_mapping_claim         = each.value.external_oauth_token_user_mapping_claim
  external_oauth_snowflake_user_mapping_attribute = each.value.external_oauth_snowflake_user_mapping_attribute
  external_oauth_jws_keys_url                     = each.value.external_oauth_jws_keys_url
  external_oauth_audience_list                    = each.value.external_oauth_audience_list
  external_oauth_any_role_mode                    = each.value.external_oauth_any_role_mode
  external_oauth_allowed_roles_list               = each.value.external_oauth_allowed_roles_list
  external_oauth_blocked_roles_list               = each.value.external_oauth_blocked_roles_list
  external_oauth_scope_mapping_attribute          = each.value.external_oauth_scope_mapping_attribute
  comment                                         = each.value.comment
}

# ==============================================================================
# SNOWFLAKE OAUTH FOR CUSTOM CLIENTS
# ==============================================================================
resource "snowflake_oauth_integration_for_custom_clients" "oauth_custom" {
  for_each = var.oauth_custom_client_integrations

  name                         = upper(each.key)
  oauth_client_type            = upper(each.value.oauth_client_type)
  oauth_redirect_uri           = each.value.oauth_redirect_uri
  enabled                      = each.value.enabled
  oauth_issue_refresh_tokens   = each.value.oauth_issue_refresh_tokens
  oauth_refresh_token_validity = each.value.oauth_refresh_token_validity
  oauth_enforce_pkce           = each.value.oauth_enforce_pkce
  oauth_use_secondary_roles    = each.value.oauth_use_secondary_roles
  pre_authorized_roles_list    = each.value.pre_authorized_roles_list
  blocked_roles_list           = each.value.blocked_roles_list
  network_policy               = each.value.network_policy
  comment                      = each.value.comment
}

# ==============================================================================
# EMAIL NOTIFICATIONS (preview)
# ==============================================================================
resource "snowflake_email_notification_integration" "email" {
  for_each = var.email_integrations

  name               = upper(each.key)
  enabled            = each.value.enabled
  allowed_recipients = each.value.allowed_recipients
  comment            = each.value.comment
}

# ==============================================================================
# NETWORK RULES AND SECRETS (for external access)
# ==============================================================================
resource "snowflake_network_rule" "rules" {
  for_each = var.network_rules

  database   = upper(split(".", each.key)[0])
  schema     = upper(split(".", each.key)[1])
  name       = upper(split(".", each.key)[2])
  type       = upper(each.value.type)
  mode       = upper(each.value.mode)
  value_list = each.value.value_list
  comment    = each.value.comment
}

# for_each cannot use a sensitive map, but the keys (object names) are not
# secret, so only they are unwrapped.
resource "snowflake_secret_with_generic_string" "secrets" {
  for_each = toset(nonsensitive(keys(var.generic_secrets)))

  database      = upper(split(".", each.key)[0])
  schema        = upper(split(".", each.key)[1])
  name          = upper(split(".", each.key)[2])
  secret_string = var.generic_secrets[each.key].secret_string
  comment       = var.generic_secrets[each.key].comment
}

# ==============================================================================
# EXTERNAL ACCESS (preview)
# ==============================================================================
resource "snowflake_external_access_integration" "external_access" {
  for_each = var.external_access_integrations

  name                  = upper(each.key)
  enabled               = each.value.enabled
  allowed_network_rules = [for r in each.value.allowed_network_rules : upper(r)]
  comment               = each.value.comment

  allowed_authentication_secrets {
    secrets = length(coalesce(each.value.allowed_secrets, [])) > 0 ? [for s in each.value.allowed_secrets : upper(s)] : null
    none    = length(coalesce(each.value.allowed_secrets, [])) > 0 ? null : true
  }

  depends_on = [snowflake_network_rule.rules, snowflake_secret_with_generic_string.secrets]
}

# ==============================================================================
# ICEBERG REST CATALOGS
# ==============================================================================
resource "snowflake_catalog_integration_iceberg_rest" "catalogs" {
  for_each = var.catalog_integrations

  name                     = upper(each.key)
  enabled                  = each.value.enabled
  catalog_namespace        = each.value.catalog_namespace
  refresh_interval_seconds = each.value.refresh_interval_seconds
  comment                  = each.value.comment

  rest_config {
    catalog_uri            = each.value.rest_config.catalog_uri
    prefix                 = each.value.rest_config.prefix
    catalog_name           = each.value.rest_config.catalog_name
    catalog_api_type       = each.value.rest_config.catalog_api_type
    access_delegation_mode = each.value.rest_config.access_delegation_mode
  }

  dynamic "oauth_rest_authentication" {
    for_each = upper(each.value.auth_type) == "OAUTH" ? [1] : []
    content {
      oauth_token_uri      = each.value.oauth_token_uri
      oauth_allowed_scopes = each.value.oauth_allowed_scopes
      oauth_client_id      = var.catalog_integration_secrets[each.key].oauth_client_id
      oauth_client_secret  = var.catalog_integration_secrets[each.key].oauth_client_secret
    }
  }

  dynamic "bearer_rest_authentication" {
    for_each = upper(each.value.auth_type) == "BEARER" ? [1] : []
    content {
      bearer_token = var.catalog_integration_secrets[each.key].bearer_token
    }
  }

  dynamic "sigv4_rest_authentication" {
    for_each = upper(each.value.auth_type) == "SIGV4" ? [1] : []
    content {
      sigv4_iam_role       = each.value.sigv4_iam_role
      sigv4_signing_region = each.value.sigv4_signing_region
      sigv4_external_id    = each.value.sigv4_external_id
    }
  }
}
