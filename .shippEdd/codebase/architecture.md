# Architecture

**Mapped:** 2026-12-27

## Shape

Single repo at planning/template stage: **no application code exists yet**. The repo is the snappEdd project template — shippEdd workflow state, a vendored skill suite, and template scaffolding. Per `.planning/ROADMAP.md`, `master` is destined to carry only runnable app code and `progressEdd` (the currently checked-out branch) is the development branch; as of this scan `master` still carries the template scaffolding. Not a monorepo, not services — one repo, one (future) app.

## Key directories

- `.planning/` — shippEdd workflow state. `ROADMAP.md` is the source of truth for next work; `STATE.md` frontmatter (`next_action`, `progress`) is the machine-read router; plus `REQUIREMENTS.md`, `config.json`, `phases/<NN>-<slug>/`, `todos/pending/`, `codebase/` (this map).
- `.agents/skills/shippEdd/` — shippEdd skill suite vendored via git subtree: `bootstrap/`, `define/`, `implement/`, `review/`, `todo/`, `wayfind/`, `prompts/`, `scripts/`.
- `.pi/` — harness configuration: `settings.json` (packages), `planning.json` (per-agent model), `agents/*.md` (persona overrides); plus the vendored pi package under `.pi/git/github.com/huggingface/oppi/` (tooling, not app code).
- `00-dev-log/` — development log; `00-template.md` is the entry template.
- `00-supporting-files/` — supporting assets; `data/sample.env.file` exists; images follow the `AGENTS.md` rule.
- `01-dev-onboarding/` — git submodule directory (`dev-onboarding.git`), currently uninitialized.
- `02-worktrees/` — worktree base and shippEdd runs home (`.planning/config.json` → `runs.dir`); per-run dirs like `codebase-scan/` hold markers (`*.running` / `*.done` / `*.failed`) and logs. `02-worktrees/README.md` documents worktree usage.
- `.foam/templates/` — VSCode Foam note templates (`daily-note.md`, `new-template.md`).

## Data flow

No application request flow exists — there is no app. The one executable transaction in the repo is a shippEdd run's placement:

1. Entry — a skill script resolves the state dir: `bash .agents/skills/shippEdd/scripts/state-dir.sh` (precedence: `$PLANNING_DIR` env → `.pi/planning.json` `state_dir` → default `.planning`).
2. `bash .agents/skills/shippEdd/scripts/runs-dir.sh home` reads `runs.dir` from `.planning/config.json` → `02-worktrees` (guard: a runs home resolving inside the state dir is refused, DISP-02).
3. Run artifacts land in `02-worktrees/<kind>/` — e.g. `02-worktrees/codebase-scan/codebase-scan.running` (records the run PID) and `codebase-scan.log`; the run's deliverables land in the state dir (`.planning/codebase/*.md`).
4. Exit — the run flips its marker to `.done` (or `.failed` + reason); per-run files never live under `.planning/`.

## Where to add new code

- **App code:** lands wherever the phase 01 stack decision puts it (`/skill:define` on `01-live-photo-v1`); master will end up holding only that code plus README/LICENSE (`.planning/ROADMAP.md`, success criterion 4). No directory exists to place it in yet.
- **New phases/plans:** `.planning/phases/<NN>-<slug>/` (context files `NN-CONTEXT.md`, research `NN-RESEARCH.md`); stray work `.planning/todos/pending/`.
- **Dev log:** new dated entries in `00-dev-log/` from `00-dev-log/00-template.md`.
- **Per-run scratch/markers:** under `02-worktrees/` (the runs home), never under `.planning/`.
- **Skill changes:** upstream shippEdd repo, then subtree pull into `.agents/skills/shippEdd/` — not in-place edits here.