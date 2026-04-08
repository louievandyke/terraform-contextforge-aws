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
# Install Nomad + Consul + Vault (client binary only, for Nomad WI)
# --------------------------------------------------------------------------
cd /tmp

curl -fsSL -o nomad.zip "https://releases.hashicorp.com/nomad/${nomad_version}/nomad_${nomad_version}_linux_amd64.zip"
unzip -o nomad.zip -d /usr/local/bin
rm nomad.zip

curl -fsSL -o consul.zip "https://releases.hashicorp.com/consul/${consul_version}/consul_${consul_version}_linux_amd64.zip"
unzip -o consul.zip -d /usr/local/bin
rm consul.zip

curl -fsSL -o vault.zip "https://releases.hashicorp.com/vault/${vault_version}/vault_${vault_version}_linux_amd64.zip"
unzip -o vault.zip -d /usr/local/bin
rm vault.zip

# --------------------------------------------------------------------------
# Create users and directories
# --------------------------------------------------------------------------
useradd -r -d /opt/nomad -s /usr/sbin/nologin nomad || true
useradd -r -d /opt/consul -s /usr/sbin/nologin consul || true

mkdir -p /opt/{nomad,consul}/{data,config}

# --------------------------------------------------------------------------
# Consul client config
# --------------------------------------------------------------------------
cat > /opt/consul/config/consul.hcl <<CONSUL
data_dir  = "/opt/consul/data"
bind_addr = "$PRIVATE_IP"
log_level = "INFO"

retry_join = ["${server_ip}"]

connect {
  enabled = true
}
CONSUL

# --------------------------------------------------------------------------
# Nomad client config
# --------------------------------------------------------------------------
cat > /opt/nomad/config/nomad.hcl <<NOMAD
data_dir  = "/opt/nomad/data"
bind_addr = "0.0.0.0"
log_level = "INFO"
datacenter = "${datacenter}"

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

client {
  enabled    = true
  node_pool  = "${node_pool}"

  servers = ["${server_ip}:4647"]

  meta {
    "node_pool" = "${node_pool}"
  }

  host_volume "docker-sock" {
    path      = "/var/run/docker.sock"
    read_only = true
  }
}

consul {
  address = "127.0.0.1:8500"
}

plugin "docker" {
  config {
    allow_privileged = false
    volumes {
      enabled = true
    }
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

cat > /etc/systemd/system/nomad.service <<'SVC'
[Unit]
Description=Nomad
After=consul.service
Wants=consul.service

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
systemctl enable consul nomad
systemctl start consul
sleep 5
systemctl start nomad

echo "=== Client (${node_pool}) bootstrap complete ==="
