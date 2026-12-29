# Stack

**Mapped:** 2026-12-27

## Languages & runtimes

- **No application language or runtime exists yet** — no manifest anywhere in the repo: no `package.json`, `pyproject.toml`, `requirements*.txt`, `Cargo.toml`, `go.mod`, or `Makefile` at the root or in any project directory. The app stack is undecided; the framework choice is parked on research in phase 01 (`01-live-photo-v1`, see `.planning/phases/01-live-photo-v1/01-CONTEXT.md`).
- **Bash** — the only language this repo's own tooling is written in: `.agents/skills/shippEdd/scripts/*.sh` (`state-dir.sh`, `runs-dir.sh`, `dispatch.sh`, `watch-run.sh`, `gh-mirror.sh`, `readout.sh`, `auto-selftest.sh`).
- **TypeScript** — present only as vendored harness tooling, not project code: `.pi/git/github.com/huggingface/oppi/extension/oppi.ts` (pi package pinned in `.pi/settings.json`).

## Frameworks & key dependencies

- No application framework or dependency is declared — nothing to list.
- Git submodule: `01-dev-onboarding` → `https://github.com/progressEdd/dev-onboarding.git` (branch `master`), declared in `.gitmodules`; **not initialized** (`git submodule status` reports `-055319c…`).
- Git subtree: the shippEdd skill suite is vendored at `.agents/skills/shippEdd/`; updates come via `git subtree pull --prefix=.agents/skills/shippEdd https://github.com/progressEdd/shippEdd.git master --squash` (per `README.md`).

## Build & commands

- No build, dev, or test commands — there is no app to build or run.
- Repo setup (`README.md`): `git clone --recurse-submodules …` or `git submodule update --init --recursive`.
- Workflow entry points: `/skill:bootstrap` (onboarding, `README.md`); `bash .agents/skills/shippEdd/scripts/state-dir.sh` and `bash .agents/skills/shippEdd/scripts/runs-dir.sh <home|mode|worktree-base|display|disposition|archive-cadence|harness>` resolve shippEdd placement.

## Where to add new code

- **App code:** no canonical place exists yet — stack and layout are decided in phase 01 via `/skill:define` on `01-live-photo-v1`. Do not invent an app directory before that decision lands.
- **Planning artifacts:** `.planning/` — phases under `.planning/phases/<NN>-<slug>/`, stray work under `.planning/todos/pending/`, requirements in `.planning/REQUIREMENTS.md`.
- **Dev log entries:** `00-dev-log/`, following the `# Date / ## Overall Progress / ## Elaboration into overall progress` structure of `00-dev-log/00-template.md`.
- **Images:** `00-supporting-files/images/<fileBasenameNoExtension>/<yyyyMMddHHmmss>/` (`AGENTS.md` rule 2).
- **shippEdd skill code:** never edit `.agents/skills/shippEdd/` in place — change it upstream and subtree-pull (previous bullet in Frameworks).