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
