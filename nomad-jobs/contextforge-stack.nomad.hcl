variable "datacenter" {
  type    = string
  default = "dc1"
}

variable "postgres_image" {
  type    = string
  default = "postgres:15-alpine"
}

variable "litellm_image" {
  type    = string
  default = "ghcr.io/berriai/litellm:main-latest"
}

variable "contextforge_image" {
  type    = string
  default = "ghcr.io/ibm/mcp-context-forge:latest"
}

variable "openwebui_image" {
  type    = string
  default = "ghcr.io/open-webui/open-webui:latest"
}

variable "postgres_user" {
  type    = string
  default = "openwebui"
}

job "contextforge-workshop" {
  datacenters = [var.datacenter]
  type        = "service"
  node_pool   = "small"

  group "core" {
    network {
      port "db" {
        to     = 5432
        static = 5432
      }

      port "litellm" {
        to     = 4000
        static = 4000
      }

      port "contextforge" {
        to     = 4444
        static = 4444
      }

      port "openwebui" {
        to     = 8080
        static = 80
      }
    }

    restart {
      attempts = 10
      delay    = "10s"
      interval = "30m"
      mode     = "delay"
    }

    vault {}

    # ── PostgreSQL ────────────────────────────────────────────

    task "postgres" {
      lifecycle {
        hook    = "prestart"
        sidecar = true
      }

      driver       = "docker"
      kill_timeout = "20s"

      template {
        data = <<EOH
{{ with secret "secret/data/contextforge/db" }}
POSTGRES_PASSWORD={{ .Data.data.postgres_password }}
{{ end }}
EOH
        destination = "secrets/db.env"
        env         = true
      }

      config {
        image = var.postgres_image
        ports = ["db"]

        volumes = [
          "pg-data:/var/lib/postgresql/data",
        ]
      }

      env {
        POSTGRES_DB   = "openwebui"
        POSTGRES_USER = var.postgres_user
      }

      service {
        name     = "workshop-postgres"
        port     = "db"
        provider = "consul"

        check {
          type     = "tcp"
          interval = "10s"
          timeout  = "2s"
        }
      }

      resources {
        cpu    = 500
        memory = 512
      }
    }

    # ── LiteLLM ──────────────────────────────────────────────

    task "litellm" {
      lifecycle {
        hook    = "prestart"
        sidecar = true
      }

      driver       = "docker"
      kill_timeout = "20s"

      template {
        data = <<EOH
{{ with secret "secret/data/contextforge/db" }}
LITELLM_DB_PASSWORD={{ .Data.data.postgres_password }}
{{ end }}
{{ with secret "secret/data/contextforge/litellm" }}
LITELLM_MASTER_KEY={{ .Data.data.master_key }}
{{ end }}
EOH
        destination = "secrets/litellm.env"
        env         = true
      }

      template {
        destination = "local/config.yaml"
        data        = <<-EOF
        model_list:
        {{ range service "ollama-backend" }}
          - model_name: granite
            litellm_params:
              model: ollama/granite3.3:2b
              api_base: http://{{ .Address }}:{{ .Port }}
          - model_name: llama
            litellm_params:
              model: ollama/llama3.2
              api_base: http://{{ .Address }}:{{ .Port }}
          - model_name: mistral
            litellm_params:
              model: ollama/mistral
              api_base: http://{{ .Address }}:{{ .Port }}
        {{ end }}

        general_settings:
          master_key: "${LITELLM_MASTER_KEY}"
          database_url: "postgresql://{{ env "NOMAD_META_postgres_user" | default "openwebui" }}:${LITELLM_DB_PASSWORD}@{{ env "NOMAD_ADDR_db" }}/litellm"
        EOF
      }

      config {
        image   = var.litellm_image
        ports   = ["litellm"]
        command = "litellm"
        args    = ["--config", "/local/config.yaml", "--detailed_debug"]

        mount {
          type     = "bind"
          source   = "local/config.yaml"
          target   = "/local/config.yaml"
          readonly = true
        }
      }

      service {
        name     = "workshop-litellm"
        port     = "litellm"
        provider = "consul"

        check {
          type     = "tcp"
          interval = "10s"
          timeout  = "2s"
        }
      }

      resources {
        cpu    = 1000
        memory = 1024
      }
    }

    # ── ContextForge ─────────────────────────────────────────

    task "contextforge" {
      driver       = "docker"
      kill_timeout = "20s"

      template {
        data = <<EOH
{{ with secret "secret/data/contextforge/jwt" }}
JWT_SECRET_KEY={{ .Data.data.jwt_secret_key }}
{{ end }}
{{ with secret "secret/data/contextforge/admin" }}
PLATFORM_ADMIN_EMAIL={{ .Data.data.email }}
PLATFORM_ADMIN_PASSWORD={{ .Data.data.password }}
{{ end }}
EOH
        destination = "secrets/cf.env"
        env         = true
      }

      config {
        image = var.contextforge_image
        ports = ["contextforge"]

        volumes = [
          "cf-data:/data",
        ]
      }

      env {
        MCPGATEWAY_UI_ENABLED       = "true"
        MCPGATEWAY_ADMIN_API_ENABLED = "true"
        DATABASE_URL                 = "sqlite:////data/mcp.db"
        HOST                         = "0.0.0.0"
        AUTH_REQUIRED                = "true"
        SSRF_PROTECTION_ENABLED      = "false"
      }

      service {
        name     = "workshop-contextforge"
        port     = "contextforge"
        provider = "consul"

        check {
          type     = "http"
          path     = "/health"
          interval = "15s"
          timeout  = "5s"
        }
      }

      resources {
        cpu    = 1000
        memory = 1024
      }
    }

    # ── OpenWebUI ────────────────────────────────────────────

    task "openwebui" {
      driver       = "docker"
      kill_timeout = "20s"

      template {
        data = <<EOH
{{ with secret "secret/data/contextforge/db" }}
DATABASE_URL=postgresql://{{ env "NOMAD_META_postgres_user" | default "openwebui" }}:{{ .Data.data.postgres_password }}@{{ env "NOMAD_ADDR_db" }}/openwebui
{{ end }}
{{ with secret "secret/data/contextforge/litellm" }}
OPENAI_API_KEY={{ .Data.data.master_key }}
{{ end }}
OPENAI_API_BASE_URL=http://{{ env "NOMAD_ADDR_litellm" }}/v1
OLLAMA_BASE_URLS={{ range service "ollama-backend" }}http://{{ .Address }}:{{ .Port }};{{ end }}
EOH
        destination = "secrets/webui.env"
        env         = true
      }

      config {
        image = var.openwebui_image
        ports = ["openwebui"]

        volumes = [
          "webui-data:/app/backend/data",
        ]
      }

      env {
        ENABLE_OAUTH_SIGNUP            = "false"
        ENABLE_SIGNUP                  = "true"
        WEBUI_AUTH                     = "true"
        WEBUI_NAME                     = "AI Assistant Platform"
        DEFAULT_MODELS                 = "granite,llama,mistral"
        TOOLS_FUNCTION_CALLING_PROMPT  = "Use available tools to assist"
      }

      service {
        name     = "workshop-openwebui"
        port     = "openwebui"
        provider = "consul"

        check {
          type     = "http"
          path     = "/"
          interval = "20s"
          timeout  = "5s"
        }
      }

      resources {
        cpu    = 2000
        memory = 2048
      }
    }
  }

  # ── MCP Tools Group ──────────────────────────────────────

  group "mcp" {
    network {
      port "mcpo" {
        to     = 8000
        static = 8000
      }
    }

    restart {
      attempts = 10
      delay    = "10s"
      interval = "30m"
      mode     = "delay"
    }

    vault {}

    task "mcpo" {
      driver = "docker"

      template {
        data = <<EOH
{{ with secret "secret/data/contextforge/mcpo" }}
MCPO_API_KEY={{ .Data.data.api_key }}
{{ end }}
EOH
        destination = "secrets/mcpo.env"
        env         = true
      }

      template {
        destination = "local/mcpo-config.json"
        data        = <<-EOF
        {
          "mcpServers": {
            "time": {
              "command": "uvx",
              "args": ["mcp-server-time", "--local-timezone=UTC"]
            },
            "memory": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-memory"]
            }
          }
        }
        EOF
      }

      config {
        image   = "ghcr.io/open-webui/mcpo:latest"
        ports   = ["mcpo"]
        command = "uvx"
        args = [
          "mcpo",
          "--port", "8000",
          "--api-key", "$${MCPO_API_KEY}",
          "--config", "/local/mcpo-config.json",
        ]

        mount {
          type     = "bind"
          source   = "local/mcpo-config.json"
          target   = "/local/mcpo-config.json"
          readonly = true
        }
      }

      service {
        name     = "workshop-mcpo"
        port     = "mcpo"
        provider = "consul"

        check {
          type     = "tcp"
          interval = "10s"
          timeout  = "2s"
        }
      }

      resources {
        cpu    = 500
        memory = 512
      }
    }
  }
}
