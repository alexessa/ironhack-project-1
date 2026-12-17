# Project 1: Day 1

## How everything communicates 

How each app finfds the services that it depends on
| Service | Language | Needs | Host variable | Default host | Port |
|---|---|---|---|---|---|
| vote | Python | Redis | REDIS_HOST | redis | 80 |
| worker | .NET | Redis and PostgreSQL | REDIS_HOST, DB_HOST | redis, db | none |
| result | Node.js | PostgreSQL | PG_HOST | db | 8080 |

This would be the DB name and password of the current 
| Service | User variable | Password variable | Default |
|---|---|---|---|
| worker | DB_USERNAME | DB_PASSWORD | postgres / postgres |
| result | PG_USER | PG_PASSWORD | postgres / postgres |

## Choices taken

The choice taken between the ```/etc/hosts``` vs ```systemd Environment=``` would be the systemd choice since each service gets to keep its own settings in its unit file and it makes it easier for me to see this in git.

## Firewall rules (one security group per server, rules point at security groups)

- web-server: ports 80 and 8080 from anywhere, port 22 from my IP only (/32).
- data-server: ports 6379 and 5432 only from the web and worker security groups, port 22 only from the web security group (the jump host).
- worker-server: no inbound traffic, except port 22 from the web security group (the jump host).

## Instance sizes

- web-server: t3.micro. vote and result are two small web apps. If it swaps, I resize it.
- data-server: t3.micro. Redis and PostgreSQL are light for a demo with a few votes.
- worker-server: t3.small (or t3.medium if the .NET build runs out of memory). It is the hungriest step of the project.

## Application for Terraform

### SSH key pair with Terraform
- I created the key pair in `keypair.tf` with three resources: `tls_private_key` (generates the key), `aws_key_pair` (uploads the public key to AWS as `votingapp-mark`) and `local_sensitive_file` (writes the private key to `votingapp.pem` in the root of the repository).
- The file path is `"${path.module}/../votingapp.pem"`. `path.module` is the `terraform/` folder, `..` goes one folder up to the repository root, so it works wherever I run Terraform from.
- The file permission is `0600` because SSH refuses a private key that other users can read.
- The `.pem` is created by `terraform apply`, not by `plan`. I checked with `ls -l ../votingapp.pem` and `git status` that it exists and is not tracked by git.
- All three servers will use this one key pair (`key_name = aws_key_pair.votingapp.key_name`).

### Security group for the web-server (`security.tf`)
- I created one security group, `votingapp-web`, in the VPC, and wrote each rule as its own resource (`aws_vpc_security_group_ingress_rule` and `aws_vpc_security_group_egress_rule`).
- Inbound rules: port 80 (vote) and port 8080 (result) from `0.0.0.0/0`, and port 22 (SSH) only from my IP (`var.my_ip_cidr`, a `/32`). SSH is never open to the world.
- Outbound rule: all traffic allowed, so the server can download packages.
- A security group is stateful, so the replies to allowed inbound traffic are allowed automatically. It only has allow rules, no deny rules.
- `my_ip_cidr` has no default, a validation block, and its value comes from `TF_VAR_my_ip_cidr`, so my IP is not written in any file in git. If my network changes and SSH times out, I update the variable and run `terraform apply` again.
- The data-server and worker-server groups come later. Their rules will point at other security groups (for example, the data-server allows 6379 and 5432 from the web and worker groups), not at CIDR blocks.

### part 1: web-server (`servers.tf`)
- I created the first server, `aws_instance.web`, tagged `Name = web-server`. The worker-server and data-server come later, when the private subnets and the NAT Gateway exist.
- The image is not hardcoded. A data source finds the newest Ubuntu 24.04 image (owner Canonical, `most_recent = true`), and the instance uses `data.aws_ami.ubuntu.id`. I use Ubuntu because the project uses the `ubuntu` user and `apt`, while Amazon Linux uses `ec2-user` and `dnf`.
- Instance type is `t3.micro`. vote and result are two small web apps, and I resize if it swaps.
- It sits in the public subnet, which gives it a public IP, and it uses the `votingapp-web` security group.
- `key_name` uses the key pair from `keypair.tf`, which all three servers will share.
- `http_tokens = "required"` makes IMDSv2 mandatory, so a request needs a session token and a simple SSRF cannot read the instance credentials, this is just to be secured on a minor end.
- `depends_on = [aws_route_table_association.public]` makes sure the route to the internet exists before the server boots.
- I added the output `web_public_ip`, and I connect with `ssh -i ../votingapp.pem ubuntu@$(terraform output -raw web_public_ip)`.
- If Canonical publishes a newer image, `terraform plan` may want to replace the server, because the `ami` changes, I have to note this so maybe I will put a lifecycle point in the aws_instance block (future considerations)

### t3.micro not supported in us-east-1e

**What went wrong:** `terraform apply` failed while creating the web-server with `Unsupported: Your requested instance type (t3.micro) is not supported in your requested Availability Zone (us-east-1e)`.

**Why:** I had not set an `availability_zone` on the public subnet, so AWS picked one for me (`us-east-1e`), and that zone does not offer `t3.micro`. Not every instance type exists in every zone.

**How I fixed it:** I added a data source for the available zones and set the zone on the subnet myself:

    data "aws_availability_zones" "available" { state = "available" }
    availability_zone = data.aws_availability_zones.available.names[0]

Changing the zone made Terraform replace the subnet and its route table association (`must be replaced`), which was fine because nothing important lived there yet. Then `terraform apply` worked.

**What I learned:** always choose the availability zone explicitly, and read the plan for `must be replaced` before applying. I will also put the private subnets in zones that support my instance types.

### SSH to the web-server timed out

**What went wrong:** `ssh -i ../votingapp.pem ubuntu@$(terraform output -raw web_public_ip)` failed with `Connection timed out`.

**Why:** The `web_ssh` rule in `security.tf` had my IP (`/32`) as the source, but it still had `from_port = 8080` and `to_port = 8080`. I had copied the `web_result` rule and changed only the CIDR, not the ports. SSH uses port 22, so the security group dropped the connection.

**How I found it:** I listed the real rules of the security group with the AWS CLI:

    aws ec2 describe-security-group-rules --filters Name=group-id,Values=<group id> \
      --query "SecurityGroupRules[].[IsEgress,FromPort,CidrIpv4]" --output table

The table showed port 8080 from my `/32` and no rule for port 22.

**How I fixed it:** I changed `from_port` and `to_port` of `web_ssh` to 22, ran `terraform plan` and `terraform apply`, and SSH worked.

**What I learned:** when I copy a resource, I check every value that must change, not only the one I am thinking about. A timeout means the traffic never arrived (firewall, route or IP), while "Permission denied" means it arrived but the key was wrong. When Terraform and AWS disagree with my idea, I check the real resource with the AWS CLI.

# Day 2: Project 1

## Choices made
## Stretch goal: for_each in Terraform

I used `for_each` for the private subnets (and I plan to use it for the servers later), so the stretch goal "use `for_each` over a map of servers instead of three copies of the same block" is started.

**What I did:** The private subnets are one resource block with `for_each = toset(local.azs)`. Terraform creates one subnet for each availability zone name, for example `aws_subnet.private["us-east-1a"]` and `aws_subnet.private["us-east-1b"]`. The address of each subnet comes from `cidrsubnet(aws_vpc.main.cidr_block, 8, 10 + index(local.azs, each.key))`, which gives a different `/24` per zone.

**Why I chose `for_each` and not `count`:**
- **Stable keys.** Each subnet is identified by its zone name. If I remove one zone, Terraform only removes that subnet. With `count` the subnets are numbered 0, 1, 2, so removing one shifts the others and Terraform wants to destroy and recreate subnets I did not touch.
- **Less copy and paste.** One block instead of one per zone, so fewer mistakes (yesterday I copied a rule and forgot to change the port).
- **Easy to read in the plan and state.** The names show the zone, so I can see which subnet changes.
- **Easy to grow.** Adding a third zone means changing one number in `local.azs`, not writing another block.
- **Other resources can follow it.** A route table association can use `for_each = aws_subnet.private`, so every new subnet gets its association automatically.

**Trade-off:** `for_each` needs a map or a set of strings, so I use `toset(...)`, and the keys must be known at plan time. It is slightly harder to read at first than `count`. For a single optional resource (like the NAT Gateway) I still use `count = var.enable_nat ? 1 : 0`, which is the simpler choice there.

## Security groups for the data-server and worker-server (`security.tf`)

- I created two security groups, `votingapp-data` and `votingapp-worker`, and wrote each rule as its own resource.
- data-server: ports 6379 (Redis) and 5432 (PostgreSQL) from the web and worker groups, port 22 only from the web group (the jump host), all outbound.
- worker-server: no inbound except port 22 from the web group, all outbound. Nothing calls the worker, so it needs no open ports.
- Outbound is open on both private servers so they can reach the internet through the NAT Gateway (for example `apt-get update`).

### Why I use `referenced_security_group_id`

`referenced_security_group_id` is an argument of a security group rule. It points at another security group, and the rule means: allow this traffic from any server that has that security group attached. For example, the data group allows port 6379 from the web group.

Why I chose it instead of `cidr_ipv4` for traffic between my own servers:
- Private IPs change after every destroy and rebuild, so rules with IPs would break. Rules that refer to a group keep working.
- It says what I mean (only the web servers can reach Redis), which is easier to read and to explain.
- If I add another web server with the same group, it is allowed automatically.
- It is tighter than a CIDR like `10.0.0.0/16`, which would let every machine in the VPC in.
- The project requires it: rules point at other security groups, never at CIDR blocks.

I use `cidr_ipv4` only for the outside world: `0.0.0.0/0` for ports 80 and 8080 on the web-server, and my own `/32` for SSH to the web-server. One rule uses either `referenced_security_group_id` or `cidr_ipv4`, not both.

## Remote state in S3 with versioning and locking

**What I did:** I created the bucket `votingapp-tfstate-<handle>-<account id>` by hand with the AWS CLI, turned on versioning, blocked public access and tagged it. Then I added a `backend "s3"` block (in `providers.tf`) with `encrypt = true` and `use_lockfile = true`, and moved the local state with `terraform init -migrate-state`.

**Why remote state and not a local file:**
- The state is not tied to one laptop. Anyone in the group (or me on another machine) uses the same state, so there are not two different infrastructures.
- The state contains secrets (for example the private key), so it belongs in a private, encrypted bucket and never in git.
- It survives if my laptop breaks or the folder is deleted.

**Why versioning:** every `apply` writes a new version of the state object. If a bad apply or a mistake damages the state, I can restore an older version (as I did in the state lab) with `list-object-versions`, `get-object --version-id` and `put-object`.

**Why `use_lockfile = true`:** while Terraform runs, it writes a `terraform.tfstate.tflock` object next to the state. A second `apply` at the same time fails with "Error acquiring the state lock", so two runs cannot write the state together and corrupt it. It needs no DynamoDB table (Terraform 1.10 or newer).

**Notes:**
- The bucket is created by hand because Terraform cannot store its state in a bucket that it has not created yet, so `terraform destroy` does not delete it.
- A backend block cannot use variables, so the bucket name is written in directly.

### Redis answered DENIED (protected mode)

Redis listened on the private IP, but `redis-cli -h` from the web-server got `DENIED Redis is running in protected mode`. By default Redis accepts only loopback connections when it has no password. The apps have no Redis password variable and I may not change the code, so I set `protected-mode no` in `/etc/redis/redis.conf` and restarted it. It is safe here because the server has no public IP and the security group allows 6379 only from the web and worker groups.

## Database login decision

I kept the user `postgres` and the database `postgres` (both apps default to them), but I replaced the weak default password with a strong one set interactively with `\password postgres`, so it is not in shell history or in git. The password is stored in a file outside the repository, and it will reach the services through a systemd `EnvironmentFile` that only the service user can read. A dedicated user and database (for example `voting` and `votes`) would be better, because the apps would not use the superuser, so I will mention it as an improvement.

# Day 3: Project 1

## Services by hand (what worked)

Addresses come from `terraform output` and change after every rebuild (`data_private_ip`, `web_public_ip`).

### data-server (private subnet)

- Packages: `redis-server` and `postgresql`, after `sudo apt-get update`.
- Redis: in `/etc/redis/redis.conf` set `bind 127.0.0.1 private_ip` and `protected-mode no`, then `sudo systemctl restart redis-server`. Check with `ss -tlnp | grep 6379`.
- PostgreSQL: in `/etc/postgresql/16/main/postgresql.conf` set `listen_addresses = 'localhost,private_ip'`, and add `host all all vpc_cidr scram-sha-256` to `pg_hba.conf`, then `sudo systemctl restart postgresql`. Check with `ss -tlnp | grep 5432`.
- Password: set interactively with `\password postgres` in `sudo -u postgres psql`, stored in a file outside the repository, never in git.

### worker (worker-server, private subnet)

- Needs the .NET 10 SDK (`net10.0`): `sudo apt-get install -y dotnet-sdk-10.0`.
- Code: `git clone` of my public fork into `~/app`.
- Variables: `REDIS_HOST`, `DB_HOST`, `DB_USERNAME`, `DB_PASSWORD`. `DB_NAME` defaults to `postgres`.
- Run: `dotnet run -c Release` in `worker/`. Good output: `Connected to db`, then `Found redis`, with no "Waiting for redis".
- Build uses a lot of memory. If it gets killed, resize the instance to `t3.medium`.

### vote (web-server)

- Packages: `python3-venv python3-pip git`.
- Setup: `python3 -m venv venv`, then `venv/bin/pip install -r requirements.txt`.
- Variable: `REDIS_HOST` (and `REDIS_PORT`, default 6379).
- Run: `venv/bin/gunicorn app:app --bind 0.0.0.0:8000` for the test. `python app.py` fails because `PORT` arrives as text. Port 80 needs the capability `CAP_NET_BIND_SERVICE` in the systemd unit, not root.

### result (web-server)

- Packages: `nodejs npm` (Node 18 from Ubuntu is enough for Express 5), then `npm install --omit=dev` in `result/`.
- Variables: `PG_HOST`, `PG_USER`, `PG_PASSWORD`. `PG_PORT` and `PG_DATABASE` use their defaults (5432 and `postgres`).
- Default port is 4000, so run with `PORT=8080 node server.js`. 8080 needs no trick because it is above 1024.

### Test

- A vote cast with `curl -s -X POST -d "vote=a" localhost:8000/` shows on the result page `http://web_ip:8080` within a second or two.
- Database check on the data-server: `sudo -u postgres psql -c "SELECT vote, count(*) FROM votes GROUP BY vote;"`.

### Mistakes and fixes

- Redis answered `DENIED` (protected mode): set `protected-mode no`, safe because the server is private and the security group allows only the web and worker groups.
- The worker waited for Redis forever: after a rebuild the data-server had a new private IP and I still used the old one.
- result did not load on 8080: its default port is 4000, so `PORT=8080` is needed.

# Day 4: Project 1

## worker as a systemd service

- I published the worker as a release build into `/opt/worker` (`dotnet publish -c Release`, then copied), so the service does not compile on every start. It runs as `ExecStart=/usr/bin/dotnet /opt/worker/Worker.dll`.
- It runs as its own system user `worker` (`useradd --system --no-create-home --shell /usr/sbin/nologin`), not as root.
- The unit file `systemd/worker.service` in git has the placeholder `DATA_PRIVATE_IP` for the hosts. The real address is put in when the unit is installed, taken from `terraform output`, so no address or password is stored in git.
- Settings: `Environment=` sets `REDIS_HOST`, `DB_HOST` and `DB_USERNAME`. The password `DB_PASSWORD` is in `/etc/votingapp/worker.env` with mode 600, owned by root, and loaded with `EnvironmentFile=`. systemd reads that file as root before it starts the service as `worker`, so other users cannot read the password.
- `Restart=on-failure` restarts it if it crashes, and `WantedBy=multi-user.target` makes `systemctl enable` start it at boot.
- Good output in `journalctl -u worker`: `Connecting to db: host=10.180.10.5 user=postgres database=postgres`, `Found redis at 10.180.10.5`, `Connecting to redis` and `Connected to db`, with no "Waiting for redis".

### Mistake and fix

The journal kept saying `Waiting for redis`. The unit file still had the placeholder text `NEW_DATA_IP` in `REDIS_HOST` and `DB_HOST`, because I copied the command with the stand-in instead of the real address, so the host name did not exist. I replaced it with the real data-server IP from `terraform output -raw data_private_ip` using `sed`, ran `daemon-reload` and `restart`, and the worker connected. `deploy.sh` must do this replacement itself so nobody types it by hand.

## result as a systemd service (web-server)

- I copied the app with its packages into `/opt/result` (`npm install --omit=dev` in the clone, then `cp -r`). It runs as `ExecStart=/usr/bin/node /opt/result/server.js` under its own system user `result` (`useradd --system --no-create-home --shell /usr/sbin/nologin`), not as root.
- `systemd/result.service` in git has the placeholder `DATA_PRIVATE_IP`. The real address is put in with `sed` when I install the unit, taken from `terraform output -raw data_private_ip`, and I check it with `grep` before `daemon-reload`.
- Settings: `Environment=` sets `PORT=8080`, `PG_HOST` and `PG_USER`. The password `PG_PASSWORD` is in `/etc/votingapp/result.env` with mode 600, owned by root, and loaded with `EnvironmentFile=`, so it is not in git and other users cannot read it. `PG_PORT` and `PG_DATABASE` use their defaults (5432 and `postgres`).
- `PORT=8080` is needed because result's default port is 4000. 8080 needs no trick because ports above 1024 are open to normal users.
- `Restart=on-failure` restarts it after a crash, and `systemctl enable --now result` makes it start at boot.
- Good output in `journalctl -u result`: `Connecting to db: host=10.180.10.5 port=5432 user=postgres database=postgres`, `App running on port 8080` and `Connected to db`. The page works at `http://web_ip:8080`.

## vote as a systemd service on port 80

- The code and its virtual environment are in `/opt/vote` (created by root, so the service user cannot change its own code). It runs as the system user `vote` with `/opt/vote/venv/bin/gunicorn app:app --bind 0.0.0.0:80`.
- Port 80 is below 1024, so a normal user cannot use it. I did not run it as root. The unit has `AmbientCapabilities=CAP_NET_BIND_SERVICE` and `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`, which give the process only that one permission.
- `REDIS_HOST` is set in the unit (placeholder `DATA_PRIVATE_IP` in git, real address from `terraform output` at install). Vote has no database password, so it needs no `EnvironmentFile`.
- `curl -s -o /dev/null -w "%{http_code}\n" localhost:80` returned `200`.
- Gunicorn logged `Control server error: Permission denied: '/home/vote'` because the user has no home folder. It does not affect the app, and I fix it by disabling or moving the control socket.
- I fixed the gunicorn control socket error by adding --no-control-socket to ExecStart, because the user has no home folder and I do not use the control interface.

## Step: reboot test

I rebooted each server with `sudo reboot` and checked that its services came back by themselves, without me starting anything. A normal reboot keeps the IP addresses, so `ssh_config` stayed valid.

- worker-server: `systemctl is-enabled worker` says `enabled`, `systemctl is-active worker` says `active`, and `journalctl -u worker -b` shows `Connected to db` (`-b` shows only the logs since this boot).
- web-server: `systemctl is-active vote result` says `active` for both. The vote page on port 80 and the result page on port 8080 load again in the browser.
- data-server: `systemctl is-active redis-server postgresql` says `active` for both, and `ss -tlnp | grep -E "6379|5432"` shows them still listening on the private IP. The settings are in the config files, so they survive a reboot, and apt enables both services when it installs them.
- Full trip: after the reboots I cast a vote on the vote page and the result page counted it.

Why it works: the worker, vote and result units have `WantedBy=multi-user.target` and `systemctl enable` was run, so systemd starts them at boot. `Restart=on-failure` also brings a service back if it crashes, for example when the database was not ready yet.

Commands I used: `sudo reboot`, `systemctl is-enabled NAME`, `systemctl is-active NAME`, `journalctl -u NAME -b -n 10 --no-pager`, `ss -tlnp`.

## Step: deploy.sh

- `deploy.sh` deploys the whole app from the repository root after `terraform apply`. I run it with `read -rs DB_PASSWORD && export DB_PASSWORD`, then `./deploy.sh`.
- It uses strict mode (`set -euo pipefail`) and an `ERR` trap that prints the failing line. All addresses come from `terraform output` (`web_public_ip`, `worker_private_ip`, `data_private_ip`, `vpc_cidr`), and it regenerates `ssh_config` and removes old host keys on every run.
- Order: data tier first, then the worker, then the web server, with a health check after each tier (`redis-cli ping`, `pg_isready`, `systemctl is-active` and `Connected to db` in the worker journal, `curl` on ports 80 and 8080). The last checks run from my laptop, so they also prove the firewall. Any failing check ends in a non-zero exit.
- It is idempotent: `apt-get install -y`, `mkdir -p`, `id -u ... ||` before `useradd`, `sed` that sets the same value again, `grep -qxF ... ||` before appending the `pg_hba.conf` line, `enable` and `restart`. Running it twice breaks nothing.
- Every server gets the same code: `vote/`, `worker/` and `result/` are packed with `tar` and sent through the jump host to `/opt/src`.
- The password goes through stdin into root-only files (`/etc/votingapp/*.env`, mode 600) and into PostgreSQL with `ALTER USER`. It is never in git, in a command line or in a process list.
- Proof: `terraform destroy`, then `terraform apply`, then `./deploy.sh`, and the app worked without touching a server by hand.