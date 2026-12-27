terraform {
  required_providers {
    coder = {
      source = "coder/coder"
    }
    docker = {
      source = "kreuzwerker/docker"
    }
  }
}

provider "docker" {
  host     = "unix:///var/run/docker.sock"
}

locals {
  username = data.coder_workspace_owner.me.name

  coder_server_ip   = "127.0.0.1"
  coder_server_port = 7080
  coder_server_url  = "http://${local.coder_server_ip}:${local.coder_server_port}/"

  # Unique name for containers and resources
  resource_name = "coder-${local.username}-${lower(data.coder_workspace.me.name)}"

  # Calculate the working directory based on git clone settings
  folder_name = data.coder_parameter.enable_git_clone.value == "true" ? replace(basename(try(data.coder_parameter.repo_url[0].value, "")), "/\\.git$/", "") : try(data.coder_parameter.manual_folder_name[0].value, "")
  workdir     = "/workspaces/${local.folder_name}"

  # Whether GPU device mounts should be enabled (true when install_de is selected)
  enable_gpu = data.coder_parameter.install_de.value == "true" ? true : (data.coder_parameter.enable_gpu.value == "true")

  # Whether hardware virtualization (KVM) should be enabled
  enable_kvm = data.coder_parameter.enable_kvm.value == "true"

  # Select container image dynamically across the 4 workspace combinations
  container_image = (
    data.coder_parameter.install_de.value == "true" && data.coder_parameter.enable_devcontainer.value == "true" ? docker_image.workspace_desktop_podman.image_id : (
      data.coder_parameter.install_de.value == "true" && data.coder_parameter.enable_devcontainer.value == "false" ? docker_image.workspace_desktop.image_id : (
        data.coder_parameter.enable_devcontainer.value == "true" && data.coder_parameter.install_de.value == "false" ? docker_image.workspace_podman.image_id : docker_image.workspace.image_id
      )
    )
  )

  # Compile standard hardware devices to mount
  gpu_devices  = local.enable_gpu ? ["/dev/dri/card1", "/dev/dri/renderD128"] : []
  kvm_devices  = local.enable_kvm ? ["/dev/kvm"] : []
  fuse_devices = data.coder_parameter.enable_devcontainer.value == "true" ? ["/dev/fuse"] : []

  # Combine all required devices cleanly
  device_list = concat(local.gpu_devices, local.kvm_devices, local.fuse_devices)

  # Base64-encoded GitHub MCP server entry for Antigravity CLI (~/.gemini/config/mcp_config.json)
  antigravity_github_mcp_b64 = base64encode(jsonencode({
    url = "https://api.githubcopilot.com/mcp/"
    headers = {
      Authorization = "Bearer ${data.coder_external_auth.github.access_token}"
    }
    type = "http"
  }))

  # Base64-encoded SparkPlug activity marker hook script (~/.gemini/config/sparkplug-activity-marker.sh)
  antigravity_activity_hook_script_b64 = base64encode(<<-EOT
    #!/usr/bin/env bash
    exec 2>/dev/null

    MARKER_DIR="/tmp/agy-active"

    event=""
    conv_id=""
    fully_idle=""

    if command -v jq >/dev/null 2>&1; then
      {
        IFS= read -r event || true
        IFS= read -r conv_id || true
        IFS= read -r fully_idle || true
      } < <(
        jq -r '
          if type == "object" then
            (.hookEventName // "" | tostring | gsub("[\r\n]"; "")),
            (.conversationId // "" | tostring | gsub("[^A-Za-z0-9._-]"; "")),
            (if .fullyIdle == true then "true" elif .fullyIdle == false then "false" else "" end)
          else
            empty
          end
        '
      ) || true
    fi

    safe_id="$conv_id"
    if [ -z "$safe_id" ] || [ "$safe_id" = "." ] || [ "$safe_id" = ".." ]; then
      safe_id="default"
    fi
    marker="$MARKER_DIR/$safe_id"

    case "$event" in
      PreInvocation|PostToolUse)
        mkdir -p -- "$MARKER_DIR" >/dev/null 2>&1 && touch -- "$marker" >/dev/null 2>&1 || true
        printf '%s\n' '{}'
        ;;
      PreToolUse)
        mkdir -p -- "$MARKER_DIR" >/dev/null 2>&1 && touch -- "$marker" >/dev/null 2>&1 || true
        printf '%s\n' '{"decision":"allow"}'
        ;;
      Stop)
        if [ "$fully_idle" = "true" ]; then
          rm -f -- "$marker" >/dev/null 2>&1 || true
        else
          mkdir -p -- "$MARKER_DIR" >/dev/null 2>&1 && touch -- "$marker" >/dev/null 2>&1 || true
        fi
        printf '%s\n' '{"decision":"stop"}'
        ;;
      *)
        printf '%s\n' '{}'
        ;;
    esac

    exit 0
  EOT
  )
}

data "coder_parameter" "install_de" {
  type         = "bool"
  name         = "install_de"
  display_name = "Desktop Environment"
  description  = "Install XFCE, KasmVNC, and Google Chrome for GUI access? (Uses enterprise-desktop image)"
  default      = "false"
  mutable      = true
}

data "coder_parameter" "enable_git_clone" {
  type         = "bool"
  name         = "enable_git_clone"
  display_name = "Clone a Repository?"
  description  = "If yes, enter the cloning URL. Else, provide a local folder name to create"
  default      = "false"
  form_type    = "checkbox"
}

data "coder_parameter" "enable_devcontainer" {
  type         = "bool"
  name         = "enable_devcontainer"
  display_name = "Enable Devcontainers"
  description  = "Installs local Podman engine to support nested execution environments."
  default      = "false"
  mutable      = true
}

data "coder_parameter" "trusted" {
  type         = "bool"
  name         = "trusted"
  display_name = "Trusted?"
  description  = "Mark this workspace directory as trusted to automatically authorize mise configurations."
  default      = "false"
  mutable      = true
}

data "coder_parameter" "enable_gpu" {
  type         = "bool"
  name         = "enable_gpu"
  display_name = "Enable GPU Acceleration"
  description  = "Mount host GPU devices /dev/dri/card1 and /dev/dri/renderD128 into the workspace container for hardware acceleration."
  default      = data.coder_parameter.install_de.value == "true" ? "true" : "false"
  mutable      = true
}

data "coder_parameter" "enable_kvm" {
  type         = "bool"
  name         = "enable_kvm"
  display_name = "Hardware Virtualization (KVM)"
  description  = "Mount host /dev/kvm into the workspace container to support nested hardware-accelerated VMs (QEMU/KVM)."
  default      = "false"
  mutable      = true
}

data "coder_parameter" "repo_url" {
  count        = data.coder_parameter.enable_git_clone.value == "true" ? 1 : 0
  type         = "string"
  name         = "repo_url"
  display_name = "Git Repository URL"
  default      = "https://github.com/coder/coder"
}

data "coder_parameter" "manual_folder_name" {
  count        = data.coder_parameter.enable_git_clone.value == "false" ? 1 : 0
  type         = "string"
  name         = "manual_folder_name"
  display_name = "New Folder Name"
  description  = "Enter the name of the folder to create in /workspaces."
  default      = "my-workspace"
}

data "coder_provisioner" "me" {}
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_external_auth" "github" {
  id = "primary-github"
}

module "git-commit-signing" {
  count    = data.coder_workspace.me.start_count
  source   = "registry.coder.com/coder/git-commit-signing/coder"
  version  = "1.0.31"
  agent_id = coder_agent.main[count.index].id
}

resource "coder_agent" "main" {
  arch           = "amd64"
  os             = "linux"
  count          = data.coder_workspace.me.start_count
  startup_script = <<-EOT
    set -e

    # Prepare user home with default files on first start.
    if [ ! -f ~/.init_done ]; then
      cp -rT /etc/skel ~
      touch ~/.init_done
    fi

    # Create workspace folder if not using git clone
    if [ "${data.coder_parameter.enable_git_clone.value}" = "false" ]; then
      mkdir -p ${local.workdir}
    fi

    # Automatically trust mise configuration if the workspace is marked as trusted
    if [ "${data.coder_parameter.trusted.value}" = "true" ]; then
      echo "Workspace is trusted. Authorizing mise in background..."
      (
        for i in {1..30}; do
          if [ -d "${local.workdir}" ]; then
            mise trust "${local.workdir}" 2>/dev/null || true
            break
          fi
          sleep 1
        done
      ) </dev/null >/dev/null 2>&1 &
    fi
  EOT

  connection_timeout = 120

  env = {
    GIT_AUTHOR_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL    = "${data.coder_workspace_owner.me.email}"
    GIT_COMMITTER_NAME  = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL = "${data.coder_workspace_owner.me.email}"
    DISPLAY             = ":1"
    MISE_DATA_DIR       = "/opt/mise/data"
    MISE_CACHE_DIR      = "/opt/mise/cache"
    CODER_AGENT_URL     = local.coder_server_url
  }

  metadata {
    display_name = "CPU Usage"
    key          = "0_cpu_usage"
    script       = "sudo /tmp/coder.*/coder stat cpu"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "RAM Usage"
    key          = "1_ram_usage"
    script       = "sudo /tmp/coder.*/coder stat mem"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "CPU Usage (Host)"
    key          = "2_cpu_usage_host"
    script       = "coder stat cpu --host"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Memory Usage (Host)"
    key          = "3_mem_usage_host"
    script       = "coder stat mem --host"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Disk Usage (Host)"
    key          = "4_home_disk"
    script       = "coder stat disk --path $${HOME}"
    interval     = 60
    timeout      = 1
  }

  metadata {
    display_name = "Load Average (Host)"
    key          = "5_load_host"
    script       = <<EOT
      echo "`cat /proc/loadavg | awk '{ print $1 }'` `nproc`" | awk '{ printf "%0.2f", $1/$2 }'
    EOT
    interval     = 60
    timeout      = 1
  }

  metadata {
    display_name = "Swap Usage (Host)"
    key          = "7_swap_host"
    script       = <<EOT
      free -b | awk '/^Swap/ { printf("%.1f/%.1f", $3/1024.0/1024.0/1024.0, $2/1024.0/1024.0/1024.0) }'
    EOT
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Network I/O"
    key          = "8_network_io"
    script       = <<-EOT
      awk 'NR>2 { sub(/:/, " "); if ($1 != "lo") { rx += $2; tx += $10 } } END { printf "RX: %.1f MB | TX: %.1f MB", rx/1048576, tx/1048576 }' /proc/net/dev
    EOT
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Coder Relay I/O"
    key          = "9_coder_io"
    script       = <<-EOT
      sudo nft list table inet coder_accounting 2>/dev/null | awk '
        /comment "rx"/ { for (i=1; i<=NF; i++) if ($i == "bytes") rx = $(i+1) }
        /comment "tx"/ { for (i=1; i<=NF; i++) if ($i == "bytes") tx = $(i+1) }
        END { printf "RX: %.1f MB | TX: %.1f MB", rx/1048576, tx/1048576 }
      '
    EOT
    interval     = 10
    timeout      = 2
  }
}

module "code-server" {
  count  = data.coder_workspace.me.start_count
  source = "registry.coder.com/coder/code-server/coder"

  version = "~> 1.0"
  folder  = local.workdir

  extensions = ["catppuccin.catppuccin-vsc-icons", "github.vscode-pull-request-github", "catppuccin.catppuccin-vsc"]

  settings = {
    "git.autofetch" : true,
    "git.enableSmartCommit" : true,
    "git.confirmSync" : false,
    "workbench.iconTheme" : "catppuccin-mocha",
    "workbench.colorTheme" : "Catppuccin Mocha"
  }

  open_in   = "tab"
  subdomain = true
  agent_id  = coder_agent.main[count.index].id
  order     = 1
}

module "jetbrains_gateway" {
  count  = data.coder_workspace.me.start_count
  source = "registry.coder.com/coder/jetbrains-gateway/coder"

  jetbrains_ides = ["IU", "PS", "WS", "PY", "CL", "GO", "RM", "RD", "RR"]
  default        = "IU"
  folder         = local.workdir

  version = "~> 1.0"

  agent_id   = coder_agent.main[count.index].id
  agent_name = "main"
  order      = 2
}

resource "coder_script" "antigravity" {
  count              = data.coder_workspace.me.start_count
  agent_id           = coder_agent.main[count.index].id
  display_name       = "Antigravity CLI & Remote Control"
  icon               = "/icon/antigravity.svg"
  run_on_start       = true
  start_blocks_login = false
  script             = <<-EOT
    #!/usr/bin/env bash
    set -euo pipefail

    export PATH="$HOME/.local/bin:$PATH"

    # Install Antigravity CLI on first start, or keep it up to date
    if ! command -v agy >/dev/null 2>&1; then
      echo "Installing Antigravity CLI..."
      curl -fsSL https://antigravity.google/cli/install.sh | bash
    else
      agy update >/dev/null 2>&1 || true
    fi

    # Configure GitHub MCP server for Antigravity CLI (preserving any existing MCP servers)
    mkdir -p "$HOME/.gemini/config"
    MCP_CONFIG="$HOME/.gemini/config/mcp_config.json"
    if [ ! -s "$MCP_CONFIG" ] || ! jq empty "$MCP_CONFIG" >/dev/null 2>&1; then
      echo '{}' > "$MCP_CONFIG"
    fi
    GITHUB_MCP="$(printf '%s' "${local.antigravity_github_mcp_b64}" | base64 -d)"
    jq --argjson github "$GITHUB_MCP" \
      '.mcpServers = (.mcpServers // {}) | .mcpServers.github = $github' \
      "$MCP_CONFIG" > "$MCP_CONFIG.tmp" && mv "$MCP_CONFIG.tmp" "$MCP_CONFIG"
    chmod 600 "$MCP_CONFIG"

    # Install SparkPlug activity marker hook script and register Antigravity lifecycle hooks
    HOOK_SCRIPT="$HOME/.gemini/config/sparkplug-activity-marker.sh"
    printf '%s' "${local.antigravity_activity_hook_script_b64}" | base64 -d > "$HOOK_SCRIPT.tmp"
    chmod 755 "$HOOK_SCRIPT.tmp"
    mv "$HOOK_SCRIPT.tmp" "$HOOK_SCRIPT"

    HOOKS_CONFIG="$HOME/.gemini/config/hooks.json"
    if [ ! -s "$HOOKS_CONFIG" ] || ! jq -e 'type == "object"' "$HOOKS_CONFIG" >/dev/null 2>&1; then
      echo '{}' > "$HOOKS_CONFIG"
    fi
    jq '
      .["sparkplug-activity-marker"] = {
        "PreInvocation": [
          {
            "type": "command",
            "command": "~/.gemini/config/sparkplug-activity-marker.sh",
            "timeout": 5
          }
        ],
        "PreToolUse": [
          {
            "matcher": "*",
            "hooks": [
              {
                "type": "command",
                "command": "~/.gemini/config/sparkplug-activity-marker.sh",
                "timeout": 5
              }
            ]
          }
        ],
        "PostToolUse": [
          {
            "matcher": "*",
            "hooks": [
              {
                "type": "command",
                "command": "~/.gemini/config/sparkplug-activity-marker.sh",
                "timeout": 5
              }
            ]
          }
        ],
        "Stop": [
          {
            "type": "command",
            "command": "~/.gemini/config/sparkplug-activity-marker.sh",
            "timeout": 5
          }
        ]
      }
    ' "$HOOKS_CONFIG" > "$HOOKS_CONFIG.tmp" && mv "$HOOKS_CONFIG.tmp" "$HOOKS_CONFIG"
    chmod 600 "$HOOKS_CONFIG"

    # Allow all tool calls without confirmation inside this workspace container
    mkdir -p "$HOME/.gemini/antigravity-cli"
    AGY_SETTINGS="$HOME/.gemini/antigravity-cli/settings.json"
    if [ ! -s "$AGY_SETTINGS" ] || ! jq empty "$AGY_SETTINGS" >/dev/null 2>&1; then
      echo '{}' > "$AGY_SETTINGS"
    fi
    jq --arg workdir "${local.workdir}" '
      .agentMode = "accept-edits" |
      .toolPermission = "always-proceed" |
      .artifactReviewPolicy = "always-proceed" |
      .allowNonWorkspaceAccess = true |
      .enableTerminalSandbox = false |
      .sharedServer = "attach" |
      .trustedWorkspaces = (((.trustedWorkspaces // []) + [$workdir]) | unique) |
      .permissions = (.permissions // {}) |
      .permissions.allow = (((.permissions.allow // []) + [
        "read_file(*)",
        "write_file(*)",
        "command(*)",
        "read_url(*)",
        "execute_url(*)",
        "mcp(*)"
      ]) | unique)
    ' "$AGY_SETTINGS" > "$AGY_SETTINGS.tmp" && mv "$AGY_SETTINGS.tmp" "$AGY_SETTINGS"
    chmod 600 "$AGY_SETTINGS"

    # Wait briefly for workspace directory (e.g., git-clone) before starting Remote Control
    for _ in $(seq 1 30); do
      [ -d "${local.workdir}" ] && break
      sleep 1
    done
    cd "${local.workdir}" 2>/dev/null || cd "$HOME"

    # Start the headless Remote Control daemon with the exact workspace name if already signed in
    if agy login --status >/dev/null 2>&1; then
      SERVER_STATUS="$(agy server status 2>/dev/null || true)"
      if ! (printf '%s\n' "$SERVER_STATUS" | grep -qi "running" && printf '%s\n' "$SERVER_STATUS" | grep -qi "remote-control"); then
        if printf '%s\n' "$SERVER_STATUS" | grep -qi "running"; then
          agy server stop >/dev/null 2>&1 || true
        fi
        agy remote-control start --name "${data.coder_workspace.me.name}" </dev/null
      fi
    else
      echo "Antigravity CLI is not signed in yet. Open the 'Antigravity CLI' app to sign in and start Remote Control."
    fi
  EOT
}

resource "coder_app" "antigravity_cli" {
  count        = data.coder_workspace.me.start_count
  agent_id     = coder_agent.main[count.index].id
  slug         = "antigravity-cli"
  display_name = "Antigravity CLI"
  icon         = "/icon/antigravity.svg"
  order        = 3
  open_in      = "tab"
  command      = <<-EOT
    export PATH="$HOME/.local/bin:$PATH"
    mkdir -p "${local.workdir}"
    cd "${local.workdir}"

    if ! command -v agy >/dev/null 2>&1; then
      echo "Waiting for Antigravity CLI installation..."
      i=0
      while [ "$i" -lt 60 ]; do
        command -v agy >/dev/null 2>&1 && break
        sleep 1
        i=$((i + 1))
      done
    fi

    if ! command -v agy >/dev/null 2>&1; then
      echo "Antigravity CLI not found. Installing now..."
      curl -fsSL https://antigravity.google/cli/install.sh | bash
    fi

    if ! agy login --status >/dev/null 2>&1; then
      echo "Not signed in to Antigravity. Starting headless sign-in..."
      agy login --no-browser
    fi

    if agy login --status >/dev/null 2>&1; then
      SERVER_STATUS="$(agy server status 2>/dev/null || true)"
      if ! (printf '%s\n' "$SERVER_STATUS" | grep -qi "running" && printf '%s\n' "$SERVER_STATUS" | grep -qi "remote-control"); then
        if printf '%s\n' "$SERVER_STATUS" | grep -qi "running"; then
          agy server stop >/dev/null 2>&1 || true
        fi
        agy remote-control start --name "${data.coder_workspace.me.name}" </dev/null
      fi
    fi

    if agy server status 2>/dev/null | grep -qi "running"; then
      exec agy --server
    fi
    exec agy
  EOT
}

module "git-clone" {
  count    = (data.coder_workspace.me.start_count > 0 && data.coder_parameter.enable_git_clone.value == "true") ? 1 : 0
  source   = "registry.coder.com/coder/git-clone/coder"
  version  = "~> 1.0"
  agent_id = coder_agent.main[0].id
  url      = data.coder_parameter.repo_url[0].value
  base_dir = "/workspaces"
}

module "kasmvnc" {
  count               = (data.coder_workspace.me.start_count > 0 && data.coder_parameter.install_de.value == "true") ? 1 : 0
  source              = "registry.coder.com/coder/kasmvnc/coder"
  version             = "1.2.3"
  agent_id            = coder_agent.main[0].id
  desktop_environment = "xfce"
  subdomain           = true
}

module "devcontainers-cli" {
  source             = "registry.coder.com/coder/devcontainers-cli/coder"
  version            = "1.1.0"
  count              = data.coder_workspace.me.start_count
  agent_id           = coder_agent.main[count.index].id
  start_blocks_login = false
}

resource "docker_volume" "home_volume" {
  name = "coder-${data.coder_workspace.me.name}-home"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.owner_id"
    value = data.coder_workspace_owner.me.id
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
  labels {
    label = "coder.workspace_name_at_creation"
    value = data.coder_workspace.me.name
  }
}

resource "docker_volume" "workspaces_volume" {
  name = "coder-${data.coder_workspace.me.name}-workspaces"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.owner_id"
    value = data.coder_workspace_owner.me.id
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
  labels {
    label = "coder.workspace_name_at_creation"
    value = data.coder_workspace.me.name
  }
}

resource "docker_volume" "podman_storage" {
  name = "coder-${data.coder_workspace.me.name}-podman-storage"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
}

# Workspace-specific, dedicated named volume for unprivileged rootless Podman image caches.
# Using a workspace-specific naming pattern guarantees separate environments and prevents lock/corruption conflicts.
resource "docker_volume" "podman_cache" {
  name = "coder-${data.coder_workspace.me.name}-podman-cache"
  lifecycle {
    ignore_changes = all
  }
  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
}


# 1. Base CLI Workspace (Non-Podman)
data "docker_registry_image" "workspace" {
  name = "ghcr.io/sairam-suresh/workspace:latest"
}

resource "docker_image" "workspace" {
  name          = "${data.docker_registry_image.workspace.name}@${data.docker_registry_image.workspace.sha256_digest}"
  pull_triggers = [data.docker_registry_image.workspace.sha256_digest]
  triggers = {
    digest = data.docker_registry_image.workspace.sha256_digest
  }
  keep_locally = true
}

# 2. CLI Workspace with Nested local Podman Engine
data "docker_registry_image" "workspace_podman" {
  name = "ghcr.io/sairam-suresh/workspace-podman:latest"
}

resource "docker_image" "workspace_podman" {
  name          = "${data.docker_registry_image.workspace_podman.name}@${data.docker_registry_image.workspace_podman.sha256_digest}"
  pull_triggers = [data.docker_registry_image.workspace_podman.sha256_digest]
  triggers = {
    digest = data.docker_registry_image.workspace_podman.sha256_digest
  }
  keep_locally = true
}

# 3. GUI Desktop Workspace (Non-Podman)
data "docker_registry_image" "workspace_desktop" {
  name = "ghcr.io/sairam-suresh/workspace-desktop:latest"
}

resource "docker_image" "workspace_desktop" {
  name          = "${data.docker_registry_image.workspace_desktop.name}@${data.docker_registry_image.workspace_desktop.sha256_digest}"
  pull_triggers = [data.docker_registry_image.workspace_desktop.sha256_digest]
  triggers = {
    digest = data.docker_registry_image.workspace_desktop.sha256_digest
  }
  keep_locally = true
}

# 4. GUI Desktop Workspace with Nested local Podman Engine
data "docker_registry_image" "workspace_desktop_podman" {
  name = "ghcr.io/sairam-suresh/workspace-desktop-podman:latest"
}

resource "docker_image" "workspace_desktop_podman" {
  name          = "${data.docker_registry_image.workspace_desktop_podman.name}@${data.docker_registry_image.workspace_desktop_podman.sha256_digest}"
  pull_triggers = [data.docker_registry_image.workspace_desktop_podman.sha256_digest]
  triggers = {
    digest = data.docker_registry_image.workspace_desktop_podman.sha256_digest
  }
  keep_locally = true
}

resource "docker_container" "workspace" {
  count    = data.coder_workspace.me.start_count
  image    = local.container_image
  name     = local.resource_name
  hostname = data.coder_workspace.me.name

  network_mode = "pasta:-t,none,-T,7080,-u,auto"

  userns_mode = "keep-id:uid=1000,gid=1000"
  user        = "1000:1000"

  security_opts = data.coder_parameter.enable_devcontainer.value == "true" ? [
    "label:disable",
    "seccomp=unconfined",
    "unmask=all"
  ] : []

  capabilities {
    add = data.coder_parameter.enable_devcontainer.value == "true" ? ["SYS_ADMIN", "SYS_PTRACE", "NET_ADMIN"] : ["NET_ADMIN"]
  }

  entrypoint = ["bash", "-c"]
  command = [<<-EOT
    set -e
    echo "Aligning home directory permissions..."
    sudo chown -R 1000:1000 "$HOME" || true

    # Ensure shared Mise volume directories exist and are owned by coder
    sudo mkdir -p /opt/mise/data /opt/mise/cache
    sudo chown -R 1000:1000 /opt/mise
    sudo chmod -R 775 /opt/mise

    # Ensure /workspaces directory exists and is owned by coder
    sudo mkdir -p /workspaces
    sudo chown -R 1000:1000 /workspaces
    sudo chmod 775 /workspaces

    sudo apt update

    # Install nftables on demand and set up passive port ${local.coder_server_port} accounting
    if [ ! -x /usr/sbin/nft ] && ! command -v nft >/dev/null 2>&1; then
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables || true
    fi
    if [ -x /usr/sbin/nft ] || command -v nft >/dev/null 2>&1; then
      sudo nft delete table inet coder_accounting 2>/dev/null || true
      sudo nft -f - <<'NFT' || echo "Warning: Failed to apply nftables accounting rules"
table inet coder_accounting {
  chain input {
    type filter hook input priority 0; policy accept;
    iif "lo" tcp sport ${local.coder_server_port} counter comment "rx"
  }
  chain output {
    type filter hook output priority 0; policy accept;
    oif "lo" tcp dport ${local.coder_server_port} counter comment "tx"
  }
}
NFT
    fi

    # Create certificate directory and copy system bundle for nested container runtimes
    CERT_DIR="$HOME/.local/share/ca-certificates"
    mkdir -p "$CERT_DIR"
    cp -f /etc/ssl/certs/ca-certificates.crt "$CERT_DIR/ca-bundle.crt" 2>/dev/null || true

    export SSL_CERT_FILE="$CERT_DIR/ca-bundle.crt"
    export REQUESTS_CA_BUNDLE="$CERT_DIR/ca-bundle.crt"
    export CURL_CA_BUNDLE="$CERT_DIR/ca-bundle.crt"
    export NODE_EXTRA_CA_CERTS="$CERT_DIR/ca-bundle.crt"

    # Map Coder host alias to the direct server IP
    if ! grep -q "coder.lab.internal" /etc/hosts 2>/dev/null; then
      echo "${local.coder_server_ip} coder.lab.internal" | sudo tee -a /etc/hosts
    fi

    # Ensure Podman global configuration sets CODER_AGENT_URL for child containers (devcontainers)
    # Safely modify existing containers.conf without replacing its critical PinP engine settings
    for conf in /etc/containers/containers.conf "$HOME/.config/containers/containers.conf"; do
      if [ -f "$conf" ]; then
        if grep -q "CODER_AGENT_URL" "$conf"; then
          sudo sed -i 's|.*CODER_AGENT_URL=.*|  "CODER_AGENT_URL=${local.coder_server_url}",|' "$conf"
        elif grep -q "env = \[" "$conf"; then
          sudo sed -i '/env = \[/a \ \ "CODER_AGENT_URL=${local.coder_server_url}",' "$conf"
        elif grep -q "\[containers\]" "$conf"; then
          sudo sed -i '/\[containers\]/a env = [\n  "CODER_AGENT_URL=${local.coder_server_url}",\n]' "$conf"
        fi
      fi
    done

    # Trigger local rootless-in-rootless Podman engine socket activation if the platform supports it
    if [ -f "/usr/local/bin/init-local-podman.sh" ]; then
      echo "Local Podman helper script discovered. Starting system engine..."
      /usr/local/bin/init-local-podman.sh
    fi

    # If desktop environment is enabled, write KasmVNC config to the user's home config
    if [ "$${INSTALL_DE}" = "true" ]; then
      echo "Writing KasmVNC config to $HOME/.vnc/kasmvnc.yaml"
      mkdir -p "$HOME/.vnc"
      cat > "$HOME/.vnc/kasmvnc.yaml" <<'YAML'
network:
  protocol: http
  interface: 127.0.0.1
  websocket_port: 6800
  ssl:
    require_ssl: false
    pem_certificate:
    pem_key:
  udp:
    public_ip: 127.0.0.1

desktop:
  gpu:
    hw3d: true
    drinode: /dev/dri/renderD128
YAML
    fi

    export MISE_DATA_DIR="/opt/mise/data"
    export MISE_CACHE_DIR="/opt/mise/cache"
    export PATH="/opt/mise/data/shims:$HOME/.local/bin:$PATH"
    export CODER_AGENT_URL="${local.coder_server_url}"

    # Now start the Coder agent (which will connect and then run startup_script)
    exec bash -c '${replace(replace(replace(coder_agent.main[count.index].init_script, "${trimsuffix(data.coder_workspace.me.access_url, "/")}/", local.coder_server_url), trimsuffix(data.coder_workspace.me.access_url, "/"), trimsuffix(local.coder_server_url, "/")), "/https?:\\/\\/(localhost|127\\.0\\.0\\.1):[0-9]+/", trimsuffix(local.coder_server_url, "/"))}'
  EOT
  ]

  env = [
    "CODER_AGENT_TOKEN=${coder_agent.main[count.index].token}",
    "CODER_AGENT_URL=${local.coder_server_url}",
    "INSTALL_DE=${data.coder_parameter.install_de.value}",
    "MISE_DATA_DIR=/opt/mise/data",
    "MISE_CACHE_DIR=/opt/mise/cache"
  ]


  volumes {
    container_path  = "/home/coder"
    volume_name     = docker_volume.home_volume.name
    selinux_relabel = data.coder_parameter.enable_devcontainer.value == "true" ? "z" : "Z"
  }

  volumes {
    container_path  = "/workspaces"
    volume_name     = docker_volume.workspaces_volume.name
    selinux_relabel = data.coder_parameter.enable_devcontainer.value == "true" ? "z" : "Z"
  }

  # Mount shared Mise tools and plugins across workspaces
  volumes {
    volume_name     = "shared_mise_data"
    container_path  = "/opt/mise/data"
    selinux_relabel = "z"
  }

  # Mount shared Mise download cache across workspaces
  volumes {
    volume_name     = "shared_mise_cache"
    container_path  = "/opt/mise/cache"
    selinux_relabel = "z"
  }

  # Mount the workspace-specific Podman cache named volume directly into Podman's local rootless storage path
  # This isolates image cache storage uniquely per workspace while enabling full read-write speed.
  dynamic "volumes" {
    for_each = data.coder_parameter.enable_devcontainer.value == "true" ? [1] : []
    content {
      volume_name     = docker_volume.podman_cache.name
      container_path  = "/home/coder/.local/share/containers"
      read_only       = false
      selinux_relabel = "z"
    }
  }

  dynamic "volumes" {
    for_each = data.coder_parameter.enable_devcontainer.value == "true" ? [1] : []
    content {
      container_path  = "/var/lib/containers"
      volume_name     = docker_volume.podman_storage.name
      selinux_relabel = "z"
    }
  }

  dynamic "devices" {
    for_each = local.device_list
    content {
      host_path      = devices.value
      container_path = devices.value
      permissions    = "rwm"
    }
  }

  restart = "unless-stopped"

  labels {
    label = "coder.owner"
    value = data.coder_workspace_owner.me.name
  }
  labels {
    label = "coder.owner_id"
    value = data.coder_workspace_owner.me.id
  }
  labels {
    label = "coder.workspace_id"
    value = data.coder_workspace.me.id
  }
  labels {
    label = "coder.workspace_name"
    value = data.coder_workspace.me.name
  }
}

resource "coder_devcontainer" "devcontainer" {
  count            = (data.coder_workspace.me.start_count > 0 && data.coder_parameter.enable_devcontainer.value == "true") ? data.coder_workspace.me.start_count : 0
  agent_id         = coder_agent.main[count.index].id
  workspace_folder = local.workdir
}

module "code-server-subagent" {
  count      = (data.coder_workspace.me.start_count > 0 && data.coder_parameter.enable_devcontainer.value == "true") ? 1 : 0
  source     = "registry.coder.com/coder/code-server/coder"
  version    = "~> 1.0"
  folder     = local.workdir
  extensions = ["catppuccin.catppuccin-vsc-icons", "github.vscode-pull-request-github", "catppuccin.catppuccin-vsc"]

  open_in = "tab"
  slug    = "code-server-devcontainer"
  port    = "13331"

  settings = {
    "git.autofetch" : true,
    "git.enableSmartCommit" : true,
    "git.confirmSync" : false,
    "workbench.iconTheme" : "catppuccin-mocha",
    "workbench.colorTheme" : "Catppuccin Mocha"
  }

  subdomain = true
  agent_id  = coder_devcontainer.devcontainer[count.index].subagent_id
  order     = 1
}