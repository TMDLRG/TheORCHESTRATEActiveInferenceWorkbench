# LibreChat + workshop stack — release and promotion

Use this after merging to `master` or tagging a release. Aligns with [LIBRECHAT_EXTENSIONS_PLAN.md](../LIBRECHAT_EXTENSIONS_PLAN.md) §9 and the [librechat_seed README](../tools/librechat_seed/README.md).

## 1. Pin the revision

- Before tagging, run the copyright release gate from the repo root: `python scripts/release_gate.py`. Tag only if it prints `release gate: OK` and exits 0. If it prints a line that starts with `RELEASE GATE FAIL`, do not tag.
- Create an annotated tag (example: `v2026.04.19`) and record the commit SHA in release notes.

## 2. Sync configuration

- **LibreChat** is not part of this repository. On a new host, from the repo root (Docker with Compose v2 is required):

  ```bash
  git clone --depth 1 --branch v0.8.5-rc1 https://github.com/danny-avila/LibreChat Qwen3.6/librechat
  cp Qwen3.6/librechat/.env.example Qwen3.6/librechat/.env
  # Own secrets: LibreChat does not start with the published ones from the example.
  for s in CREDS_KEY:32 CREDS_IV:16 JWT_SECRET:32 JWT_REFRESH_SECRET:32 MEILI_MASTER_KEY:32; do
    sed -i.bak "s/^${s%:*}=.*/${s%:*}=$(openssl rand -hex "${s#*:}")/" Qwen3.6/librechat/.env
  done
  rm Qwen3.6/librechat/.env.bak
  # Chapter search: a small embedding model that runs on this computer's CPU.
  printf '%s\n' EMBEDDINGS_PROVIDER=huggingface EMBEDDINGS_MODEL=sentence-transformers/all-MiniLM-L6-v2 >> Qwen3.6/librechat/.env
  ```

  Without the last line the RAG service sends every chapter to OpenAI, which refuses it: the example has no key. To use OpenAI on purpose, set `EMBEDDINGS_PROVIDER=openai` and `RAG_OPENAI_API_KEY` instead. Choose before the first start: vectors of two different models do not mix in one database.

  Do this once. New secrets on an existing installation sign everybody out and make stored keys unreadable. See plan §10.1 (`ENDPOINTS=agents,custom`, agents capabilities), §10.2 (full RAG image + HuggingFace embeddings), §10.3 (seeder-friendly UA / ban settings for local workshop).
- **Phoenix** (required behind a TLS proxy or tunnel): Set `PHX_PUBLIC_ORIGIN` to the public base URL (no trailing slash). Without it cookies are not `Secure`, HSTS is off, and any address other than `https://PHX_HOST` is refused by `/live`, `/api/uber-help` and `/speech/*`. Also consider `PHX_FORCE_SSL` and `PHX_CLIENT_IP_HEADER` (see `.env.example`). It also makes sure the voice-autoplay bookmarklet on `/learn/voice-autoplay` loads the correct `/assets/voice-autoplay.js`.

## 3. Build and start Docker

`./scripts/start_suite.sh` (`start_suite.ps1` on Windows) does all of sections 3 to 5. The first start builds the voice image, which downloads about 5 GB.

By hand, from the repo root. The voice service is defined in the overlay `Qwen3.6/compose.librechat-workshop.yml`, so every command names both files:

```bash
source scripts/lib/suite_common.sh
ensure_voice_token scripts/.suite            # creates it once, then exports VOICE_API_TOKEN
prepare_librechat Qwen3.6/librechat 8090     # librechat.yaml and data-node/, if missing; 8090 = Qwen's port
cd Qwen3.6/librechat
docker compose -f docker-compose.yml -f ../compose.librechat-workshop.yml build voice
docker compose -f docker-compose.yml -f ../compose.librechat-workshop.yml up -d
```

Wait for LibreChat on `:3080`, voice HTTP on `:7712`, MCP SSE on `:7711`.

**Voice token (required, secure by default).** The voice service refuses to start without `VOICE_API_TOKEN` (and answers 503 if it is somehow run without one); `/speak`, `/voice/submit` and the MCP SSE need `Authorization: Bearer <token>`. `scripts/start_suite.sh|ps1` creates a random token once in `scripts/.suite/voice.token` (owner-only, gitignored), exports it to `docker compose` (voice + LibreChat containers) and to Phoenix, whose `/speech/*` proxy sends it. Compose refuses every command on these files while `VOICE_API_TOKEN` is unset. A `librechat.yaml` made from [`librechat.yaml.template`](../Qwen3.6/librechat.yaml.template) already sends it; an older one needs:

```yaml
mcpServers:
  voice:
    type: sse
    url: http://voice:7711/sse
    requiresOAuth: false   # else LibreChat takes the 401 for an OAuth server and loads no tools
    headers:
      Authorization: "Bearer ${VOICE_API_TOKEN}"
```

`VOICE_ALLOW_INSECURE=1` disables the check for local development only.

**Model key.** When Qwen runs with `QWEN_API_KEY` (start_qwen passes it to llama-server), export the same variable before `docker compose up`: the overlay hands it to LibreChat, and a `librechat.yaml` made from the template sends it (`apiKey: "${QWEN_API_KEY}"` on both Qwen endpoints). An older one has `apiKey: "none"` and gets 401 from a keyed server ("Upstream model error" in LibreChat).

Stop with `./scripts/stop_suite.sh` (or `stop_suite.ps1`). It ends with `Suite stopped.` only if nothing of the suite still runs; otherwise it says what does and exits 1.

## 4. Bootstrap and seed LibreChat (Mongo)

The suite launcher runs these automatically after LibreChat is reachable:

```bash
# From repo root (Python 3.11+)
python scripts/librechat_bootstrap.py
python tools/librechat_seed/seed.py
```

Or run `./scripts/start_suite.sh` (or `start_suite.ps1` on Windows), which includes the same steps.

The chapters go to LibreChat's RAG service, which starts later than LibreChat: on a new host it first downloads the embedding model. `seed.py` waits for it, at most 300 seconds (`LC_RAG_WAIT_SECONDS`). If chapter upload still fails, it sets up agents, prompts and access anyway, says `CHAPTER SEARCH IS MISSING` with the cause, and exits 1; the launcher repeats those lines. The tutors then answer, but cannot look up the text. Fix the cause and run `seed.py` again: it uploads what is missing and gives it to the tutors.

Seeding is idempotent: agents and prompts are updated by name; `export_agent_ids.py` writes `active_inference/apps/workbench_web/priv/librechat/agents.json` (gitignored; generated per environment).

## 5. Start Phoenix (and Qwen if used)

```bash
cd active_inference
MIX_ENV=dev PORT=4000 mix phx.server
```

`WorkbenchWeb.LibreChatAgents` reads `agents.json` from disk on each lookup; restart Phoenix after seeding if you run a **release** build that bakes `priv` at compile time.

## 6. Verification

Automated:

```bash
python tools/librechat_seed/verify_suite.py
```

Optional env: `LC_BASE_URL`, `VOICE_HTTP_URL`.

Manual (see plan §9):

- Learn hub → chapter → Full Chat → correct agent, starter prompt, RAG, voice tools.
- LibreChat Prompts library → seeded group (e.g. Bayes) with variables.
- Install bookmarklet from `/learn/voice-autoplay` (or TamperMonkey); trigger `speak~voice` and confirm audio after playback.

## 7. Troubleshooting

| Symptom | Check |
|--------|--------|
| No agents/prompts | `scripts/.suite/logs/librechat_seed.log`; re-run `seed.py` |
| `CHAPTER SEARCH IS MISSING` | The cause is in the same message. `docker logs rag_api`; the `EMBEDDINGS_` lines of `Qwen3.6/librechat/.env` (section 2). After a change there: `docker compose … up -d rag_api` as in section 3, then `seed.py` |
| Bootstrap fails | `librechat_bootstrap.log`; Mongo `chat-mongodb` running; `docker exec chat-mongodb …` per bootstrap error |
| Bridge has no `agent_id` | `priv/librechat/agents.json` exists and matches slugs; re-run seed |
| Voice MCP errors | `mcpSettings.allowedDomains` in `librechat.yaml`; `docker logs workshop-voice` |
| HTTPS LibreChat + HTTP voice | Mixed content; proxy voice or set `PHX_PUBLIC_ORIGIN` and use HTTPS for voice upstream |

## 8. Expected seeded content

| Artifact | Count / note |
|----------|----------------|
| Agents | 27 from `tools/librechat_seed/agents.generated.yaml` (the seeder prefers it over the 11-agent `agents.yaml`; a test keeps this number in sync) |
| Prompt groups | ≥ 13 from `prompts.yaml` |
| Memories | 5 starter keys for admin user |
| `agents.json` | One LibreChat `agent_id` per slug for Phoenix deep-links |
