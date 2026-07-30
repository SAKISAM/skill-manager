# Report Schema

## Inventory

`schema_version` is `skill-manager.inventory.v1`. Top-level fields are `generated_at`, `roots`, `summary`, `duplicates`, and `skills`.

Each `skills[]` item contains:

- `id`: stable SHA-256 prefix derived from root and relative path.
- `path` and `root`: absolute paths.
- `client`: `codex`, `agents`, `claude`, or `custom`.
- `scope`: `user`, `system`, or `artifact`.
- `candidate`: whether the item may appear in normal recommendation.
- `manageable`: whether governance actions may target it.
- `name`, `description`, `frontmatter_keys`, and `directory_name`.
- `sha256.file` and `sha256.directory`.
- `references[]`: relative Markdown links outside code blocks, each with `target`, resolved `path`, `exists`, and `status`.
- `parse.status`: `ok`, `missing_frontmatter`, `unterminated_frontmatter`, or `error`.
- `validation.standard`, `validation.codex`, and `validation.claude`: each has `status`, `valid`, and `errors`. `valid` is `true` or `false` when the corresponding validator actually ran, and `null` for `not_applicable` or `validator_unavailable`.

Duplicate groups are built only from candidate Skills with a valid string name. `kind` is `exact-copy` only when every entry has the same directory SHA-256. Otherwise it is `same-name-different-content`. Entries are never merged silently.

## Plan

`schema_version` is `skill-manager.plan.v2`. A plan contains `plan_id`, `created_at`, `expires_at`, `home`, `status`, and `actions`.

Each action contains `id`, `client`, `path`, `skill_id`, `name`, `current_sha256`, `config_path`, `config_sha256`, `config_target_exists`, `original_value`, `action`, `impact`, `restore`, and `status`. Codex actions may also include `original_enabled_line` so TOML formatting can be restored exactly. Executable MVP actions are `disable` and `restore`. `archive` and `repair` return `planned-only`; `delete` returns `unsupported`.

`plan_id` is the SHA-256 of the recursively key-sorted JSON representation of every plan field except `plan_id` itself. This covers home, expiry, actions, original state, paths, clients, and all recorded fingerprints. Disable and restore plans are signed independently.

Applying a plan first recomputes `plan_id`, then requires exact confirmation plus current Skill and config SHA-256 equality. Any mismatch aborts before creating directories or writing configuration. Applying a disable plan returns a separately signed `restore_plan` that restores the original value or removes a target entry that was originally absent. If the plan or client config cannot be parsed safely, apply exits non-zero with `status: apply_unsupported` and leaves the config untouched.
