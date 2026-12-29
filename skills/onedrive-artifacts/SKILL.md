---
name: onedrive-artifacts
description: Workflow for reading the school OneDrive reference mount safely and writing all drafts, edited copies, and deliverables to the writable artifacts OneDrive folder.
---

# OneDrive Reference & Artifacts Workflow

This workspace separates **read-only OneDrive reference files** from a **writable OneDrive `artifacts` folder** so AI agents can collaborate on school work without any risk of deleting or overwriting original files.

## Default Paths

- **Read-only reference mount(s):** Listed in `$ONEDRIVE_MOUNTS` (newline-separated container paths; defaults to `/workspaces/<share>[/<subpath>]`, backed by `/mnt/onedrive/<share>` on the host — e.g. `/mnt/onedrive/school`, mounted `ro`)
- **Writable artifacts mount(s):** Listed in `$ONEDRIVE_ARTIFACTS_MOUNTS` (newline-separated container paths; defaults to `/workspaces/<share>[/<subpath>]`, backed by `/mnt/onedrive/<share>` on the host — e.g. `/mnt/onedrive/school-artifacts`, mounted `rw` only when explicitly specified with `:rw`). `$ONEDRIVE_ARTIFACTS_DIR` points to the first mounted writable artifacts path when present.

If either env var is empty or the path does not exist in the current workspace, check the workspace directory listing or ask the user which paths are mounted before reading or writing.

## Core Rules

1. **Treat OneDrive reference files as strictly read-only.**
   - Never try to edit, rename, move, chmod, or delete anything under `$ONEDRIVE_MOUNTS` (e.g., `/mnt/onedrive/...`).
   - Do not use `sudo` or try to remount anything.

2. **Use copy-on-edit for any requested modification.**
   - When asked to edit, annotate, reformat, or update a file from the read-only reference mount, copy it into `$ONEDRIVE_ARTIFACTS_DIR/<module-or-project>/<YYYY-MM-DD>-<short-task>/` first, preserving the filename (or adding a clear suffix like `-draft` or `-v2`).
   - Edit **only** the copy inside `$ONEDRIVE_ARTIFACTS_DIR`.
   - In your reply, clearly state that the original in the read-only reference mount was left untouched and give the exact path in `$ONEDRIVE_ARTIFACTS_DIR` for the user to review and manually move into place.

3. **Respect existing files in `$ONEDRIVE_ARTIFACTS_DIR`.**
   - Do not delete, truncate, or overwrite unrelated existing files or previous task folders in `$ONEDRIVE_ARTIFACTS_DIR` without explicit user confirmation.
   - Prefer creating a new subfolder or versioned filename over overwriting prior drafts.

4. **Protect VM disk space and OneDrive sync quota.**
   - The underlying Windows VM disk is compact (40 GB) and everything in `$ONEDRIVE_ARTIFACTS_DIR` syncs to OneDrive.
   - **Never** create `node_modules/`, `.venv/`, virtual environments, build caches (`target/`, `dist/`, `__pycache__/`), raw large datasets, model weights, or huge temporary logs inside `$ONEDRIVE_ARTIFACTS_DIR`.
   - Keep heavy development, compilation, and temporary files on the local Coder workspace disk, and write only final deliverables, reports, docs, slides, or small source snapshots into `$ONEDRIVE_ARTIFACTS_DIR`.

5. **Never store secrets in `$ONEDRIVE_ARTIFACTS_DIR`.**
   - Everything written to `$ONEDRIVE_ARTIFACTS_DIR` syncs to the cloud. Never copy `.env` files, API keys, tokens, SSH keys, or credentials into it.

## Output Convention

When creating a non-trivial deliverable folder under `$ONEDRIVE_ARTIFACTS_DIR/<module-or-project>/<YYYY-MM-DD>-<short-task>/`, include a concise `NOTES.md` (and summarize the same in your final message) with:
- **Source files read** from the read-only reference mount
- **Files created/modified** in `$ONEDRIVE_ARTIFACTS_DIR`
- **Suggested destination** in OneDrive if the user decides to promote the output
- **Open items / manual checks** (e.g., verify formatting in Word/PowerPoint, run against live data)
