# environment/snowflake_account_name/integrations/terragrunt.hcl

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}//snowflake/terragrunt-v2"
}

# Placeholder role ARN and buckets: replace with real ones before using a stage.
inputs = {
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
}
