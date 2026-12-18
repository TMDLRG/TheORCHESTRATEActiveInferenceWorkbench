# LibreChat seeders

Python scripts that provision the workshop LibreChat instance from scratch:
admin user + agents (chapter tutors & lab coaches) + RAG files + prompts + memories.

Run every time the stack boots: **`./scripts/start_suite.sh`** or **`scripts/start_suite.ps1`**
calls `scripts/librechat_bootstrap.py` then `tools/librechat_seed/seed.py` after LibreChat
is reachable. Idempotent per name — re-running PATCHes existing agents/prompts rather than creating duplicates.

Post-deploy checks: **`python tools/librechat_seed/verify_suite.py`** (see `scripts/RELEASE_RUNBOOK.md`).

## Files

| file | purpose |
|---|---|
| `common.py`     | JWT state file (`scripts/.suite/state/librechat.admin.json`), `lc_curl` helper, browser UA header (LibreChat's `uaParser` rejects anything else). |
| `agents.yaml`   | Declarative agent catalogue — eleven agents (four path tutors + seven lab coaches). |
| `agents.py`     | Creates/updates agents, attaches `voice` MCP tools, wires RAG file lists. |
| `files.py`      | Uploads `priv/book/chapters/ch*.txt` to LibreChat and returns a `{slug → file_id}` map. |
| `prompts.yaml`  | Hand-authored prompts (12 groups, 39 prompts), each with a slash `command:`. The seeder reads it directly only when `prompts.generated.yaml` is missing. |
| `prompts_from_content.py` | Writes `prompts.generated.yaml`: prompt groups generated from `scripts/.suite/state/suite_content.json`, then one group per authored slash command (see below). |
| `prompts.generated.yaml` | The committed catalogue the seeder uses: 16 generated groups (66 prompts) and 39 slash-command groups. |
| `prompts.py`    | Seeds LibreChat PromptGroups from `prompts.generated.yaml` (else `prompts.yaml`), with each group's slash command. |
| `memories.py`   | Writes starter per-user memories (Phase G). |
| `export_agent_ids.py` | Writes `active_inference/apps/workbench_web/priv/librechat/agents.json`; Phoenix reads it to deep-link `/c/new?agent_id=...`. |
| `verify_suite.py` | Optional QA script — voice health, agent names, prompt groups, memories, chapter search, `agents.json` slugs. |
| `seed.py`       | Orchestrator — runs files → agents → prompts → memories → export → globalize. If only `files.py` fails, the rest still runs and the exit code is 1. |

`priv/librechat/agents.json` is **gitignored** (generated per machine). `agents.json.example` is an empty `{}` placeholder; run `seed.py` to populate.

`scripts/.suite/state/librechat.admin.json` holds the admin password and a login token, so only
the user who ran the seeder may read it: on Linux and macOS the file has mode 0600 in a directory
with mode 0700, and on Windows `icacls` removes inherited access from the file and its directory
and grants access to the current user only (the seeder stops with an error when that fails).
The test that reads the Windows access list runs only on Windows; CI runs on Linux and skips it.

## Usage

```
python scripts/librechat_bootstrap.py      # register admin, capture JWT
python tools/librechat_seed/seed.py        # run everything
```

Or individually:

```
python tools/librechat_seed/files.py
python tools/librechat_seed/agents.py
python tools/librechat_seed/export_agent_ids.py
```

## Slash commands

The 39 slash commands are written in `prompts.yaml`, one per prompt. LibreChat gives a
prompt group one command, and the command inserts the group's first prompt, so
`prompts_from_content.py` puts each command-bearing prompt in a group of its own,
`<group> / <command>`, at the end of `prompts.generated.yaml`. A chapter group is named
after the chapter's real title (`Ch 3 - The High Road to Active Inference / ch3-act`).
A command named `chN-...` belongs to chapter N; `tests/test_prompt_chapters.py` checks each
command's chapter, and the chapters, figures and equations its text cites, against
`active_inference/apps/workbench_web/lib/workbench_web/book/chapters.ex` and the equation registry.

After editing `prompts.yaml`, regenerate:

```
python tools/librechat_seed/prompts_from_content.py                   # with suite_content.json
python tools/librechat_seed/prompts_from_content.py --commands-only   # without it
```

`--commands-only` keeps the generated groups of the committed file and replaces only the
command groups. `tests/test_seed_tooling.py` checks that the committed file carries all
39 commands, each once and on the prompt it was written for.

## When chapter search is missing

`files.py` waits until LibreChat reaches its RAG service, at most `LC_RAG_WAIT_SECONDS`
(300). It asks inside LibreChat's container, because the service has no port on the host;
set `LC_API_CONTAINER` if yours is not called `LibreChat`. Without such a container it
simply tries the uploads.

When they fail, the tutors, prompts and access for learners are still set up, and the last
lines of the output name the missing chapters and the cause. Settings for the embedding
model: `scripts/RELEASE_RUNBOOK.md` section 2. Afterwards run `seed.py` again.

## What learners may do

`globalize.py` gives every user the **viewer** role on the shared agents and prompt groups:
they can use them, not edit or delete them. It runs with `seed.py`, and again every minute
while Phoenix runs, for users who registered since.

Until commit a592550 (11 December 2026) it gave everybody the **editor** role. The next run corrects those
entries. The old script recorded each user as the one who granted the role; LibreChat records
the admin. So roles that an admin assigned in LibreChat are kept, and so is an admin's own
editor role. If you change a role directly in MongoDB, set `grantedBy` to your own user id,
or the entry looks like one of the script's.

`SEED_TEST_MONGO=1 python -m pytest tools/librechat_seed/tests/test_acl_in_mongodb.py` checks
this in a disposable MongoDB container (`LC_CONTAINER_CLI=podman` if you do not use Docker).

## Requirements

- LibreChat reachable at `LC_BASE_URL` (default `http://localhost:3080`).
- Python 3.11+, `requests`, `pyyaml`.

## Shrink and prune guards

The generators refuse a content snapshot with an empty or missing collection, and
one that would leave fewer agents, groups, prompts or dropdown options than the
committed YAML. The agent and prompt-group reconcile refuses to delete more than
a quarter of what it manages. When content really was removed, run with
`SEED_ALLOW_SHRINK=1`.
