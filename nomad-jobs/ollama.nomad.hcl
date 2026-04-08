variable "datacenter" {
  type    = string
  default = "dc1"
}

variable "ollama_image" {
  type    = string
  default = "ollama/ollama"
}

job "ollama" {
  datacenters = [var.datacenter]
  type        = "service"
  node_pool   = "large"

  group "ollama" {
    network {
      port "ollama" {
        to     = 11434
        static = 8080
      }
    }

    restart {
      attempts = 5
      delay    = "15s"
      interval = "30m"
      mode     = "delay"
    }

    task "ollama" {
      driver = "docker"

      config {
        image = var.ollama_image
        ports = ["ollama"]

        volumes = [
          "ollama-data:/root/.ollama",
        ]
      }

      service {
        name     = "ollama-backend"
        port     = "ollama"
        provider = "consul"

        check {
          type     = "tcp"
          interval = "10s"
          timeout  = "2s"
        }
      }

      resources {
        cpu    = 9100
        memory = 15000
      }
    }

    task "pull-models" {
      lifecycle {
        hook = "poststart"
      }

      driver = "exec"

      template {
        data = <<EOH
{{ range service "ollama-backend" }}
OLLAMA_URL=http://{{ .Address }}:{{ .Port }}
{{ end }}
EOH
        destination = "local/env"
        env         = true
      }

      template {
        destination = "local/pull.sh"
        perms       = "755"
        data        = <<EOH
#!/bin/bash
set -euo pipefail

# Wait for Ollama
for i in $(seq 1 60); do
  if curl -sf "$OLLAMA_URL" >/dev/null 2>&1; then break; fi
  sleep 5
done

for model in granite3.3:2b llama3.2 mistral; do
  echo "==> Pulling $model"
  curl -sf -X POST "$OLLAMA_URL/api/pull" \
    -d "{\"name\": \"$model\"}" || echo "WARN: failed to pull $model"
done
echo "==> Model pull complete"
EOH
      }

      config {
        command = "local/pull.sh"
      }

      resources {
        cpu    = 200
        memory = 128
      }
    }
  }
}
