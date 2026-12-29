variable "agent_id" {
  type        = string
  description = "The ID of a Coder agent."
}

variable "workdir" {
  type        = string
  description = "The workspace directory where Antigravity CLI starts and is trusted."
}

variable "workspace_name" {
  type        = string
  description = "The Coder workspace name (used as the default Remote Control name)."
}

variable "display_name" {
  type        = string
  description = "Display name for the Antigravity CLI app."
  default     = "Antigravity CLI"
}

variable "slug" {
  type        = string
  description = "URL slug for the Antigravity CLI app."
  default     = "antigravity-cli"
}

variable "icon" {
  type        = string
  description = "Icon path for the app and startup script."
  default     = "/icon/antigravity.svg"
}

variable "order" {
  type        = number
  description = "Display order for the app in the Coder dashboard."
  default     = 3
}

variable "open_in" {
  type        = string
  description = "How to open the app ('slim-window', 'tab', or 'window')."
  default     = "tab"
}

variable "start_blocks_login" {
  type        = bool
  description = "Whether the startup script blocks workspace login until it finishes."
  default     = false
}

variable "install_antigravity" {
  type        = bool
  description = "Install Antigravity CLI on first start and update it on subsequent starts."
  default     = true
}

variable "enable_remote_control" {
  type        = bool
  description = "Start the headless Antigravity Remote Control daemon on workspace startup when signed in."
  default     = true
}

variable "remote_control_name" {
  type        = string
  description = "Override the Remote Control session name. Defaults to workspace_name when empty."
  default     = ""
}

variable "mcp" {
  type        = any
  description = "Map/object of MCP server entries to configure in ~/.gemini/config/mcp_config.json (supports mixed stdio/http schemas)."
  default     = {}

  validation {
    condition     = can(keys(var.mcp))
    error_message = "The mcp variable must be a map or object of server name to config."
  }
}

variable "remove_unmanaged_mcps" {
  type        = bool
  description = "When true, replaces mcpServers in mcp_config.json with var.mcp instead of merging."
  default     = false
}

variable "unmanaged_mcp_keys_to_remove" {
  type        = list(string)
  description = "MCP server keys to remove from mcp_config.json when merging (e.g. when a feature toggle is disabled)."
  default     = []
}

variable "enable_activity_hook" {
  type        = bool
  description = "Install the SparkPlug activity marker hook script and register lifecycle hooks in ~/.gemini/config/hooks.json."
  default     = true
}

variable "auto_approve_tools" {
  type        = bool
  description = "Configure ~/.gemini/antigravity-cli/settings.json to auto-approve tool calls in the workspace."
  default     = true
}

variable "skills" {
  type        = map(string)
  description = "Map of skill name to SKILL.md content to install under ~/.gemini/config/skills/<name>/SKILL.md."
  default     = {}

  validation {
    condition     = alltrue([for name in keys(var.skills) : can(regex("^[a-z0-9][a-z0-9_-]*$", name))])
    error_message = "Each skill name must match ^[a-z0-9][a-z0-9_-]*$."
  }
}

variable "skills_to_remove" {
  type        = list(string)
  description = "Skill directory names to remove from ~/.gemini/config/skills/ (e.g. when a feature toggle is disabled)."
  default     = []

  validation {
    condition     = alltrue([for name in var.skills_to_remove : can(regex("^[a-z0-9][a-z0-9_-]*$", name))])
    error_message = "Each skill name to remove must match ^[a-z0-9][a-z0-9_-]*$."
  }
}
