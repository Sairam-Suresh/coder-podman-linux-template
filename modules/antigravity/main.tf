terraform {
  required_providers {
    coder = {
      source = "coder/coder"
    }
  }
}

locals {
  remote_control_name                  = var.remote_control_name != "" ? var.remote_control_name : var.workspace_name
  mcp_servers_b64                      = base64encode(jsonencode(var.mcp))
  mcp_remove_keys_b64                  = base64encode(jsonencode(var.unmanaged_mcp_keys_to_remove))
  skills_b64                           = base64encode(jsonencode(var.skills))
  skills_to_remove_b64                 = base64encode(jsonencode(var.skills_to_remove))
  antigravity_activity_hook_script_b64 = filebase64("${path.module}/scripts/sparkplug-activity-marker.sh")
  script_display_name                  = var.enable_remote_control ? "${var.display_name} & Remote Control" : var.display_name
}

resource "coder_script" "antigravity" {
  agent_id           = var.agent_id
  display_name       = local.script_display_name
  icon               = var.icon
  run_on_start       = true
  start_blocks_login = var.start_blocks_login
  script = templatefile("${path.module}/scripts/antigravity-setup.sh.tftpl", {
    install_antigravity                  = var.install_antigravity
    enable_remote_control                = var.enable_remote_control
    remote_control_name                  = local.remote_control_name
    mcp_servers_b64                      = local.mcp_servers_b64
    remove_unmanaged_mcps                = var.remove_unmanaged_mcps
    mcp_remove_keys_b64                  = local.mcp_remove_keys_b64
    enable_activity_hook                 = var.enable_activity_hook
    antigravity_activity_hook_script_b64 = local.antigravity_activity_hook_script_b64
    auto_approve_tools                   = var.auto_approve_tools
    skills_b64                           = local.skills_b64
    skills_to_remove_b64                 = local.skills_to_remove_b64
    workdir                              = var.workdir
  })
}

resource "coder_app" "antigravity_cli" {
  agent_id     = var.agent_id
  slug         = var.slug
  display_name = var.display_name
  icon         = var.icon
  order        = var.order
  open_in      = var.open_in
  command = templatefile("${path.module}/scripts/antigravity-cli.sh.tftpl", {
    install_antigravity   = var.install_antigravity
    enable_remote_control = var.enable_remote_control
    remote_control_name   = local.remote_control_name
    workdir               = var.workdir
  })
}
