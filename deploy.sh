#!/usr/bin/env bash
# deploy.sh: deploys the voting app on the three servers. Run it from the root of the repository after terraform apply.
#
# What a good deploy script does:
#   - strict mode (set -euo pipefail)
#   - the addresses come from `terraform output`, never typed by hand
#   - the order is: the data machine first, then the worker, then the web machine
#   - a health check after each tier, and a non-zero exit if anything fails
#   - idempotent: running it twice breaks nothing
#
# The application's code is in this repository (vote/, worker/, result/), and every server must run the same code.
set -euo pipefail
cd "$(dirname "$0")"

#   read -rs DB_PASSWORD && export DB_PASSWORD
trap 'echo "deploy.sh failed near line $LINENO" >&2' ERR

: "${DB_PASSWORD:?Set it first: read -rs DB_PASSWORD && export DB_PASSWORD}"
case "$DB_PASSWORD" in *\'*) echo "DB_PASSWORD must not contain a single quote" >&2; exit 1 ;; esac

log() { echo "==> $*"; }
tf() { terraform -chdir=terraform output -raw "$1"; }

# --- addresses come from terraform output, never typed by hand ---
WEB_IP=$(tf web_public_ip)
WORKER_IP=$(tf worker_private_ip)
DATA_IP=$(tf data_private_ip)
VPC_CIDR=$(tf vpc_cidr)
REPO=$(pwd)

# --- ssh_config and known hosts for these servers ---
cat > ssh_config <<EOF
Host votingapp-*
    User ubuntu
    IdentityFile $REPO/votingapp.pem
    IdentitiesOnly yes
    UserKnownHostsFile $REPO/.known_hosts
    StrictHostKeyChecking accept-new
    ServerAliveInterval 30
    ServerAliveCountMax 4

Host votingapp-web
    HostName $WEB_IP

Host votingapp-worker
    HostName $WORKER_IP
    ProxyJump votingapp-web

Host votingapp-data
    HostName $DATA_IP
    ProxyJump votingapp-web
EOF
touch .known_hosts
for ip in "$WEB_IP" "$WORKER_IP" "$DATA_IP"; do
  ssh-keygen -R "$ip" -f .known_hosts >/dev/null 2>&1 || true   # a rebuilt server has a new host key
done

run() { local host=$1; shift; ssh -F ssh_config -o BatchMode=yes -o ConnectTimeout=10 "votingapp-$host" "$@"; }

retry() { # retry TIMES SECONDS DESCRIPTION COMMAND...
  local n=$1 s=$2 desc=$3 i; shift 3
  for ((i = 1; i <= n; i++)); do
    if "$@"; then return 0; fi
    sleep "$s"
  done
  echo "FAILED: $desc" >&2
  return 1
}

# the same code goes to every server (from this working copy, without build output)
send_code() {
  tar --exclude='*/node_modules' --exclude='*/venv' --exclude='worker/bin' --exclude='worker/obj' \
      -czf - vote worker result | run "$1" 'sudo mkdir -p /opt/src && sudo tar -xzf - -C /opt/src'
}

# --- wait until all three servers accept SSH and have finished their first boot ---
for h in web worker data; do
  retry 40 5 "ssh to $h" run "$h" true
  run "$h" 'cloud-init status --wait >/dev/null 2>&1 || true'
done

# ===================== 1. data tier =====================
log "data tier ($DATA_IP)"
run data bash -s -- "$DATA_IP" "$VPC_CIDR" <<'REMOTE'
set -euo pipefail
DATA_IP=$1; VPC_CIDR=$2
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq redis-server postgresql
sudo sed -i "s/^bind .*/bind 127.0.0.1 $DATA_IP/" /etc/redis/redis.conf
sudo sed -i 's/^protected-mode .*/protected-mode no/' /etc/redis/redis.conf
sudo systemctl restart redis-server
PGDIR=/etc/postgresql/16/main
sudo sed -i "s/^#\?listen_addresses.*/listen_addresses = 'localhost,$DATA_IP'/" "$PGDIR/postgresql.conf"
LINE="host all all $VPC_CIDR scram-sha-256"
sudo grep -qxF "$LINE" "$PGDIR/pg_hba.conf" || echo "$LINE" | sudo tee -a "$PGDIR/pg_hba.conf" >/dev/null
sudo systemctl restart postgresql
REMOTE

# the password travels through stdin, so it is never in a command line, a file in git or a process list
printf "ALTER USER postgres WITH PASSWORD '%s';\n" "$DB_PASSWORD" \
  | run data 'sudo -u postgres psql -v ON_ERROR_STOP=1 -q'

retry 12 5 "redis answers on the private IP" run data "redis-cli -h $DATA_IP ping | grep -q PONG"
retry 12 5 "postgres accepts connections" run data "pg_isready -q -h $DATA_IP"
log "data tier healthy"

# ===================== 2. worker =====================
log "worker ($WORKER_IP)"
send_code worker
run worker bash -s <<'REMOTE'
set -euo pipefail
export DOTNET_CLI_TELEMETRY_OPTOUT=1
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dotnet-sdk-10.0
id -u worker >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin worker
sudo mkdir -p /etc/votingapp /opt/worker
cd /opt/src/worker
sudo dotnet publish -c Release -o /opt/worker >/dev/null
REMOTE

printf 'DB_PASSWORD=%s\n' "$DB_PASSWORD" \
  | run worker 'sudo tee /etc/votingapp/worker.env >/dev/null && sudo chmod 600 /etc/votingapp/worker.env'
sed "s/DATA_PRIVATE_IP/$DATA_IP/g" systemd/worker.service \
  | run worker 'sudo tee /etc/systemd/system/worker.service >/dev/null'
run worker 'sudo systemctl daemon-reload && sudo systemctl enable worker >/dev/null 2>&1 && sudo systemctl restart worker'

retry 12 5 "worker is active" run worker 'systemctl is-active --quiet worker'
retry 12 5 "worker connected to the database" run worker "journalctl -u worker -n 50 --no-pager | grep -q 'Connected to db'"
log "worker healthy"

# ===================== 3. web (vote and result) =====================
log "web ($WEB_IP)"
send_code web
run web bash -s <<'REMOTE'
set -euo pipefail
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-venv python3-pip nodejs npm
for u in vote result; do
  id -u "$u" >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin "$u"
done
sudo mkdir -p /etc/votingapp /opt/vote /opt/result
sudo cp -r /opt/src/vote/. /opt/vote/
sudo cp -r /opt/src/result/. /opt/result/
[ -d /opt/vote/venv ] || sudo python3 -m venv /opt/vote/venv
sudo /opt/vote/venv/bin/pip install -q -r /opt/vote/requirements.txt
cd /opt/result && sudo npm install --omit=dev --silent
REMOTE

printf 'PG_PASSWORD=%s\n' "$DB_PASSWORD" \
  | run web 'sudo tee /etc/votingapp/result.env >/dev/null && sudo chmod 600 /etc/votingapp/result.env'
for svc in vote result; do
  sed "s/DATA_PRIVATE_IP/$DATA_IP/g" "systemd/$svc.service" \
    | run web "sudo tee /etc/systemd/system/$svc.service >/dev/null"
done
run web 'sudo systemctl daemon-reload && sudo systemctl enable vote result >/dev/null 2>&1 && sudo systemctl restart vote result'

retry 12 5 "vote answers on port 80" run web 'curl -fsS -o /dev/null localhost:80'
retry 12 5 "result answers on port 8080" run web 'curl -fsS -o /dev/null localhost:8080'

# the last check comes from the outside, so it also proves the firewall
retry 6 5 "vote is reachable from the internet" curl -fsS -o /dev/null --max-time 5 "http://$WEB_IP"
retry 6 5 "result is reachable from the internet" curl -fsS -o /dev/null --max-time 5 "http://$WEB_IP:8080"

log "DEPLOYED. vote: http://$WEB_IP   result: http://$WEB_IP:8080"
