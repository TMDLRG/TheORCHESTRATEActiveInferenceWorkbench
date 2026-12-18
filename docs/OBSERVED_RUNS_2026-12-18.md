# Parts of the suite run and observed, 18 December 2026

Until this day the LibreChat tutors, the local Qwen 3.6 model, the XTTS-v2 voice, the release image, `start_suite.ps1` and the book media tasks had tests or scripts but had not been seen working end to end (see the December inventory's "Not tested" list). On 18 December 2026 each was run on one Windows 11 machine and observed. This file records what was seen. It is a record of one machine on one day, not a guarantee.

**Machine:** Windows 11, 64 GB RAM, NVIDIA T1000 (4 GB) plus Intel graphics, i7-10700T (16 threads), Docker Desktop 4.103 (engine 29.10.2), Python 3.12.10, Elixir 1.20.4 / OTP 29. The machine was at 83 to 100% CPU from other work during the XTTS and Qwen timings, so all times are slow-side.

**Who:** AI agents ran everything at the owner's direction. No person has reviewed the results. Four of the eight parts (1, 5, 6 and 8) needed fixes first: seven faults in nine commits, each with a test that failed before it. An eighth fault, in the Qwen start script, was found by reading while writing this up and fixed in a tenth commit.

| # | Part | Result | What was seen |
|---|---|---|---|
| 1 | Release image and `docker compose up` | Works after 2 fixes | `docker_smoke.sh`: build plus 8 of 8 checks in 2 min 20 s. Compose up in 7 s, healthy, unprivileged user. `/`, `/labs`, `/builder/new`, `/learn`, `/learn/chapter/1`, `/guide/jido`, `/cookbook`, `/studio`, `/glass`, `/equations` all 200. The image is 529 MB. |
| 2 | Voice service with Piper | Works | Warm-up 7.4 s; 401 without the token; a 79-character sentence in 0.53 s (4.8 s of audio); a 964-character segment in 3.12 s for 57.8 s of audio (0.054x real time). MCP: `initialize` and `tools/list` ok, 5 tools; 401 without the token. |
| 3 | XTTS-v2 | Works, too slow to narrate on this CPU | Model download 1.8 GB. Cold short sentence 263 s; warm 17 to 19 s for 5 s of audio; a 997-character segment 609.5 s for 67.5 s of audio (9.0x real time). Piper is about 20x faster than real time on the same machine. XTTS suits short phrases here. |
| 4 | Qwen 3.6 (35B-A3B, Q8_0) | Works | `/v1/models` after 119 s; 20 of 41 layers on the GPU (3.5 of 4 GB); about 40.7 GB of RAM in use. Smoke test 5 of 5 in 10 min 40 s. One chat in 18.9 s. 3.5 to 7 tokens a second generating. |
| 5 | Workbench app with Qwen | Works after 1 fix | `POST /api/uber-help` returned a real answer in 21.6 s. The first question of a session took 22 to 46 s (Qwen reads the page context first), so the default 45 s wait is often too short on this machine: a timeout now answers 504 "Qwen is running but did not answer", and `UBER_HELP_TIMEOUT_MS` sets the wait. The two tests tagged `qwen_live` (in a file of four): the file passed 4 of 4 on the second run; on the first run the one that sends the old chapter/session form timed out after 45 s. |
| 6 | LibreChat with a throwaway database | Works after 4 fixes | 27 tutors, 55 prompt groups with 105 prompts, 39 slash commands, 11 chapter files; the voice MCP server connected with 5 tools; a tutor answered in 93 s; asked to speak, it called the voice tool and got a WAV. The chat bridge returned 200 and its link opened the right tutor in LibreChat. |
| 7 | `start_suite.ps1` end to end | Works | Exit 0 after 232 s; Qwen ready in 115 s, LibreChat 15 s, Phoenix 20 s; seeding and `verify_suite.py` ok; stopped by process id and `docker compose down -v`. |
| 8 | Book media tasks | Works after 1 fix | `extract_figures.py`: 18 figures, images identical to the committed ones; `sync_audio`: 31 podcasts identical, durations match; `chunk_book`: all 50 extracts identical. |

No raw logs of these runs were kept: the numbers are the running agent's own report, which is saved next to the internship evidence. The numbers that could be checked against the tree (counts, file sizes, timings recorded in tests) matched.

## What had to be fixed

- `docker_smoke.sh` passed a path Docker could not read under Git Bash, and left an anonymous volume behind.
- The voice image's XTTS download went to a folder the service user cannot read, so the first XTTS request would download 1.8 GB again.
- LibreChat took the voice server's 401 for an OAuth server and gave the tutors no voice tools (`requiresOAuth: false`).
- LibreChat sent the key `none` to a keyed Qwen and got 401 on the first tutor chat; the template now sends `${QWEN_API_KEY}`.
- A slow Qwen was reported as "not running"; it is now reported as a timeout.
- The figure extractor wrote `manifest.json` with Windows line endings.
- Found afterwards: `start_qwen.ps1` and `start_qwen.sh` rebuilt `librechat.yaml` from `Qwen3.6/librechat/librechat.yaml.template`, a file in the untracked LibreChat checkout, so a stale copy there would overwrite the good config. They now read the tracked `Qwen3.6/librechat.yaml.template`.

## Known limits seen

- XTTS is about 9x slower than real time on this CPU (see part 3); chapters read well only with Piper voices.
- Qwen on this machine generates 3.5 to 7 tokens a second; a first tutor answer can take over a minute.
- The Qwen smoke test's "reasoning mode produced 391" check passes on the model's reasoning alone: the 2,048-token limit ended the reasoning before the final answer. The test now says so.
- The production build prints warnings that `Abacus.parse` and `Graph.*` are undefined; they come from Jido's dependencies, and the app does not use the affected code.
- Port 8090 (the default Qwen port) was held by another program; the start script moved to 8091 by itself.
- No real browser played audio in these runs; the page's narration code was run in Node against the real voice service.
