# Conventions

**Mapped:** 2026-12-27

## Naming

- Docs and directories are kebab-case with numeric prefixes: phases `.planning/phases/<NN>-<slug>/` (e.g. `01-live-photo-v1`), top-level dirs `00-`/`01-/02-` prefixed (`00-dev-log/`, `01-dev-onboarding/`, `02-worktrees/`).
- IDs (`AGENTS.md` / `.planning/ROADMAP.md` / `.planning/REQUIREMENTS.md` comment blocks): requirements are `REQ-NN` (`<CAT>-<NN>` once categories emerge); integer phases are planned work, decimal phases are urgent insertions; phase numbering never restarts.
- Image paths: `00-supporting-files/images/<fileBasenameNoExtension>/<yyyyMMddHHmmss>/` (`AGENTS.md` rule 2).
- **App code identifiers/files: no convention exists — there is no app code.**

## Patterns

- No error-handling, state, or async conventions to record: the repo contains no application source.
- The only code patterns present are in vendored tooling — `.agents/skills/shippEdd/scripts/*.sh` use `set -euo pipefail`, print exactly one line to stdout as their contract, and treat absent config as documented defaults. This is third-party code synced by subtree; follow it only when changing shippEdd upstream, never as a template for app code.
- Secrets: `.gitignore` excludes `.env`, `.venv`, `env/`, `venv/`; `00-supporting-files/data/sample.env.file` is the only env-shaped file and is sample data.

## Git

- Branches: `master` is the default branch (`origin/HEAD`) and the designated home of app-only code; `progressEdd` is the development branch and the currently checked-out one (`.planning/ROADMAP.md`, `AGENTS.md`).
- Worktrees: branch via git worktrees under `02-worktrees/` by default (`AGENTS.md` rule 3); usage in `02-worktrees/README.md` (`git worktree add 02-worktrees/<name> [-b <branch>]`).
- Commits: history is 7 commits, mostly tool-generated subtree squash merges; the one hand-written commit uses a conventional-commit prefix (`chore: shippEdd setup`, `28ce3d6`). No formal commit convention is documented — do not treat `chore:` as established law.
- Skills update via `git subtree pull --prefix=.agents/skills/shippEdd https://github.com/progressEdd/shippEdd.git master --squash` (`README.md`); the vendored tree is never hand-edited.
- GitHub mirror target: `progressEdd/snappEdd` on `github.com` (`.planning/config.json` → `github`).

## Where to add new code

- **App code:** no canonical directory exists yet — placement follows the phase 01 stack decision; do not invent one before it lands.
- **New requirements:** `.planning/REQUIREMENTS.md` (v1 table, `REQ-NN` IDs).
- **New phases/plans:** `.planning/phases/<NN>-<slug>/`; stray work `.planning/todos/pending/`.
- **Dev log entries:** `00-dev-log/`, structured per `00-dev-log/00-template.md`.
- **Worktrees for branching:** `02-worktrees/<name>` per `02-worktrees/README.md`.