# Kepo

A configurable Pumble agent runtime with Socket Mode events, conversation routing,
attachments, persistent sessions, structured reminders and a durable action queue.
The runtime uses the Codex CLI for model turns and Python, Bash and Node.js for orchestration.

This repository contains runtime code, synthetic tests and neutral templates.
Deployment instructions, identities, credentials, memory and conversation history
are local data and must stay outside version control. This repository starts with
fresh Git history and contains no production configuration.

## Requirements

Linux, Python 3.10+, Node.js 22+ with global WebSocket support, Bash, flock,
GNU coreutils, Git, the GitHub CLI and the authenticated Codex CLI.
Remote deployment also requires SSH and rsync. PDF generation uses Python's
`markdown` package and LibreOffice. Image conversions require ImageMagick.

## Local setup

```bash
git clone <repository-url> "$HOME/kepo"
cd "$HOME/kepo"
./scripts/init-context.sh
```

Edit the ignored `vigia.env` with your own Pumble app credentials,
`ADMIN_USER_ID`, `KEPO_ALLOWED_DM_IDS` and model settings. Values use plain
`KEY=value` lines without shell quotes. Customize the ignored `AGENTS.md`,
`CLAUDE.md`, `mission.md`, `memory.md` and `threads.md` for your deployment.
The templates contain no real people or workspace data. Keep `AGENTS.md` and
`CLAUDE.md` consistent when changing your agent's instructions.

`MISSION` defaults to `~/kepo`. When using a different runtime directory,
copy the code there and export `MISSION` as its absolute path. The initialization
script accepts `MISSION` and preserves existing local files.

DM permissions are shared by the message handler and the action worker.
Only the configured administrator and the comma-separated IDs in
`KEPO_ALLOWED_DM_IDS` are allowed. An empty configuration grants no DM access.
Channel membership is discovered from the connected Pumble account.
Set `KEPO_REPOSITORIES` to the GitHub repositories your heartbeat should inspect.
`KEPO_TIMEZONE` defaults to UTC and accepts IANA timezone names.

## Runtime components

- `kepo-socket.js`: Socket Mode listener, event dispatch and reconnects.
- `vigia.sh`, `vigia-loop.sh`: conversation handling and recovery polling.
- `kepo_routing.py`: current-message selection, attachments and recent context.
- `kepo_actions.py`, `kepo_action_worker.py`, `pm.sh`: durable actions, retries,
  delivery reconciliation and scheduling.
- `kepo_reminders.py`, `vigia-heartbeat.sh`: structured commitments and reminders.
- `kepo_policy.py`: configurable DM permissions.
- `pumble-app-api.py`: Pumble API adapter.
- `run-codex.sh`: model routing, sessions and structured output.
- Digest, file-sharing and PDF scripts provide optional supporting tools.

The runner retains the original unattended Codex execution mode, which bypasses
interactive approvals and sandboxing. Run it under a dedicated account with
access limited to the resources you intend to let the agent operate.

## Services and deployment

The `systemd/` files are **user-service templates** for `~/kepo`.
Install them under `~/.config/systemd/user/`, run `systemctl --user daemon-reload`
and start `kepo-actions.service`, `kepo-socket.service` and `vigia.service`.
Schedule `vigia-heartbeat.sh` separately using your own scheduler if needed.

For an existing initialized remote runtime:

```bash
KEPO_HOST=your-ssh-host KEPO_DEST=/absolute/runtime/path \
  KEPO_DEPLOY_DRY_RUN=1 ./scripts/deploy-mint.sh
```

Remove `KEPO_DEPLOY_DRY_RUN=1` to deploy. The helper preserves private context,
credentials and state, validates the staged code, backs up overwritten files,
renders the user units for the target path and restarts the runtime services.
It never deletes runtime files.

File-link sharing is optional: configure your own `FILES_BASE_URL` and run
`fileserver.py` behind an appropriate proxy. Anyone with a generated link can
read that file; do not publish confidential files through this helper.

## Verification

```bash
./scripts/check.sh
```

Tests use synthetic identities and fake API/model adapters. They do not send
messages or start production services. `scripts/check-public.py` checks the
tracked publication boundary. Run a secret scanner such as Gitleaks before
publishing changes; automated scans cannot classify every sensitive sentence.
There are no GitHub Actions workflows in this repository.

Production credentials, live Pumble behavior and remote deployment must be
validated in your own environment.

## License

MIT. See `LICENSE`.
