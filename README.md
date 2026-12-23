# terraform-aws-ecs-platform

Terraform that provisions a working AWS environment for a containerised web
service: network, container hosts, load balancer, registry, logs and alarms.
The platform is three modules wired together by one environment directory,
the environment's state lives in S3 with S3 and DynamoDB locking, and CI validates
every configuration and plans the dev environment on pull requests without
holding a single long-lived AWS key.

It exists to run a small containerised Node service, which otherwise deploys
to a PaaS that hides all of the below.

---

## What it builds

```
                            internet
                                │
                        ┌───────▼────────┐
                        │  ALB  :80      │   sg: 0.0.0.0/0 → :80
                        │  2 public AZs  │
                        └───────┬────────┘
                                │ container port (3000)
                                │ (source: the ALB's security group, nothing else)
        ┌───────────────────────▼───────────────────────┐
        │  ECS cluster — EC2 capacity provider          │
        │  ┌─────────────────────────────────────────┐  │
        │  │ t3.micro  ·  ASG 1-2  ·  IMDSv2 only    │  │
        │  │   task: awsvpc, own ENI and SG          │  │
        │  │   256 CPU / 256 MiB, hard memory limit  │  │
        │  └─────────────────────────────────────────┘  │
        └───────┬───────────────────────┬───────────────┘
                │                       │
        ┌───────▼──────┐        ┌───────▼─────────┐
        │ ECR          │        │ CloudWatch Logs │
        │ scan on push │        │ 14-day retention│
        │ 10-image cap │        └───────┬─────────┘
        └──────────────┘                │
                               ┌────────▼──────────┐
                               │ Alarms            │
                               │ unhealthy targets │
                               │ 5xx rate > 5%     │
                               └───────────────────┘

  VPC 10.20.0.0/16 — 2 public /24, 2 private /24, IGW, optional NAT
```

---

## The decisions worth arguing about

**No NAT gateway by default.** A NAT gateway is about $41/month before data
processing — more than everything else in dev combined, and not in the free tier.
With `enable_nat_gateway = false` the container hosts run in the public subnets
with a public IP, because a private subnet with no NAT cannot reach ECR or the
ECS control plane and the instance simply never joins the cluster. They are not
exposed by that: their security group has no ingress rule. Tasks are different:
their network interfaces never get a public IP, so without the NAT gateway the
application has no outbound internet access (image pulls, logs and secrets go
through the host and keep working). Set it to `true` and the same code moves them to private subnets
and drops their public IPs — `workload_subnet_ids` switches, nothing else changes.

**One NAT gateway, not one per AZ**, when it is on. Halves the cost and creates a
single-AZ dependency for outbound traffic. Correct for dev, wrong for production,
and written down here so it is a decision rather than an oversight.

**`awsvpc` networking**, not `bridge` with a dynamic host port. Every task gets its
own network interface and security group, so the load balancer reaches one port on
the tasks, and the databases admit this service rather than every container on the
hosts. The price is density: a t3.micro supports two ENIs, one of them the host's,
so it runs one task, and a t3.small runs two. ENI trunking does not support t3. On
a single t3.micro a rolling deploy therefore waits for the capacity provider to
add a second host.

**No CPU limit on the task, a hard memory limit.** CPU is compressible — a task
over its share is slowed. Memory is not: over the limit, something is killed.
Setting a CPU limit throttles the container at its quota even on an idle host,
which surfaces as latency nobody can explain from the dashboards.

**A hand-written task execution policy** instead of `AmazonECSTaskExecutionRolePolicy`.
The managed policy grants ECR read on every repository in the account and log
writes to every group. The one in `modules/service` grants the same actions
scoped to this repository ARN and this log group ARN. `ecr:GetAuthorizationToken`
stays on `*` because it is account-level and cannot be scoped — that one is worth
knowing rather than pretending away.

**Read-only container, no Linux capabilities.** The root filesystem is read-only
with a 64 MiB in-memory `/tmp`, and every capability is dropped, so code running
in a compromised container cannot change the image's files or use root's kernel
privileges. An image that writes elsewhere needs the path in the service module's
`tmpfs_mounts`; one that starts as root and switches user needs `SETUID` and
`SETGID` in `linux_capabilities`.

**Task role separate from execution role, and empty.** The execution role belongs
to the ECS agent — it pulls the image and creates log streams. The task role
belongs to the application. The app calls no AWS API today, so its role has no
policies. Anything it needs later attaches there, not to the execution role,
which is the mistake that quietly gives a web process permission to pull every
image in the account.

**No SSH.** No key pair, no port 22, anywhere. `AmazonSSMManagedInstanceCore` on
the instance role means access is `aws ssm start-session`, which is authenticated
by IAM and logged in CloudTrail.

**IMDSv2 required.** `http_tokens = "required"` on the launch template. IMDSv1
answers any process that can make an HTTP request, which turns an SSRF in the app
into the instance role's credentials.

**OIDC for CI, not an access key.** `bootstrap` creates a role GitHub Actions
assumes through the GitHub OIDC provider, with the trust policy scoped by
`sub` to this one repository. Credentials last an hour and cannot be replayed
from anywhere else. The alternative — an access key in a repository secret — is a
permanent credential in a place a lot of people can read.

**Terraform owns the service, CI owns the release.** The ECS service ignores
changes to `task_definition` and `desired_count`, so a deploy that registers a new
task revision does not show up as drift, and a `terraform apply` does not roll the
running version back to whatever the tfvars said.

---

## Cost

Monthly figures for `ap-south-1`, **on-demand, USD, 730 hours**, taken from the
public AWS Price List API on 2026-12-14 (the `index.json` for AmazonEC2,
AWSELB, AmazonRDS, AmazonElastiCache and AmazonCloudWatch in that region). They
are what the resources cost once the free tier is gone, not a quote: data
transfer, load balancer capacity units (LCUs), request volume and taxes are
extra. Check the [AWS Pricing Calculator](https://calculator.aws/) before you
rely on them.

| Line item | Unit price | dev | prod |
|---|---|---:|---:|
| EC2 `t3.micro` (dev, 1) / `t3.small` (prod, 2) | $0.0112 / $0.0224 per hour | 8.18 | 32.70 |
| Application Load Balancer, hours only | $0.0239 per hour (+ $0.008 per LCU-hour) | 17.45 | 17.45 |
| EBS gp3, 30 GiB per host | $0.0912 per GiB-month | 2.74 | 5.47 |
| NAT gateway, hours only | $0.056 per hour (+ $0.056 per GB processed) | off | 40.88 |
| CloudWatch alarms (4) | $0.10 per alarm-month; 10 free | 0.40 | 0.40 |
| **Base total** | | **~28** | **~97** |
| *Optional:* RDS PostgreSQL `db.t4g.micro`, 20 GiB gp3 | $0.021 per hour, $0.131 per GiB-month (Multi-AZ: $0.042, $0.262) | 17.95 | 35.90 |
| *Optional:* ElastiCache Redis `cache.t4g.micro` | $0.020 per node-hour | 14.60 (1 node) | 29.20 (2 nodes) |
| **With both optional stores** | | **~61** | **~162** |

Not in the table, because they depend on use: CloudWatch Logs ingest
($0.67/GB), Container Insights and VPC flow logs (prod), ECR storage, Secrets
Manager (billed per secret), public IPv4 addresses (billed per hour; I did not
check this rate), each extra `t3.small` host autoscaling adds ($16.35), and RDS
backup storage beyond the size of the database.

Free tier: in the first 12 months of an account, 750 hours a month of
`t3.micro` and of ALB, 30 GiB of EBS and 10 alarms are free, which is why dev is
close to $0 in that window. **The NAT gateway, RDS Multi-AZ, ElastiCache and prod
are not covered.**

`terraform destroy` in `envs/dev` removes everything except the state bucket,
the lock table and the CI role, all of which live in `bootstrap`; the bucket and
table carry `prevent_destroy`.

---

## Running it

Needs Terraform ≥ 1.17.1 (what every `required_version` pins), the AWS CLI and
Docker, plus credentials for an account you are willing to spend in.

```bash
# 1. State backend, one time per account.
cd bootstrap
terraform init
terraform apply -var='github_repository=underratedgitter/terraform-aws-ecs-platform'
terraform output backend_block     # values for step 2

# 2. Point the dev environment at that backend.
cd ../envs/dev
cp backend.hcl.example backend.hcl        # bucket, region and table from above
cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config=backend.hcl

# 3. Create the ECR repository first. The service waits for tasks to reach a
#    steady state, and they cannot start from an empty repository.
terraform apply -target=module.service.aws_ecr_repository.this

# 4. Build and push the image as the tag in terraform.tfvars (default: latest).
#    The terraform output calls need envs/dev as the working directory; the
#    docker build needs the application's Dockerfile as its context.
REGISTRY="$(terraform output -raw ecr_repository_url | cut -d/ -f1)"
IMAGE="$(terraform output -raw ecr_repository_url):latest"
aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY"
docker build -t "$IMAGE" /path/to/application
docker push "$IMAGE"

# 5. Read the plan before applying it.
terraform plan -out=tfplan
terraform apply tfplan

# 6. Open the service.
terraform output url
```

`bootstrap` creates the GitHub OIDC provider by default. An account can hold only
one, so if it already exists pass `-var='create_oidc_provider=false'` and the
configuration reads the existing provider instead.

Steps 3 and 4 are only needed on the first deploy, when the repository is empty.
If you change `image_tag` in `terraform.tfvars`, push that tag rather than
`latest`: after the first deploy it is only a bootstrap value, and a release is
a new task revision. ECR tags are immutable, so each tag, `latest` included, can
be pushed once: to replace a bootstrap image, push a new tag and set `image_tag`
to it.

Do not set `desired_count = 0` to get around this: the service ignores changes to
`desired_count`, so raising it later would not take effect.

### Moving an existing stack from bridge to awsvpc

The first apply after this change replaces the target group and the ECS service.
The service keeps its name, so the old one is destroyed before the new one starts:
**expect downtime** until the new tasks pass their health checks.

1. Set `image_tag` to the tag that is running now. The new service starts from
   Terraform's task definition, not from the last one CI deployed. CI deploys by
   digest, so look up that digest's tag in ECR.
2. With `enable_postgres` or `enable_redis` on, first run
   `terraform apply -target=module.service.aws_security_group.tasks`. Their rules
   are keyed by security group ID, which has to exist before they can be planned.
3. Plan, check that only the service, its target group, task definition and
   security group rules change, and apply in a quiet period.

### State locking

Both environments lock twice: with an S3 object next to the state
(`use_lockfile = true` in `envs/*/backend.tf`) and with the DynamoDB table named
in `backend.hcl`. Terraform has deprecated the DynamoDB lock; taking both for one
release means an older checkout, which only knows the table, cannot run beside a
newer one. After pulling this change, run
`terraform init -reconfigure -backend-config=backend.hcl` once in each environment.

The follow-up, once every checkout and CI run uses `use_lockfile`:

1. Remove `dynamodb_table` from `backend.hcl` (and its example), from the plan job
   in `.github/workflows/terraform.yml` and from `backend_block` in `bootstrap`;
   run `terraform init -reconfigure` again.
2. In `bootstrap`, remove the `aws_dynamodb_table.locks` resource (it has
   `prevent_destroy`), the `lock_table` output and the `dynamodb:*` statement of the
   CI role, then apply.

### Tearing it down

```bash
cd envs/dev && terraform destroy
```

The state bucket and lock table survive on purpose. Remove `prevent_destroy` in
`bootstrap/main.tf` first if you really want them gone.

---

## Production

`envs/prod` is `envs/dev` with the settings a real service needs. It has its own
state key (`envs/prod/terraform.tfstate`) in the same bucket, a different VPC
range (`10.30.0.0/16`) and the name suffix `-prod`, so both can live in one account.

| | dev | prod |
|---|---|---|
| NAT gateway, hosts in private subnets (no public IP) | off | **on** |
| Container hosts / tasks | 1 / 1 (ASG 1–2) | **2 / 2** (ASG 2–4) |
| Instance type | `t3.micro` | `t3.small` |
| HTTPS | optional | **required** (the plan fails without `domain_name` or `certificate_arn`) |
| Load balancer deletion protection | off | **on** |
| VPC flow logs, Container Insights | off | **on** |
| Log retention | 14 days | 90 days |
| Task autoscaling | off | **on** (2 to 6) |
| Load balancer access logs in S3 | off | **on**, kept 90 days (`enable_access_logs`) |

Set it up the same way as dev, from `envs/prod` with its own `backend.hcl` and
`terraform.tfvars` (see `terraform.tfvars.example`). To tear it down, first set
`deletion_protection = false` in `envs/prod/main.tf` and apply, then destroy.
S3 refuses to delete a bucket that still holds access logs: if a destroy, or an
apply with `enable_access_logs = false`, stops there, empty it and run it again.
There is still one NAT gateway, not one per AZ: an AZ outage cuts outbound
traffic, not inbound service. The plan-on-PR job covers dev only.

---

## Alarms and autoscaling

Four alarms notify one SNS topic (`alarm_topic_arn`), on the way into alarm and
back to OK:

| Alarm | Fires when |
|---|---|
| `…-unhealthy-targets` | a target fails its health check for 2 minutes |
| `…-5xx-rate` | more than 5% of requests are 5xx over 5 minutes |
| `…-cpu-high` | average task CPU above 85% for 15 minutes |
| `…-memory-high` | average task memory above 85% of its limit for 15 minutes |

Set `alarm_email` to subscribe an address (AWS sends a confirmation link; nothing
arrives until it is clicked). Without it the topic still exists for you to
subscribe chat or paging endpoints. The topic is not KMS-encrypted on purpose:
CloudWatch cannot publish to a topic encrypted with the AWS-managed SNS key.

**Autoscaling** is off in dev and on in prod (`min` = `desired_count`, `max` =
`max_task_count`, default 6). It is target tracking on average CPU (60%); a
`requests_per_target` setting in the service module adds ALB requests per task.
Scale-out cooldown is 1 minute, scale-in 5. Hosts follow tasks through the
capacity provider, **but only up to the ASG's `max_size`** (4 in prod, 2 tasks
per `t3.small`); past that, tasks sit pending and `cpu-high`
is what tells you.

---

## Database and cache

Both are off by default (they cost money) and switched on per environment:

```hcl
enable_postgres = true   # RDS PostgreSQL 16, db.t4g.micro, 20 GiB gp3
enable_redis    = true   # ElastiCache Redis 7.1, cache.t4g.micro
```

They sit in the private subnets and their security groups accept connections
only from the service's task security group. The service module's new
`secrets` input injects credentials at task start:

| Variable in the container | From |
|---|---|
| `DB_HOST`, `DB_PORT`, `DB_NAME` | plain environment |
| `DB_USER`, `DB_PASSWORD` | Secrets Manager (key of the secret RDS manages) |
| `REDIS_HOST`, `REDIS_PORT` | plain environment |
| `REDIS_AUTH_TOKEN` | Secrets Manager (`rediss://`, TLS required) |

The execution role is granted `GetSecretValue` on exactly those secrets
(`ssm:GetParameters` for Parameter Store ARNs) and nothing wider.

- **Postgres password never touches Terraform.** `manage_master_user_password`
  makes RDS create and own the secret, so it is not in state or in a plan.
- **The Redis token is in state.** ElastiCache cannot generate its own AUTH
  token, so the module uses `random_password`. The state bucket is encrypted
  and access-controlled; the Secrets Manager copy is what applications read.
- **Dev vs prod.** Dev: single AZ, one day of backups, no final snapshot, one
  Redis node. Prod: Multi-AZ, deletion protection, 14 days of backups, two Redis
  nodes with automatic failover. Turning on a prod database roughly doubles its
  instance cost for the standby.
- **Not done.** No password rotation schedule, no custom KMS key (the AWS-managed
  keys are used), no read replicas, no connection pooling (RDS Proxy).

---

## HTTPS

Optional, off by default. Set one of these in `envs/dev/terraform.tfvars`:

| You have | Set | What you get |
|---|---|---|
| A Route 53 hosted zone | `domain_name`, `route53_zone_id` | ACM certificate, its DNS validation, the HTTPS listener and an alias record |
| A certificate already | `certificate_arn` (and `domain_name` for the `url` output) | The HTTPS listener with that certificate; DNS is yours |

Either way the load balancer opens 443, serves TLS 1.3 with a 1.2 fallback
(`ELBSecurityPolicy-TLS13-1-2-2021-06`) and port 80 answers with a permanent
redirect to 443. `domain_name` on its own fails the plan, because ACM cannot
validate a certificate without somewhere to put the DNS record. The certificate
must be in the same region as the load balancer.

---

## Layout

```
bootstrap/            S3 state bucket, DynamoDB lock table, GitHub OIDC roles
                      (plan, and one deploy role per environment).
                      Local state — it creates the bucket everything else uses.
modules/
  network/            VPC, subnets across 2 AZs, IGW, optional NAT, optional
                      flow logs, and an emptied default security group.
  ecs-cluster/        ECS cluster, launch template, ASG, capacity provider,
                      instance role. AMI resolved from SSM, not hardcoded.
  service/            ALB, target group, listener, ECR repository with a
                      lifecycle policy, log group, both IAM roles, task
                      definition, service, four CloudWatch alarms, the SNS topic
                      they notify, and optional task autoscaling.
  rds-postgres/       Optional. RDS PostgreSQL in the private subnets, encrypted,
                      reachable only from the service's tasks; RDS keeps the
                      master password in Secrets Manager.
  elasticache-redis/  Optional. Redis replication group with TLS and an AUTH
                      token, reachable only from the service's tasks; the
                      token is stored in Secrets Manager.
examples/
  minimal/            Network, cluster and service with defaults: plain HTTP,
                      no NAT, no database. Start here to copy a working shape.
  complete/           HTTPS on your domain, NAT, Postgres, Redis, autoscaling
                      and alarm email. Roughly envs/prod; check Cost first.
envs/dev/             Wires the three modules together and sets the container's
                      NODE_ENV and PORT. Cheap: no NAT, one host, plain HTTP
                      unless you give it a domain.
envs/prod/            The same modules with production settings: see below.
```

---

## CI

`.github/workflows/terraform.yml` runs on every push to `main` and on every pull
request, whatever its base branch (so stacked PRs are checked too).

- **fmt, validate, lint** — `terraform fmt -check -recursive` and
  `terraform validate` with `-backend=false`, so validation needs no AWS
  credentials at all. Runs against `bootstrap`, `envs/dev`, `envs/prod`, each
  module and each example separately, because a module that is only ever validated through its caller
  stops being independently valid without anyone noticing. `terraform test`
  runs the `tests/` of `bootstrap`, every module and every environment against a
  mocked AWS provider (no credentials, no resources). `tflint` runs recursively over the same tree.
- **Trivy config scan** — HIGH and CRITICAL misconfiguration check on the HCL,
  with `--exit-code 0` so it reports rather than blocks. Results are uploaded as
  SARIF so findings land in the Security tab rather than scrolling past in a log.
- **deploy script test** — `.github/scripts/test-render-task-definition.sh`
  checks how a task definition is rewritten for a new image, against a recorded
  `describe-task-definition` response. Needs only bash and jq.
- **Checkov** — policy checks on the HCL (`.checkov.yaml`, checkov 3.4.15,
  offline: no Bridgecrew/Prisma account or key). Unlike Trivy this **blocks**.
  Of 32 findings on first run none were hidden: each is skipped in
  `.checkov.yaml` with a reason (optional in dev and on in prod, costs money,
  customer-managed KMS keys, or not applicable). A new finding therefore fails
  the PR until it is fixed or skipped with a reason. The skips are global by
  check ID, so they also hide a future resource that should have met the check;
  review that file when adding resources.
- **plan on pull requests** — runs after `static` passes, assumes the OIDC role,
  plans `envs/dev`, and posts the output as a PR comment. Skips cleanly when
  `AWS_ROLE_ARN` or `TF_STATE_BUCKET` is not set, so a fork does not fail on a
  credential it was never going to have.

Repository variables it reads: `AWS_ROLE_ARN`, `AWS_REGION`, `TF_STATE_BUCKET`,
`TF_LOCK_TABLE` — the values of `bootstrap`'s `ci_role_arn`, `region`,
`state_bucket` and `lock_table` outputs. No secrets.

---

## Deploying the application

`.github/workflows/deploy.yml` ships a new image. It never runs Terraform.

1. On a push to `main` that touches `app/` (or by hand, with a different
   `context`), it builds `app/Dockerfile` and saves the image. No Dockerfile, no
   job: it skips with a notice.
2. **dev** pushes the image to ECR tagged with the commit SHA, run ID and attempt,
   registers a new task definition revision with that image's digest
   (`repo@sha256:…`, everything else copied from the current one, by
   `.github/scripts/render-task-definition.sh`), updates the service and waits
   for it to settle. The service's circuit breaker rolls a
   failing deployment back, and the job fails.
3. **prod** does the same with the *same image bytes*, but only after a reviewer
   approves the `prod` environment.

Terraform and CI never fight over the image: the service ignores changes to
`task_definition`, so `apply` does not revert a deploy.

One-time setup, by a person (the workflow cannot do this for you):

- Apply `bootstrap` with `github_repository` set. It now also creates
  `ecs-platform-deploy-dev` and `-prod`. Each trusts exactly one GitHub
  environment (`repo:<owner>/<repo>:environment:<name>`, no wildcard) and can
  push to that environment's ECR repository, register task definitions, update
  that environment's service and pass its two task roles to ECS. It cannot
  change infrastructure. See `terraform output deploy_role_arns`.
- Create the GitHub environments `dev` and `prod`; on `prod`, add **required
  reviewers**. That is the manual approval, and it is also what gates the AWS
  credential, because the prod role only trusts jobs that declare that
  environment.
- In each environment set the variables `AWS_ROLE_ARN` (that environment's
  deploy role), `AWS_REGION`, and optionally `PROJECT` (default `ecs-platform`).
- Apply `envs/dev` (and `envs/prod`) once so the repository, cluster and service
  exist.

If you keep the application in another repository, copy the workflow and the
composite action there and set `github_repository` in `bootstrap` to that
repository; the role's trust is per repository.

---

## What this deliberately does not do

Worth saying, since the gap between what a repository claims and what it contains
is the thing that makes the rest of it hard to trust:

- **No HTTPS until you give it a name.** With no `domain_name` or
  `certificate_arn` the listener is HTTP on port 80, because TLS needs a real
  hostname and none should be invented in a public example. See
  [HTTPS](#https) to turn it on.
- **No multi-account structure.** One account, one environment directory. A real
  org separates dev and prod into accounts and assumes across.
- **No remote-state consumers.** A second environment would copy `envs/dev`; at
  more than two, this wants a proper layered structure or Terragrunt.
- **No scheduled or step scaling.** Autoscaling is target tracking on CPU and
  optionally request count. No schedules, no scale-to-zero, and no alarm that
  tasks are stuck pending for lack of host capacity.
- **No infrastructure pipeline.** CI validates and plans; it never applies. The
  deploy workflow only swaps the image (see
  [Deploying the application](#deploying-the-application)). It has not been run
  against a real account.

---

## License

MIT.
