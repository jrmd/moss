# Moss Editor — Workspace Rules

## Working Style
- **Fix small gaps now, not as follow-ups.** When verification or review finds a small mismatch or missing wiring in the current task, fix it in place before wrapping up.
- **Commit incrementally.** Commit each logical slice immediately after its tests/checks pass (e.g. core module + tests, CLI wiring, UI/LSP integration) — never batch an entire multi-part feature into one final commit. Use Conventional Commits (`feat(scope): ...`, `fix(scope): ...`, `docs(scope): ...`), stage explicit file paths (`git add <files>`, never `git add -A`), and verify binaries (`moss`) stay ignored.
- **Run commands directly.** Execute builds, tests, releases, and deploys yourself instead of handing shell commands back to the user — including when a subagent/worker permission prompt times out (retry directly from the main turn unless the user explicitly declines).
- **Keep `moss-site` in sync.** When shipping user-facing features or releases, also update `/Users/jerome/Work/moss-site` Docs (`src/data/docs.ts`) and Release Notes (`src/components/ReleaseNotes.tsx`). For full release steps, activate the `moss-release` skill.

## Codebase & Plugin Invariants
- **`SettingsView` lives in `src/render.blood`**, not `src/contracts.blood`.
- **Tarball-first plugins (API v1):** distribute plugins as `.tar.gz` archives verified with SHA-256. No `git` CLI dependency and no central `index.json` catalog yet.
- **Blood `pkg/lua` (`v0.0.26`) constraints:** pure-Blood `caps: []` (zero new `Grant`s); no `io`, `os`, `debug`, `package`, `require`, `loadstring`, coroutines, or `setfenv`; `lua.Value.Function` is an opaque unit variant (use the Lua callback trampoline + preloaded `__moss_modules` table); `Host.call` cannot re-enter `Vm`; `ErrorKind.Limit` is uncatchable.
- **Plugin security boundaries:**
  - `<project>/.moss/plugins/` is untrusted by default until approved via content hash in `~/.config/moss/trusted_plugins.json`.
  - Reject empty, `..`, and dot-prefixed segments in manifest paths; explicitly include resolved `manifest.entry` in content hashes.
  - Always enforce trailing-`/` boundaries on root-prefix checks (`pi_path_inside_root`).
  - Use `curl --proto =https --proto-redir =https`, pass `--` before filenames to `tar`, and pre-sum archive member sizes before extraction.
- **Build quirk:** `scripts/bundle-app.sh --check-version-sync` does not short-circuit — it re-bundles `build/Moss.app`.
