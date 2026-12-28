output "script_id" {
  description = "ID of the Antigravity startup script."
  value       = coder_script.antigravity.id
}

output "app_id" {
  description = "ID of the Antigravity CLI app."
  value       = coder_app.antigravity_cli.id
}

output "app_slug" {
  description = "Slug of the Antigravity CLI app."
  value       = coder_app.antigravity_cli.slug
}
