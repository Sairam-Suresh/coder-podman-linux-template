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

  # Derived feature flags from consolidated Coder parameters
  enable_git_clone    = data.coder_parameter.workspace_source.value == "git"
  install_de          = contains(["desktop", "desktop-podman"], data.coder_parameter.workspace_environment.value)
  enable_devcontainer = contains(["cli-podman", "desktop-podman"], data.coder_parameter.workspace_environment.value)

  selected_features = try(jsondecode(data.coder_parameter.workspace_features.value), [])

  trusted                    = data.coder_parameter.trusted.value == "true"
  enable_gpu                 = local.install_de ? true : contains(local.selected_features, "gpu")
  enable_kvm                 = contains(local.selected_features, "kvm")
  onedrive_ro_enabled        = contains(local.selected_features, "onedrive_ro")
  onedrive_artifacts_enabled = contains(local.selected_features, "onedrive_rw")

  # Calculate the working directory based on workspace source
  folder_name = local.enable_git_clone ? replace(basename(try(data.coder_parameter.repo_url[0].value, "")), "/\\.git$/", "") : try(data.coder_parameter.manual_folder_name[0].value, "")
  workdir     = "/workspaces/${local.folder_name}"

  # Select container image dynamically across the 4 workspace combinations
  container_image = (
    data.coder_parameter.workspace_environment.value == "desktop-podman" ? docker_image.workspace_desktop_podman.image_id : (
      data.coder_parameter.workspace_environment.value == "desktop" ? docker_image.workspace_desktop.image_id : (
        data.coder_parameter.workspace_environment.value == "cli-podman" ? docker_image.workspace_podman.image_id : docker_image.workspace.image_id
      )
    )
  )

  # Compile standard hardware devices to mount
  gpu_devices  = local.enable_gpu ? ["/dev/dri/card1", "/dev/dri/renderD128"] : []
  kvm_devices  = local.enable_kvm ? ["/dev/kvm"] : []
  fuse_devices = local.enable_devcontainer ? ["/dev/fuse"] : []

  # Combine all required devices cleanly
  device_list = concat(local.gpu_devices, local.kvm_devices, local.fuse_devices)

  # Host paths mounted by win11-onedrive-vm (container_file_t, uid/gid mapped to rootless Podman user)
  onedrive_host_root  = "/mnt/school-onedrive"
  artifacts_host_root = "/mnt/school-artifacts"

  onedrive_forbidden_targets = [
    "/", "/bin", "/boot", "/dev", "/etc", "/home", "/home/coder",
    "/lib", "/lib64", "/mnt", "/opt", "/proc", "/root", "/run",
    "/sbin", "/sys", "/tmp", "/usr", "/var", "/workspaces"
  ]

  onedrive_mounts_json_valid           = !local.onedrive_ro_enabled ? true : can(jsondecode(data.coder_parameter.onedrive_mounts.value))
  onedrive_artifacts_mounts_json_valid = !local.onedrive_artifacts_enabled ? true : can(jsondecode(data.coder_parameter.onedrive_artifacts_mounts.value))

  onedrive_raw_entries = local.onedrive_ro_enabled && local.onedrive_mounts_json_valid ? [
    for raw in jsondecode(data.coder_parameter.onedrive_mounts.value) : trimspace(raw)
    if trimspace(raw) != ""
  ] : []

  onedrive_artifacts_raw_entries = local.onedrive_artifacts_enabled && local.onedrive_artifacts_mounts_json_valid ? [
    for raw in jsondecode(data.coder_parameter.onedrive_artifacts_mounts.value) : trimspace(raw)
    if trimspace(raw) != ""
  ] : []

  onedrive_parsed_entries = [
    for entry in local.onedrive_raw_entries : {
      raw             = entry
      parts           = split(":", entry)
      subpath         = trimsuffix(trimprefix(trimspace(split(":", entry)[0]), "/"), "/")
      explicit_target = length(split(":", entry)) == 2 ? trimspace(split(":", entry)[1]) : ""
    }
  ]

  onedrive_artifacts_parsed_entries = [
    for entry in local.onedrive_artifacts_raw_entries : {
      raw             = entry
      parts           = split(":", entry)
      subpath         = trimsuffix(trimprefix(trimspace(split(":", entry)[0]), "/"), "/")
      explicit_target = length(split(":", entry)) == 2 ? trimspace(split(":", entry)[1]) : ""
    }
  ]

  onedrive_mount_specs = [
    for item in local.onedrive_parsed_entries : {
      host_path = (
        item.subpath == "" || item.subpath == "."
        ? local.onedrive_host_root
        : "${local.onedrive_host_root}/${item.subpath}"
      )
      container_path = (
        item.explicit_target != ""
        ? (item.explicit_target == "/" ? "/" : trimsuffix(item.explicit_target, "/"))
        : (
          item.subpath == "" || item.subpath == "."
          ? "/mnt/onedrive"
          : "/mnt/onedrive/${item.subpath}"
        )
      )
      read_only = true
    }
  ]

  onedrive_artifacts_mount_specs = [
    for item in local.onedrive_artifacts_parsed_entries : {
      host_path = (
        item.subpath == "" || item.subpath == "."
        ? local.artifacts_host_root
        : "${local.artifacts_host_root}/${item.subpath}"
      )
      container_path = (
        item.explicit_target != ""
        ? (item.explicit_target == "/" ? "/" : trimsuffix(item.explicit_target, "/"))
        : (
          item.subpath == "" || item.subpath == "."
          ? "/mnt/artifacts"
          : "/mnt/artifacts/${item.subpath}"
        )
      )
      read_only = false
    }
  ]

  all_onedrive_parsed_entries = concat(local.onedrive_parsed_entries, local.onedrive_artifacts_parsed_entries)
  all_onedrive_mount_specs    = concat(local.onedrive_mount_specs, local.onedrive_artifacts_mount_specs)

  onedrive_entries_valid = alltrue([
    for item in local.all_onedrive_parsed_entries : (
      length(item.parts) <= 2 &&
      !can(regex("(^|/)\\.\\.($|/)", item.subpath)) &&
      (
        length(item.parts) == 1 || (
          item.explicit_target != "" &&
          startswith(item.explicit_target, "/") &&
          !can(regex("(^|/)\\.\\.($|/)", item.explicit_target))
        )
      )
    )
  ])

  onedrive_targets_valid = alltrue([
    for spec in local.all_onedrive_mount_specs : (
      startswith(spec.container_path, "/") &&
      !contains(local.onedrive_forbidden_targets, spec.container_path) &&
      !startswith(spec.container_path, "/etc/") &&
      !startswith(spec.container_path, "/proc/") &&
      !startswith(spec.container_path, "/sys/") &&
      !startswith(spec.container_path, "/dev/")
    )
  ])

  onedrive_targets_unique = length(distinct([for spec in local.all_onedrive_mount_specs : spec.container_path])) == length(local.all_onedrive_mount_specs)
}

data "coder_parameter" "workspace_source" {
  type         = "string"
  form_type    = "radio"
  name         = "workspace_source"
  display_name = "Workspace Source"
  description  = "Start with an empty folder or clone a Git repository into /workspaces."
  default      = "local"
  order        = 1

  option {
    name        = "Empty folder"
    value       = "local"
    description = "Create a new folder in /workspaces."
    icon        = "/icon/folder.svg"
  }

  option {
    name        = "Clone Git repo"
    value       = "git"
    description = "Clone a repository into /workspaces on creation."
    icon        = "/icon/git.svg"
  }
}

data "coder_parameter" "manual_folder_name" {
  count        = local.enable_git_clone ? 0 : 1
  type         = "string"
  form_type    = "input"
  name         = "manual_folder_name"
  display_name = "Folder Name"
  description  = "Folder name to create inside /workspaces."
  default      = "my-workspace"
  order        = 2
}

data "coder_parameter" "repo_url" {
  count        = local.enable_git_clone ? 1 : 0
  type         = "string"
  form_type    = "input"
  name         = "repo_url"
  display_name = "Git Repository URL"
  description  = "Repository URL to clone into /workspaces."
  default      = "https://github.com/coder/coder"
  order        = 2
}

data "coder_parameter" "workspace_environment" {
  type         = "string"
  form_type    = "radio"
  name         = "workspace_environment"
  display_name = "Environment"
  description  = "Select the workspace runtime image (CLI or Desktop, optionally with nested Podman)."
  default      = "cli"
  mutable      = true
  order        = 3

  option {
    name        = "CLI"
    value       = "cli"
    description = "Lightweight terminal workspace."
    icon        = "/icon/terminal.svg"
  }

  option {
    name        = "CLI + Devcontainers"
    value       = "cli-podman"
    description = "Terminal workspace with nested rootless Podman."
    icon        = "/icon/docker.svg"
  }

  option {
    name        = "Desktop (GUI)"
    value       = "desktop"
    description = "XFCE, KasmVNC, Chrome, and GPU acceleration."
    icon        = "/icon/desktop.svg"
  }

  option {
    name        = "Desktop + Devcontainers"
    value       = "desktop-podman"
    description = "GUI desktop with GPU and nested rootless Podman."
    icon        = "/icon/desktop.svg"
  }
}

data "coder_parameter" "trusted" {
  type         = "bool"
  form_type    = "checkbox"
  name         = "trusted"
  display_name = "Trusted Workspace"
  description  = "Auto-trust this workspace folder in mise and add it to code-server's trusted paths."
  default      = "false"
  mutable      = true
  order        = 4
}

data "coder_parameter" "workspace_features" {
  type         = "list(string)"
  form_type    = "multi-select"
  name         = "workspace_features"
  display_name = "Features & Mounts"
  description  = "Enable optional devices and OneDrive CIFS mounts."
  default      = jsonencode([])
  mutable      = true
  order        = 5

  option {
    name        = "GPU Acceleration"
    value       = "gpu"
    description = "Mount /dev/dri/card1 & renderD128 (always on for Desktop)."
  }

  option {
    name        = "KVM Virtualization"
    value       = "kvm"
    description = "Mount /dev/kvm for nested QEMU/KVM."
  }

  option {
    name        = "OneDrive Reference (RO)"
    value       = "onedrive_ro"
    description = "Bind-mount subfolders from /mnt/school-onedrive read-only (requires VM running)."
  }

  option {
    name        = "OneDrive Artifacts (RW)"
    value       = "onedrive_rw"
    description = "Bind-mount subfolders from /mnt/school-artifacts read-write for agent outputs (requires VM running)."
  }
}

data "coder_parameter" "onedrive_mounts" {
  type         = "list(string)"
  form_type    = "tag-select"
  name         = "onedrive_mounts"
  display_name = "OneDrive Subfolder Mounts (RO)"
  description  = "Used when 'OneDrive Reference (RO)' is selected. Entries: 'subpath' (→ /mnt/onedrive/<subpath>) or 'subpath:/container/target'. Always forced read-only."
  default      = jsonencode([])
  mutable      = true
  order        = 6
}

data "coder_parameter" "onedrive_artifacts_mounts" {
  type         = "list(string)"
  form_type    = "tag-select"
  name         = "onedrive_artifacts_mounts"
  display_name = "OneDrive Artifacts Subfolder Mounts (RW)"
  description  = "Used when 'OneDrive Artifacts (RW)' is selected. Entries: 'subpath' (→ /mnt/artifacts/<subpath>), 'subpath:/container/target', or '.' for the artifacts root. Each subfolder must already exist under artifacts/ in OneDrive."
  default      = jsonencode([])
  mutable      = true
  order        = 7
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
  startup_script = templatefile("${path.module}/scripts/agent-startup.sh.tftpl", {
    enable_git_clone            = local.enable_git_clone ? "true" : "false"
    workdir                     = local.workdir
    trusted                     = local.trusted ? "true" : "false"
    code_server_keybindings_b64 = base64encode(file("${path.module}/code-server/keybindings.json"))
  })

  connection_timeout = 120

  env = {
    GIT_AUTHOR_NAME        = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL       = "${data.coder_workspace_owner.me.email}"
    GIT_COMMITTER_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL    = "${data.coder_workspace_owner.me.email}"
    DISPLAY                = ":1"
    MISE_DATA_DIR          = "/opt/mise/data"
    MISE_CACHE_DIR         = "/opt/mise/cache"
    CODER_AGENT_URL        = local.coder_server_url
    ONEDRIVE_MOUNTS           = join("\n", [for spec in local.onedrive_mount_specs : spec.container_path])
    ONEDRIVE_ARTIFACTS_MOUNTS = join("\n", [for spec in local.onedrive_artifacts_mount_specs : spec.container_path])
    ONEDRIVE_ARTIFACTS_DIR    = try(local.onedrive_artifacts_mount_specs[0].container_path, "")
  }

  metadata {
    display_name = "CPU Usage"
    key          = "0_cpu_usage"
    script       = "sudo \"$(command -v coder)\" stat cpu"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "RAM Usage"
    key          = "1_ram_usage"
    script       = "sudo \"$(command -v coder)\" stat mem"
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
    "workbench.colorTheme" : "Catppuccin Mocha",
    "window.commandCenter": false,
    "workbench.layoutControl.enabled": false,
    "workbench.statusBar.visible": false,
    "chat.disableAIFeatures": true
  }

  open_in   = "tab"
  subdomain = true
  agent_id  = coder_agent.main[count.index].id
  order     = 1
}

module "antigravity" {
  count          = data.coder_workspace.me.start_count
  source         = "./modules/antigravity"
  agent_id       = coder_agent.main[count.index].id
  workdir        = local.workdir
  workspace_name = data.coder_workspace.me.name
  order          = 3

  enable_remote_control = true

  mcp = merge(
    {
      github = {
        type = "http"
        url  = "https://api.githubcopilot.com/mcp/"
        headers = {
          Authorization = "Bearer ${data.coder_external_auth.github.access_token}"
        }
      }
    },
    local.install_de ? {
      desktop = {
        command = "/usr/local/bin/kasm-mcp"
        args    = []
      }
    } : {}
  )

  unmanaged_mcp_keys_to_remove = local.install_de ? [] : ["desktop"]

  skills = (local.onedrive_ro_enabled || local.onedrive_artifacts_enabled) ? {
    "onedrive-artifacts" = file("${path.module}/skills/onedrive-artifacts/SKILL.md")
  } : {}

  skills_to_remove = (local.onedrive_ro_enabled || local.onedrive_artifacts_enabled) ? [] : ["onedrive-artifacts"]
}

module "git-clone" {
  count    = (data.coder_workspace.me.start_count > 0 && local.enable_git_clone) ? 1 : 0
  source   = "registry.coder.com/coder/git-clone/coder"
  version  = "~> 1.0"
  agent_id = coder_agent.main[0].id
  url      = data.coder_parameter.repo_url[0].value
  base_dir = "/workspaces"
}

module "kasmvnc" {
  count               = (data.coder_workspace.me.start_count > 0 && local.install_de) ? 1 : 0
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

  security_opts = local.enable_devcontainer ? [
    "label:disable",
    "seccomp=unconfined",
    "unmask=all"
  ] : []

  capabilities {
    add = local.enable_devcontainer ? ["SYS_ADMIN", "SYS_PTRACE", "NET_ADMIN"] : ["NET_ADMIN"]
  }

  entrypoint = ["bash", "-c"]
  command = [templatefile("${path.module}/scripts/container-entrypoint.sh.tftpl", {
    coder_server_ip   = local.coder_server_ip
    coder_server_port = local.coder_server_port
    coder_server_url  = local.coder_server_url
    coder_init_script = replace(
      replace(
        replace(
          coder_agent.main[count.index].init_script,
          "${trimsuffix(data.coder_workspace.me.access_url, "/")}/",
          local.coder_server_url,
        ),
        trimsuffix(data.coder_workspace.me.access_url, "/"),
        trimsuffix(local.coder_server_url, "/"),
      ),
      "/https?:\\/\\/(localhost|127\\.0\\.0\\.1):[0-9]+/",
      trimsuffix(local.coder_server_url, "/"),
    )
  })]

  env = [
    "CODER_AGENT_TOKEN=${coder_agent.main[count.index].token}",
    "CODER_AGENT_URL=${local.coder_server_url}",
    "INSTALL_DE=${local.install_de ? "true" : "false"}",
    "MISE_DATA_DIR=/opt/mise/data",
    "MISE_CACHE_DIR=/opt/mise/cache"
  ]


  volumes {
    container_path  = "/home/coder"
    volume_name     = docker_volume.home_volume.name
    selinux_relabel = local.enable_devcontainer ? "z" : "Z"
  }

  volumes {
    container_path  = "/workspaces"
    volume_name     = docker_volume.workspaces_volume.name
    selinux_relabel = local.enable_devcontainer ? "z" : "Z"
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
    for_each = local.enable_devcontainer ? [1] : []
    content {
      volume_name     = docker_volume.podman_cache.name
      container_path  = "/home/coder/.local/share/containers"
      read_only       = false
      selinux_relabel = "z"
    }
  }

  dynamic "volumes" {
    for_each = local.enable_devcontainer ? [1] : []
    content {
      container_path  = "/var/lib/containers"
      volume_name     = docker_volume.podman_storage.name
      selinux_relabel = "z"
    }
  }

  # Read-only OneDrive reference mounts (omit selinux_relabel; host CIFS uses container_file_t)
  dynamic "volumes" {
    for_each = local.onedrive_mount_specs
    content {
      host_path      = volumes.value.host_path
      container_path = volumes.value.container_path
      read_only      = true
    }
  }

  # Writable OneDrive artifacts mounts (omit selinux_relabel; host CIFS uses container_file_t)
  dynamic "volumes" {
    for_each = local.onedrive_artifacts_mount_specs
    content {
      host_path      = volumes.value.host_path
      container_path = volumes.value.container_path
      read_only      = false
    }
  }

  lifecycle {
    precondition {
      condition     = local.onedrive_mounts_json_valid
      error_message = "onedrive_mounts must be a valid JSON list of strings."
    }
    precondition {
      condition     = local.onedrive_artifacts_mounts_json_valid
      error_message = "onedrive_artifacts_mounts must be a valid JSON list of strings."
    }
    precondition {
      condition     = local.onedrive_entries_valid
      error_message = "Each OneDrive mount entry (RO or artifacts RW) must be 'subpath' or 'subpath:/container/target' with no '..' segments or mode suffix."
    }
    precondition {
      condition     = local.onedrive_targets_valid
      error_message = "OneDrive mount target must be an absolute container path and cannot target system directories or root mount containers (e.g. '/', '/etc', '/workspaces', '/home/coder')."
    }
    precondition {
      condition     = local.onedrive_targets_unique
      error_message = "Each OneDrive mount entry (across both RO reference and RW artifacts mounts) must map to a unique container path."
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
  count            = (data.coder_workspace.me.start_count > 0 && local.enable_devcontainer) ? data.coder_workspace.me.start_count : 0
  agent_id         = coder_agent.main[count.index].id
  workspace_folder = local.workdir
}

module "code-server-subagent" {
  count      = (data.coder_workspace.me.start_count > 0 && local.enable_devcontainer) ? 1 : 0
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