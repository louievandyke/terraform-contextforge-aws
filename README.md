# ContextForge on AWS with Nomad + Vault + Consul

Deploy the full ContextForge AI workshop stack on AWS using Terraform for infrastructure and Nomad for workload orchestration.

Based on the [HashiCorp AI Workloads tutorial series](https://developer.hashicorp.com/nomad/tutorials/ai-workloads) but extended with ContextForge as a federated MCP/API gateway, LiteLLM as a model router, Vault for secrets, and Consul for service discovery.

## Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│  AWS VPC                                                             │
│                                                                     │
│  ┌─── Server (t3.medium, public subnet) ────────────────────────┐   │
│  │  Nomad Server + Consul Server + Vault Server                  │   │
│  └───────────────────────────────────────────────────────────────┘   │
│                                                                     │
│  ┌─── Small Pool (t3.large, private subnet) ────────────────────┐   │
│  │  PostgreSQL       :5432    ContextForge  :4444                │   │
│  │  LiteLLM          :4000    OpenWebUI     :80                  │   │
│  │  MCPO             :8000                                       │   │
│  └───────────────────────────────────────────────────────────────┘   │
│                                                                     │
│  ┌─── Large Pool (c6i.2xlarge, private subnet) ─────────────────┐   │
│  │  Ollama (granite, llama, mistral)  :8080                      │   │
│  └───────────────────────────────────────────────────────────────┘   │
│                                                                     │
│  ALB (public) ──► OpenWebUI :80 / ContextForge :4444                │
└─────────────────────────────────────────────────────────────────────┘
```

## Prerequisites

- Terraform >= 1.5
- AWS credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`)

## Quick Start

```bash
# Deploy infrastructure (SSH key pair is auto-generated)
terraform init
terraform plan
terraform apply

# After apply completes (~5 min), the server bootstraps Nomad, Consul,
# Vault, and seeds secrets automatically via cloud-init.

# SSH to the server (key is created at ./contextforge-key.pem)
$(terraform output -raw ssh_command)

# On the server — deploy Ollama first, then the stack
nomad job run ~/ollama.nomad.hcl
nomad job run ~/contextforge-stack.nomad.hcl
```

## Deploying Nomad Jobs

Copy the job specs to the server and run them:

```bash
SERVER_IP=$(terraform output -raw server_public_ip)
KEY=contextforge-key.pem

scp -i $KEY nomad-jobs/*.nomad.hcl ubuntu@$SERVER_IP:~/

ssh -i $KEY ubuntu@$SERVER_IP

# On the server:
nomad job run ollama.nomad.hcl
nomad job run contextforge-stack.nomad.hcl

# Check status
nomad job status ollama
nomad job status contextforge-workshop
```

## Access Points

| Service | URL |
|---------|-----|
| OpenWebUI | `http://<ALB_DNS>/` |
| ContextForge Admin | `http://<ALB_DNS>/admin` |
| Nomad UI | `http://<SERVER_PUBLIC_IP>:4646` |
| Consul UI | `http://<SERVER_PUBLIC_IP>:8500` |
| Vault UI | `http://<SERVER_PUBLIC_IP>:8200` |

Get the ALB DNS:

```bash
terraform output alb_dns
```

## Secrets

All secrets are auto-generated during server bootstrap and stored in Vault. Nomad tasks pull them at runtime via Workload Identity — no secrets in job specs.

| Vault Path | Keys | Used By |
|------------|------|---------|
| `secret/contextforge/db` | `postgres_password` | PostgreSQL, LiteLLM, OpenWebUI |
| `secret/contextforge/jwt` | `jwt_secret_key` | ContextForge |
| `secret/contextforge/litellm` | `master_key` | LiteLLM, OpenWebUI |
| `secret/contextforge/mcpo` | `api_key` | MCPO |
| `secret/contextforge/admin` | `email`, `password` | ContextForge |

View the Vault root token on the server:

```bash
$(terraform output -raw ssh_command) 'jq -r .root_token /opt/vault/init/init.json'
```

## Customization

### GPU Instances

```hcl
use_gpu = true  # Uses g5.xlarge instead of c6i.2xlarge
```

### Scaling Ollama

Increase `large_client_count` to add more inference nodes. Each runs Ollama and registers with the same `ollama-backend` Consul service — LiteLLM and OpenWebUI discover all backends automatically.

```hcl
large_client_count = 3
```

### Different Models

Override the models variable when running the Ollama job:

```bash
nomad job run -var='models=granite3.3:2b,mistral-nemo,codellama' ollama.nomad.hcl
```

## Tear Down

```bash
# Stop jobs first
$(terraform output -raw ssh_command) 'nomad job stop contextforge-workshop && nomad job stop ollama'

# Destroy infrastructure
terraform destroy
```

## Differences from Local Setup

| Local (nomad-contextforge-stack) | AWS (this project) |
|---|---|
| `raw_exec` + Podman wrapper scripts | Native `docker` driver |
| Vault file storage on disk | Vault file storage on EBS |
| Manual `nomad agent` startup | Systemd services via cloud-init |
| Localhost networking | VPC + private subnets + ALB |
| Single machine | Node pools across instances |
| `nomad` service provider | `consul` service provider |
