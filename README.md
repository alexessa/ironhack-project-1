# Project 1: the Voting App on three AWS servers

This is the repository of Project 1 of the Ironhack DevOps and Cloud Engineering bootcamp. **Fork it and work in your fork.** The brief, with everything you must build, is in the course.

## What is here

| Path | What it is |
|------|------------|
| `vote/`, `worker/`, `result/` | The application: five services in three languages (Redis and PostgreSQL are the other two). **You may not change this code.** You configure it from the outside |
| `terraform/` | Your infrastructure. `providers.tf` and `variables.tf` are given because the teardown proof relies on them. The other files are yours |
| `deploy.sh` | Your deployment script. It only has a few lines of advice |
| `systemd/` | Your unit files, one per service |
| `verify-teardown.sh` | After your `terraform destroy`, it proves nothing that bills is left in AWS |
| `.lab/handle.sh` | Prints your handle (your IAM user name in lowercase). Terraform and the teardown proof use it. **Do not delete it** |

## Your own README

# Voting App on Three Servers

The Example Voting App (vote, worker, result, Redis, PostgreSQL) running on three AWS servers.
The network and the servers are built with Terraform, every service runs under systemd, and one
script (`deploy.sh`) deploys everything. A vote travels across all three servers.

```
browser -> vote (80) -> Redis (6379) -> worker -> PostgreSQL (5432) -> result (8080) -> browser
```

## Team

- Name: Mark Jeremy Essa (worked alone)
- Handle: `YOUR_HANDLE` (from `.lab/handle.sh`, used in tags and in the names that exist once in the account)

## Architecture

![Voting app architecture](docs/architecture.png)

### The three servers

| Server | Runs | Subnet | Public IP | Size | Why this grouping |
|---|---|---|---|---|---|
| web-server | vote (port 80), result (port 8080) | public | yes | t3.micro | Two small web apps that face the internet. It is also the jump host, the only door into the private servers. |
| worker-server | worker (.NET 10) | private | no | t3.small | It only calls out and nobody calls it. Building .NET is the hungriest step of the project. |
| data-server | Redis, PostgreSQL | private | no | t3.micro | Both hold data and must stay private. They are light for this app. |

A service is not a server: one machine can run several services, and each machine gets the size it needs.

### Network

- One VPC with a public subnet and two private subnets in two availability zones (built with `for_each` over the zone names, one `/24` each, using `cidrsubnet()`).
- An Internet Gateway and a public route table (`0.0.0.0/0` to the gateway).
- A NAT Gateway in the public subnet, and a private route table (`0.0.0.0/0` to the NAT Gateway), so the private servers can install packages but cannot be reached from the internet.
- IMDSv2 is required on all three servers. One key pair (`votingapp-HANDLE`) is created by Terraform, and the private key is written to `votingapp.pem` (never committed).

### Firewall

One security group per server. The rules between the servers point at other security groups, never at CIDR blocks.

| Security group | Inbound |
|---|---|
| web | 80 and 8080 from anywhere, 22 from my IP only (a `/32`, kept in the variable `my_ip_cidr`) |
| data | 6379 and 5432 from the web and worker groups, 22 from the web group only |
| worker | nothing, except 22 from the web group |

Two layers must both allow a connection: the service and the firewall. Redis and PostgreSQL listen on the private address of the data-server (not only on `127.0.0.1`), and PostgreSQL also has its own access rule in `pg_hba.conf` for the VPC range.

### Services

Every service runs under systemd as its own non-root user with `Restart=on-failure`. The unit files are in `systemd/`.

| Service | Command | Settings |
|---|---|---|
| vote | gunicorn from a Python virtual environment in `/opt/vote` | `REDIS_HOST` |
| result | Node.js in `/opt/result` | `PORT=8080`, `PG_HOST`, `PG_USER`, `PG_PASSWORD` |
| worker | published .NET 10 build in `/opt/worker` | `REDIS_HOST`, `DB_HOST`, `DB_USERNAME`, `DB_PASSWORD` |

- The hosts are set with `Environment=` in each unit. The units in git contain the placeholder `DATA_PRIVATE_IP`, and `deploy.sh` puts in the real address from `terraform output`.
- The database password is in `/etc/votingapp/NAME.env` (mode 600, owned by root) and loaded with `EnvironmentFile=`. It is never in git.
- Port 80 is below 1024. The unit of vote has `AmbientCapabilities=CAP_NET_BIND_SERVICE` (and the same `CapabilityBoundingSet`), so the non-root user may bind it without running as root. Result uses 8080, which needs no trick because it is above 1024.

## Requirements

- An AWS account with a working login in the terminal: `aws sts get-caller-identity` prints your user.
- Terraform 1.10 or newer, `ssh`, `git`, `curl`, `tar`.
- Work in the Linux home (`~`), not in a folder shared with Windows or a Mac. SSH refuses a private key whose permissions it cannot control.

## 1. Provision (Terraform)

### One-time: the state bucket

The state lives in S3 with versioning and locking (`use_lockfile = true`, no DynamoDB table). The bucket is created by hand, because Terraform cannot store its state in a bucket it has not created yet. It is not managed by Terraform, so `terraform destroy` does not delete it.

```bash
export AWS_DEFAULT_REGION=us-east-1
HANDLE=$(bash .lab/handle.sh)
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=votingapp-tfstate-$HANDLE-$ACCOUNT

aws s3api create-bucket --bucket $BUCKET
aws s3api put-bucket-versioning --bucket $BUCKET --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket $BUCKET \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

The bucket name is written in the `backend "s3"` block in `terraform/providers.tf` (a backend block cannot use variables). Replace it there with your own name.

### Build the network and the servers

```bash
export AWS_DEFAULT_REGION=us-east-1
export TF_VAR_my_ip_cidr="$(curl -s https://checkip.amazonaws.com)/32"
cd terraform
terraform init
terraform plan
terraform apply
cd ..
```

If your network changes (new Wi-Fi, a cafe, your phone), SSH times out. Run the `export` line again and `terraform apply`.

## 2. Deploy

From the root of the repository, after `terraform apply`:

```bash
read -rs DB_PASSWORD && export DB_PASSWORD
./deploy.sh
```

`deploy.sh` uses strict mode, takes all addresses from `terraform output`, and goes in this order: data-server, worker-server, web-server. After each tier it runs a health check, and it exits with a non-zero code if anything fails. It is idempotent: running it twice breaks nothing. Every server gets the same code (`vote/`, `worker/`, `result/` from this repository).

The password must not contain a single quote. It is sent over SSH through stdin into root-only files and into PostgreSQL, so it never appears in a command line, a process list or git.

## 3. Reach the private servers

`deploy.sh` writes `ssh_config` (it is in `.gitignore`, because it holds addresses and a local path). It uses `ProxyJump` through the web-server and its own `.known_hosts`, so your personal SSH setup stays untouched.

```bash
ssh -F ssh_config votingapp-web
ssh -F ssh_config votingapp-worker
ssh -F ssh_config votingapp-data
```

After a destroy and rebuild the addresses and host keys change. `deploy.sh` regenerates the file and removes the old host keys.

## 4. Check that it works

```bash
terraform -chdir=terraform output web_public_ip
```

- Vote: `http://WEB_PUBLIC_IP`
- Result: `http://WEB_PUBLIC_IP:8080`

Vote a few times and watch the numbers change on the result page. On the data-server:

```bash
sudo -u postgres psql -c "SELECT vote, count(*) FROM votes GROUP BY vote;"
```

Reboot test: `sudo reboot` on each server. After about a minute `systemctl is-active NAME` says `active` again for every service, without anyone starting it, and the whole trip still works.

## 5. Tear down

```bash
cd terraform
terraform destroy
cd ..
./verify-teardown.sh
```

The proof ends with `TEARDOWN VERIFIED`. The NAT Gateway and the three servers cost about ten cents an hour, so destroy the stack every evening. The state bucket is not removed by `terraform destroy`.

## Decisions

- **Three servers, not four.** Redis and PostgreSQL share the data-server, which keeps the project smaller, cheaper and simpler to deploy and secure. In production I would separate them, because Redis needs memory and PostgreSQL needs disk, and a failure of one would not touch the other.
- **systemd `Environment=` instead of `/etc/hosts`.** Each service keeps its own settings next to it, they are easy to see in git, and they are easy to explain. `/etc/hosts` would hide where a name points.
- **Instance sizes.** The worker is the biggest, because the .NET build is the hungriest step and the smallest types run out of memory.
- **Redis protected mode is off.** The apps have no Redis password variable and the code must not change. It is safe here because the server has no public IP and the security group allows port 6379 only from the web and worker groups.
- **Database login.** The apps use the user `postgres` and the database `postgres`, but with a strong password that is set interactively and never stored in git. A dedicated user and database would be better, because the apps would not use the superuser.
- **`for_each` over `count` for the subnets.** Every subnet has its zone name as its key, so removing a zone changes only that subnet instead of renumbering all of them.
- **Remote state in S3 with versioning and a lock file.** The state is not tied to one laptop, an old version can be restored after a bad apply, and two runs cannot write it at the same time.

## What went wrong, and how I fixed it

- SSH to the web-server timed out: a copied security group rule still had port 8080 instead of 22.
- The instance could not be created: `t3.micro` is not offered in `us-east-1e`, so I set the availability zone on the subnet.
- `Unable to locate package` on a fresh server: the package lists were empty, so every install is now preceded by `apt-get update`.
- Redis answered `DENIED`: protected mode (see above).
- The worker waited for Redis forever: after a rebuild the data-server had a new private IP and the old one was still configured. Now the address always comes from `terraform output`.
- Result did not load on 8080: its default port is 4000, so `PORT=8080` is set in the unit.
- Gunicorn logged a permission error for a control socket in a home folder that the service user does not have: `--no-control-socket`.

## Repository layout

```
terraform/        providers.tf (provider, tags, S3 backend), variables.tf, network.tf,
                  security.tf, keypair.tf, servers.tf, outputs.tf
systemd/          one unit file per service (vote, result, worker)
deploy.sh         deploys the three tiers, with health checks
vote/ worker/ result/   the application (unchanged)
docs/             diagram
verify-teardown.sh      proves that nothing that bills is left
notes.md          what went wrong and how I fixed it
```
