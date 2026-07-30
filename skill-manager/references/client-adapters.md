# Client Adapters

## Discovery Roots

Default roots are `~/.codex/skills`, `~/.agents/skills`, and `~/.claude/skills`. User-provided roots are scanned as `custom` unless their path contains an exact client segment pair such as `.codex/skills`; near names like `skills-backup`, `skills-old`, and `skills-copy` remain `custom`.

Directory symlinks inside an authorized root are followed, link path and realpath are preserved, and realpath deduplication prevents cycles. Symlinks that point outside the selected root are skipped.

`.system` directories are `system`: they can be recommended, but cannot be governed. Hidden backup directories, virtual environments, `site-packages`, `node_modules`, and cache-like generated paths are `artifact`: they remain in the disk inventory but are excluded from candidate recommendation.

## Compatibility Matrix

`standard` follows the open Agent Skills metadata contract: `name`, `description`, `license`, `compatibility`, `metadata`, and `allowed-tools` are known keys, and `name` must match the parent directory.

`codex` reports the current observed Codex validator behavior separately. In this MVP it warns when `compatibility` is present and checks only required metadata fields, so a Codex warning is not a global failure.

`claude` accepts standard fields plus Claude Code extensions including `disable-model-invocation`, `when_to_use`, `argument-hint`, `arguments`, `user-invocable`, `disallowed-tools`, `context`, `agent`, `background`, `effort`, `hooks`, and `paths`. Unknown fields are reported as Claude compatibility errors, not as evidence that the Skill is unusable everywhere.

Unknown/custom roots receive the same three matrix columns for transparency, but no client-specific governance action should be guessed from their location.

## Configuration Plans

Codex disable/restore plans target `~/.codex/config.toml` `skills.config` entries by absolute `SKILL.md` path, setting `enabled = false` for disable and restoring the original value or removing an entry that did not exist before. Python `tomllib` provides the authoritative structured lookup. The text editor modifies only syntax it can locate unambiguously, including ordinary single- or double-quoted `path` values; other valid TOML returns `apply_unsupported` rather than appending a duplicate or rewriting uncertain syntax.

Claude Code disable/restore plans target `.claude/settings.json` `skillOverrides.NAME = "off"` and restore the original value, including `on`, `user-invocable-only`, or an originally absent entry.

Plans record the config path, config SHA-256, target existence, original value, and Skill directory fingerprint. Their full normalized content is covered by `plan_id`, including restore plans. Apply verifies that ID before any filesystem mutation, then rechecks both config and Skill fingerprints, writes through a same-directory temporary file plus atomic rename, preserves permissions, rejects config symlinks and home escapes, and returns `apply_unsupported` instead of rewriting unsupported TOML or JSON.
