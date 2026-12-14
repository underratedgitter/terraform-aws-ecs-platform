# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_resource "aws_db_instance" {
    defaults = {
      address = "app.abc123.ap-south-1.rds.amazonaws.com"
      port    = 5432
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:rds!db-00000000-0000-0000-0000-000000000000-AbCdEf"
        kms_key_id    = "alias/aws/secretsmanager"
        secret_status = "active"
      }]
    }
  }
}

variables {
  name                       = "app-dev"
  vpc_id                     = "vpc-0123456789abcdef0"
  subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  allowed_security_group_ids = ["sg-0123456789abcdef0"]
}

run "private_encrypted_with_no_password_in_state" {
  command = apply

  assert {
    condition     = aws_db_instance.this.publicly_accessible == false
    error_message = "the database must never be publicly accessible"
  }
  assert {
    condition     = aws_db_instance.this.storage_encrypted == true
    error_message = "storage must be encrypted"
  }
  assert {
    condition     = aws_db_instance.this.manage_master_user_password == true
    error_message = "RDS must own the master password so Terraform state never holds it"
  }
  assert {
    condition     = aws_db_instance.this.password == null
    error_message = "no password may be set from Terraform"
  }
  assert {
    condition     = output.secret_arn != ""
    error_message = "callers need the secret ARN to inject credentials into a service"
  }
}

run "only_listed_security_groups_can_connect" {
  command = apply

  variables {
    allowed_security_group_ids = ["sg-0123456789abcdef0", "sg-0123456789abcdef1"]
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.from_clients) == 2
    error_message = "one ingress rule per allowed security group"
  }
  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_ingress_rule.from_clients :
      r.from_port == 5432 && r.to_port == 5432 && r.cidr_ipv4 == null && r.referenced_security_group_id != null
    ])
    error_message = "rules must be port 5432 from a security group, never a CIDR"
  }
}

run "dev_defaults_are_single_az_and_deletable" {
  command = apply

  assert {
    condition     = aws_db_instance.this.multi_az == false && aws_db_instance.this.deletion_protection == false
    error_message = "defaults stay cheap and destroyable"
  }
  assert {
    condition     = aws_db_instance.this.skip_final_snapshot == false && aws_db_instance.this.final_snapshot_identifier == "app-dev-final"
    error_message = "a final snapshot is taken unless explicitly skipped"
  }
}

run "production_settings" {
  command = apply

  variables {
    multi_az            = true
    deletion_protection = true
  }

  assert {
    condition     = aws_db_instance.this.multi_az == true && aws_db_instance.this.deletion_protection == true
    error_message = "multi_az and deletion_protection must be honoured"
  }
}
