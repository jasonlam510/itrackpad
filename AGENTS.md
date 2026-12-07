## Agent skills

### Issue tracker

Issues and specs are tracked in GitHub Issues (`jasonlam510/itrackpad`) via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default canonical triage labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout (`GLOSSARY.md` and `docs/adr/` at the repo root, created lazily). See `docs/agents/domain.md`.

## Branch Rules

- Integration branch: `main`. Branch from `origin/main` and open every PR against `main`.
- Branch name: `<issue>-<short-slug>`, e.g. `3-ios-touch-surface`.

## Commit Rules

Use Conventional Commits (see the `commit` skill).

### Scopes

- Allowed scopes:
  - `app` — iOS app (`Apps/iTrackpad`)
  - `desktop` — macOS desktop app (`Apps/iTrackpadDesktop`)
  - `app, desktop` — changes applying to both apps (e.g. `Packages/iTrackpadProtocol` or cross-app changes): `type(app, desktop): description`
- Omit scope when: the change is repo-wide and not directly related to the application (e.g. `README.md`, CI, docs, agent config/skills): `type: description`.
- Append `refs: #<issue>` as a footer on issue commits, and never add AI `Co-authored-by` trailers.

## Review & Merge Pipeline

- Implementation subagents follow the `commit` skill (Conventional Commits using `### Scopes` above, logical commit units, `refs: #<issue>` footer) and open a PR against `main` without merging.
- Every issue PR is reviewed by two independent Gemini 4 Hydrogen (`gemini-4-hydrogen`) code reviewers (overriding the `pm` skill's default model selection).
- After both Hydrogen reviewers report zero findings and checks/builds pass, the orchestrator merges the PR into `main` using the `commit` skill's Conventional Commits merge commit message (`type[(scope)]: description`, bullet list, `refs: #<issue>`, `pr: #<N>`), deletes the branch, and pulls `main`.
