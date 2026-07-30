# Skill Manager

`skill-manager` is a local-first Codex skill for managing a growing skill library.

It helps answer three everyday questions:

- What skills are installed?
- Which skill should I use for this task?
- Which skills need labels, review, disabling, or recovery planning?

The default posture is conservative: inventory scans are read-only, recommendations include evidence, and disable/restore operations require a plan plus explicit confirmation.

## What It Does

### Inventory Existing Skills

`skill-manager` scans common local skill roots:

- `~/.codex/skills`
- `~/.agents/skills`
- `~/.claude/skills`

It reports:

- total skill files
- recommendation candidates
- duplicate names
- exact copies
- same-name variants with different content
- frontmatter parse errors
- missing relative references
- `standard`, `codex`, and `claude` validation status
- which skills are manageable user skills versus system or artifact entries

### Recommend Skills For A Task

When a user cannot remember which skill fits a task, the recommender ranks the best matches from the inventory.

Recommendation output includes:

- skill name
- why it fits
- matched metadata evidence
- matched category, tag, and priority evidence
- client and scope
- health status
- confidence
- whether a semantic review of the Top 10 candidates is recommended

The recommender can read an optional tags file. Categories, tags, and priority influence scoring:

- query matches on categories or tags add evidence
- `high` priority gets a small boost when tag semantics match
- `low` priority is lightly downweighted when there is no clear match
- priority phrases such as `high priority`, `core`, `常用`, `高优先级`, and `第一优先级` can be matched

This means a dashboard-maintained tag map can improve future recommendations.

### Visual Dashboard

The dashboard generator produces a standalone local HTML file. The public repository includes the generator, not a private generated dashboard.

Dashboard features:

- summary metrics
- client distribution
- health queues
- skill search
- filters for client, scope, health, and category
- duplicate inspection
- parse and reference issue inspection
- category editing
- tag editing
- priority editing
- last-used date editing
- new-skill `Uncategorized` reminders
- stale-skill reminders
- tag JSON export

Browser edits are stored in localStorage first. Export the JSON when you want to persist the tag map locally.

### New Skill Label Reminders

When the inventory contains a candidate skill that is missing from the tags file, the dashboard marks it as uncategorized. That makes newly added skills visible and prompts the user to decide:

- which category it belongs to
- which tags describe it
- whether it is high, medium, or low priority
- whether it has a recent use date

### Usage And Stale Skill Review

`skill-manager` does not read chat history and does not infer real usage from private conversations.

Instead, the tag map supports:

- `priority`: `high`, `medium`, or `low`
- `last_used_at`: last known usage date

The dashboard flags skills with no usage record or a `last_used_at` older than 90 days. This helps review:

- high-priority skills that have gone quiet
- installed skills that may never be used
- candidates for archive, disable, or deletion review

The MVP does not directly delete skills. It surfaces the decision; disabling goes through a safety plan.

### Safe Disable And Restore

Disable/restore is plan based.

A plan records:

- target skill
- target client
- current config fingerprint
- current skill directory fingerprint
- impact scope
- recovery actions
- `plan_id`

Apply requires an exact confirmation code:

```bash
ruby skill-manager/scripts/plan.rb --apply plan.json --confirm PLAN_ID
```

If the plan, config, skill directory, or target path changed, apply fails before writing.

## Common Commands

Generate inventory:

```bash
ruby skill-manager/scripts/inventory.rb --json > inventory.json
```

Recommend a skill:

```bash
ruby skill-manager/scripts/recommend.rb \
  --inventory inventory.json \
  --tags skill-manager/tags.json \
  --query "extract a clean markdown article from a web page"
```

Generate a dashboard:

```bash
ruby skill-manager/scripts/dashboard.rb \
  --inventory inventory.json \
  --tags skill-manager/tags.json \
  --output docs/skill-dashboard.html
```

Generate a disable plan:

```bash
ruby skill-manager/scripts/plan.rb \
  --inventory inventory.json \
  --action disable \
  --client codex \
  --name SKILL_NAME \
  --home "$HOME"
```

Apply a plan:

```bash
ruby skill-manager/scripts/plan.rb \
  --apply plan.json \
  --confirm PLAN_ID
```

Run tests:

```bash
ruby test/inventory_test.rb
ruby test/recommend_test.rb
ruby test/dashboard_test.rb
ruby test/plan_test.rb
```

## Public Data Policy

This repository intentionally excludes local generated data:

- real inventory snapshots
- real tag maps
- generated dashboards containing local inventory
- spike outputs
- progress notes
- absolute machine paths

Use [`skill-manager/tags.example.json`](skill-manager/tags.example.json) as a schema example. Keep your real `skill-manager/tags.json`, `inventory.json`, and generated dashboard local.

## Files

- [`skill-manager/SKILL.md`](skill-manager/SKILL.md): skill entrypoint
- [`skill-manager/scripts/inventory.rb`](skill-manager/scripts/inventory.rb): local inventory scanner
- [`skill-manager/scripts/recommend.rb`](skill-manager/scripts/recommend.rb): recommendation engine
- [`skill-manager/scripts/dashboard.rb`](skill-manager/scripts/dashboard.rb): standalone dashboard generator
- [`skill-manager/scripts/plan.rb`](skill-manager/scripts/plan.rb): disable/restore safety planner
- [`skill-manager/references/client-adapters.md`](skill-manager/references/client-adapters.md): client behavior notes
- [`skill-manager/references/report-schema.md`](skill-manager/references/report-schema.md): report schema notes
- [`skill-manager/tags.example.json`](skill-manager/tags.example.json): public tag map example

## Boundaries

- Does not read chat history.
- Does not infer usage from private conversations.
- Does not upload local skill data.
- Does not execute scanned skill scripts.
- Does not directly delete skills.
- Does not write categories into scanned `SKILL.md` files.
- Keeps dashboard categories, tags, priority, and usage dates in a separate tag map or browser localStorage.
- Treats archive and repair as planning concepts unless explicitly implemented later.
- Limits executable governance in the MVP to disable and restore plans with confirmation.
- Can recommend system skills, but does not treat them as ordinary manageable user skills.
- Uses Ruby standard library for inventory, recommendation, and dashboard generation.
- Uses Python 3.11+ `tomllib` for Codex TOML governance when available, and fails safely when unavailable.
