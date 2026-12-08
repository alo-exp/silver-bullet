# Codex CLI 0.173.0 PTY streams

Raw bytes Codex 0.173.0 wrote to the PTY in three isolated enterprise-matrix row-1 runs on macOS (December 2026),
replayed by `tests/python/test_codex_interactive_invoke.py` (`RealStreamReplayTest`) at many read sizes.
The harness's own trailing transcript note is cut off; nothing else is changed (no personal data; the only
machine paths are temporary `/var/folders/...` directories).

| File | Run | Bytes | OSC 7501 states (offset) | `[Pasted Content` | Notes |
|---|---|---|---|---|---|
| `r2-typed-never-submitted.bin` | r2 | 6639 | idle 1650, working 4508, idle 6286 | 4043 | prompt typed, Enter never sent |
| `r3-slash-route-rejected.bin` | r3 | 7012 | idle 1650, working 6072, idle 6703 | 4043 | `Unrecognized command '/sb'` at 4569; the post-Enter output starts at 4476 |
| `r4-submitted-during-mcp-start.bin` | r4 | 10192 | idle 1692, working 6192 | 4085 | first 10192 bytes of a passing run; the Enter arrived while MCP servers were starting and Codex queued the prompt |
