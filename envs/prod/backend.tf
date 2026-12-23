terraform {
  # Partial configuration: bucket, region and lock table come from backend.hcl,
  # which `bootstrap` generates values for. Keeping them out of version control
  # means this repository does not publish the account ID in the bucket name, and
  # `terraform init -backend=false` still works in CI for fmt and validate.
  #
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key     = "envs/prod/terraform.tfstate"
    encrypt = true

    # Lock with an object next to the state. backend.hcl still names the DynamoDB
    # table, so both locks are taken until that table is retired (see README).
    use_lockfile = true
  }
}
