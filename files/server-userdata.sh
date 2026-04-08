#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/userdata.log) 2>&1

PRIVATE_IP=$(hostname -I | awk '{print $1}')

# --------------------------------------------------------------------------
# Install packages
# --------------------------------------------------------------------------
apt-get update -y
apt-get install -y unzip jq curl gnupg lsb-release

# Docker
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io

systemctl enable docker
systemctl start docker

# --------------------------------------------------------------------------
# Install HashiCorp tools
# --------------------------------------------------------------------------
cd /tmp

# Nomad
curl -fsSL -o nomad.zip "https://releases.hashicorp.com/nomad/${nomad_version}/nomad_${nomad_version}_linux_amd64.zip"
unzip -o nomad.zip -d /usr/local/bin
rm nomad.zip

# Consul
curl -fsSL -o consul.zip "https://releases.hashicorp.com/consul/${consul_version}/consul_${consul_version}_linux_amd64.zip"
unzip -o consul.zip -d /usr/local/bin
rm consul.zip

# Vault
curl -fsSL -o vault.zip "https://releases.hashicorp.com/vault/${vault_version}/vault_${vault_version}_linux_amd64.zip"
unzip -o vault.zip -d /usr/local/bin
rm vault.zip

# --------------------------------------------------------------------------
# Create users and directories
# --------------------------------------------------------------------------
useradd -r -d /opt/nomad -s /usr/sbin/nologin nomad || true
useradd -r -d /opt/consul -s /usr/sbin/nologin consul || true
useradd -r -d /opt/vault -s /usr/sbin/nologin vault || true

mkdir -p /opt/{nomad,consul,vault}/{data,config}
mkdir -p /opt/vault/init

# --------------------------------------------------------------------------
# Consul config
# --------------------------------------------------------------------------
cat > /opt/consul/config/consul.hcl <<'CONSUL'
data_dir    = "/opt/consul/data"
bind_addr   = "PRIVATE_IP_PLACEHOLDER"
client_addr = "0.0.0.0"
log_level   = "INFO"

server           = true
bootstrap_expect = 1

ui_config {
  enabled = true
}

connect {
  enabled = true
}
CONSUL
sed -i "s/PRIVATE_IP_PLACEHOLDER/$PRIVATE_IP/" /opt/consul/config/consul.hcl

# --------------------------------------------------------------------------
# Vault config
# --------------------------------------------------------------------------
cat > /opt/vault/config/vault.hcl <<'VAULT'
ui            = true
disable_mlock = true

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

storage "file" {
  path = "/opt/vault/data"
}
VAULT

# --------------------------------------------------------------------------
# Nomad config
# --------------------------------------------------------------------------
cat > /opt/nomad/config/nomad.hcl <<NOMAD
data_dir  = "/opt/nomad/data"
bind_addr = "0.0.0.0"
log_level = "INFO"

addresses {
  http = "0.0.0.0"
  rpc  = "$PRIVATE_IP"
  serf = "$PRIVATE_IP"
}

advertise {
  http = "$PRIVATE_IP"
  rpc  = "$PRIVATE_IP"
  serf = "$PRIVATE_IP"
}

server {
  enabled          = true
  bootstrap_expect = ${server_count}
}

client {
  enabled = false
}

consul {
  address = "127.0.0.1:8500"
}

vault {
  enabled = true
  address = "http://127.0.0.1:8200"

  default_identity {
    aud = ["vault.io"]
    ttl = "1h"
  }
}
NOMAD

# --------------------------------------------------------------------------
# Systemd services
# --------------------------------------------------------------------------
cat > /etc/systemd/system/consul.service <<'SVC'
[Unit]
Description=Consul
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/consul agent -config-dir=/opt/consul/config
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
SVC

cat > /etc/systemd/system/vault.service <<'SVC'
[Unit]
Description=Vault
After=consul.service
Wants=consul.service

[Service]
ExecStart=/usr/local/bin/vault server -config=/opt/vault/config/vault.hcl
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=5
LimitNOFILE=65536
Environment=VAULT_ADDR=http://127.0.0.1:8200

[Install]
WantedBy=multi-user.target
SVC

cat > /etc/systemd/system/nomad.service <<'SVC'
[Unit]
Description=Nomad
After=consul.service vault.service
Wants=consul.service vault.service

[Service]
ExecStart=/usr/local/bin/nomad agent -config=/opt/nomad/config
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
SVC

systemctl daemon-reload
systemctl enable consul vault nomad
systemctl start consul
sleep 5
systemctl start vault
sleep 3
systemctl start nomad

# --------------------------------------------------------------------------
# Bootstrap Vault (wait for it to be ready)
# --------------------------------------------------------------------------
export VAULT_ADDR=http://127.0.0.1:8200

for i in $(seq 1 30); do
  if vault status -format=json 2>/dev/null | jq -e '.initialized' >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

INIT_FILE="/opt/vault/init/init.json"

if ! vault status -format=json 2>/dev/null | grep -q '"initialized":true'; then
  vault operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT_FILE"
  chmod 600 "$INIT_FILE"
fi

if vault status -format=json 2>/dev/null | grep -q '"sealed":true'; then
  UNSEAL_KEY=$(jq -r '.unseal_keys_b64[0]' "$INIT_FILE")
  vault operator unseal "$UNSEAL_KEY"
fi

export VAULT_TOKEN=$(jq -r '.root_token' "$INIT_FILE")

# Enable KV v2
vault secrets enable -version=2 -path=secret kv 2>/dev/null || true

# Write secrets
vault kv put secret/contextforge/db \
  postgres_password="$(openssl rand -base64 24)"

vault kv put secret/contextforge/jwt \
  jwt_secret_key="$(openssl rand -base64 32)"

vault kv put secret/contextforge/litellm \
  master_key="sk-litellm-$(openssl rand -hex 16)"

vault kv put secret/contextforge/mcpo \
  api_key="mcpo-$(openssl rand -hex 16)"

vault kv put secret/contextforge/admin \
  email="admin@example.com" \
  password="$(openssl rand -base64 16)"

# Policy
vault policy write contextforge-workshop - <<'POLICY'
path "secret/data/contextforge/*" {
  capabilities = ["read"]
}
POLICY

# JWT auth for Nomad Workload Identity
vault auth enable jwt 2>/dev/null || true

# Wait for Nomad to be up before configuring JWKS
for i in $(seq 1 30); do
  if curl -sf http://127.0.0.1:4646/v1/status/leader >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

vault write auth/jwt/config \
  jwks_url="http://127.0.0.1:4646/.well-known/jwks.json" \
  default_role="nomad-workload"

vault write auth/jwt/role/nomad-workload \
  role_type="jwt" \
  bound_audiences="vault.io" \
  user_claim="/nomad_job_id" \
  user_claim_json_pointer=true \
  claim_mappings='{"nomad_namespace":"nomad_namespace","nomad_job_id":"nomad_job_id","nomad_task":"nomad_task"}' \
  token_type="service" \
  token_policies="contextforge-workshop" \
  token_period="30m" \
  bound_claims='{"nomad_job_id":"contextforge-workshop"}'

# Save the root token and Vault addr for convenience
echo "export VAULT_ADDR=http://127.0.0.1:8200" >> /home/ubuntu/.bashrc
echo "export VAULT_TOKEN=$VAULT_TOKEN" >> /home/ubuntu/.bashrc
echo "export NOMAD_ADDR=http://127.0.0.1:4646" >> /home/ubuntu/.bashrc

echo "=== Server bootstrap complete ==="
