---
name: skill-manager
description: Find which Agent Skill to use, audit local Skill libraries, explain duplicate or compatibility issues, and generate reviewed disable/restore plans.
---

# Skill Manager

Use this skill when the user asks which Skill fits a task, what a Skill does, whether a Skill library is healthy, or how to safely disable or restore a Skill. The default posture is read-only: scan only the roots the user named or the known local Skill roots, never read session transcripts, never run scripts inside scanned Skills, and never upload local catalog data.

## Workflow

1. Build an inventory with `ruby skill-manager/scripts/inventory.rb --json`. Use `--roots PATH` for a user-selected root, or repeat `--root PATH` for multiple roots.
   If Ruby or Psych is unavailable, report `scanner_unavailable`, then explain or recommend from any Skill files the Agent can read directly; do not claim a batch scan or YAML validation happened.
2. For recommendation requests, run `ruby skill-manager/scripts/recommend.rb --inventory INVENTORY.json --tags skill-manager/tags.json --query "TASK"` when a tag map is available, read the Top 10 metadata, then give a Top 3. Each recommendation must include why it fits, client and health status, tag/category/priority evidence when present, why it beats the adjacent candidate, invocation form such as `$skill-name`, and confidence as `高`, `中`, or `低`.
3. If there is no meaningful match, cross-language wording, or close scores in the first three candidates, ask one decisive clarification question instead of pretending the score is certain.
4. For audit requests, report disk files, catalog candidates, parse errors, exact copies, same-name different-content groups, suspect references, and `standard`/`codex`/`claude` compatibility separately. Do not call a Skill broken just because one client validator reports an issue.
5. For visual audit requests, generate a standalone dashboard with `ruby skill-manager/scripts/dashboard.rb --inventory INVENTORY.json --tags skill-manager/tags.json --output docs/skill-dashboard.html` after building or receiving an inventory JSON. New candidate Skills without entries in the tag map should be treated as `未分类`, prompting the user to categorize them in the dashboard. The tag map may record category, tags, priority, and user-maintained `last_used_at`; never infer actual usage time from unavailable transcripts.
6. For governance requests, run `ruby skill-manager/scripts/plan.rb` to generate a plan. Do not apply anything in the same response unless the user gives the exact `confirm PLAN_ID` phrase after seeing the plan.
   For disable, preserve the returned `restore_plan`; it is the only supported way to restore the previous exact state.

## Safety Rules

- Installed Skill directories and real client configuration are read-only during discovery and recommendation.
- `disable` and `restore` are the only executable MVP actions; `archive` and `repair` are planned-only; `delete` is unsupported.
- Apply requires `--apply PLAN_FILE --confirm PLAN_ID`; before any filesystem mutation, the script verifies the normalized full-plan SHA-256 `plan_id`, then recomputes every target directory SHA-256 and every config SHA-256 and aborts on any mismatch.
- Codex governance targets `~/.codex/config.toml` `[[skills.config]]` entries by absolute `SKILL.md` path. Claude governance targets `.claude/settings.json` `skillOverrides` and restores original values such as `user-invocable-only`.
- System Skills may be recommended but are not manageable. Hidden backups, virtual environments, `site-packages`, and `node_modules` are artifacts and must not enter normal recommendations.
- Usage is unknown unless the user provides evidence. Never infer "unused" from missing session data.
- Dashboard category, tag, priority, and last-used edits live in a separate tag map or browser localStorage; do not rewrite scanned `SKILL.md` files just to classify them.

## References

- See `references/report-schema.md` for the inventory and plan data contracts.
- See `references/client-adapters.md` for Codex, Claude Code, and custom-root behavior.
