# Testing

**Mapped:** 2026-12-27

## Runner & commands

- **No test framework for the app — none detected**: no test config file, no test runner declared, no manifest declaring test tooling anywhere in the repo. There is nothing to run for all / one / coverage.
- The only runnable test-like scripts are vendored tooling, not this project's tests:
  - `bash .agents/skills/shippEdd/scripts/auto-selftest.sh` — the shippEdd suite's own bash selftest (simulates the dispatch loop in a sandbox); belongs to the subtree, not to this repo's development.
  - `.pi/git/github.com/huggingface/oppi/tests/` — the vendored pi package's tests (`scenarios.py`, `mock_llm.py`, `docker/`, `harbor/`); third-party tooling under `.pi/`.

## Location & naming

- No project tests exist — no `tests/`, `spec/`, `*.test.*`, `*_test.*`, or equivalent files belong to this repo. The matches above live inside vendored trees (`.agents/`, `.pi/git/`) and are excluded from any project-test claim.

## Where to add new tests (tests)

- Nothing to extend yet. When phase 01 (`01-live-photo-v1`) picks the app stack, its runner and test layout come with that stack's standard convention; place tests there and remap this file to record the runner, commands, and naming. Until then, writing tests anywhere in the repo would invent a convention that does not exist.