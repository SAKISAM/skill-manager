require "json"
require "open3"
require "pathname"
require "minitest/autorun"

class InventoryTest < Minitest::Test
  ROOT = Pathname.new(__dir__).join("fixtures", "roots").expand_path.to_s
  CLIENT_HOME = Pathname.new(__dir__).join("fixtures", "client-home").expand_path.to_s
  SPECIAL_ROOT = Pathname.new(__dir__).join("fixtures", "special-roots").expand_path.to_s
  SYMLINK_ROOT = Pathname.new(__dir__).join("fixtures", "symlink-roots", "link-skills").expand_path.to_s
  FAKE_HOME = Pathname.new(__dir__).join("fixtures", "fake-home").expand_path.to_s
  SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "inventory.rb").expand_path.to_s

  def inventory(*roots)
    roots = [ROOT] if roots.empty?
    args = roots.flat_map { |root| ["--root", root] }
    stdout, stderr, status = Open3.capture3("ruby", SCRIPT, *args, "--json")
    assert status.success?, stderr
    JSON.parse(stdout)
  end

  def by_dir(payload, directory)
    payload.fetch("skills").find { |skill| skill["directory_name"] == directory }
  end

  def test_schema_and_summary
    payload = inventory
    assert_equal "skill-manager.inventory.v1", payload["schema_version"]
    assert payload["generated_at"]
    assert_equal [ROOT], payload["roots"]
    assert_equal 15, payload.dig("summary", "skill_files")
    assert_equal 13, payload.dig("summary", "catalog_candidates")
    assert_equal 1, payload.dig("summary", "parse_errors")
  end

  def test_scope_and_manageability
    payload = inventory
    backup = by_dir(payload, "old-skill")
    package = by_dir(payload, "pkg-skill")
    valid = by_dir(payload, "valid-skill")

    assert_equal "artifact", backup["scope"]
    refute backup["candidate"]
    assert_equal "artifact", package["scope"]
    refute package["candidate"]
    assert_equal "user", valid["scope"]
    assert valid["manageable"]
  end

  def test_validation_matrix_keeps_client_disagreements_separate
    payload = inventory
    broken = by_dir(payload, "broken-yaml")
    mismatch = by_dir(payload, "mismatch-folder")
    compat = by_dir(payload, "compat-skill")
    claude = by_dir(payload, "claude-extension")

    assert_equal "error", broken.dig("parse", "status")
    refute broken.dig("validation", "standard", "valid")
    refute mismatch.dig("validation", "standard", "valid")
    assert compat.dig("validation", "standard", "valid")
    assert_nil compat.dig("validation", "codex", "valid")
    assert_equal "not_applicable", compat.dig("validation", "codex", "status")
    refute claude.dig("validation", "standard", "valid")
    assert_nil claude.dig("validation", "claude", "valid")
    assert_equal "not_applicable", claude.dig("validation", "claude", "status")
  end

  def test_client_roots_report_client_specific_compatibility
    codex_root = File.join(CLIENT_HOME, ".codex", "skills")
    claude_root = File.join(CLIENT_HOME, ".claude", "skills")
    payload = inventory(codex_root, claude_root)
    compat = by_dir(payload, "compat-skill")
    claude = by_dir(payload, "claude-extension")

    assert_equal "codex", compat["client"]
    assert compat.dig("validation", "standard", "valid")
    refute compat.dig("validation", "codex", "valid")
    assert_equal "not_applicable", compat.dig("validation", "claude", "status")

    assert_equal "claude", claude["client"]
    refute claude.dig("validation", "standard", "valid")
    assert claude.dig("validation", "claude", "valid")
    assert_equal "not_applicable", claude.dig("validation", "codex", "status")
  end

  def test_near_client_root_names_are_custom
    roots = [
      File.join(FAKE_HOME, ".codex", "skills-backup"),
      File.join(FAKE_HOME, ".agents", "skills-old"),
      File.join(FAKE_HOME, ".claude", "skills-copy")
    ]
    payload = inventory(*roots)

    assert_equal 3, payload.fetch("skills").length
    assert_equal ["custom"], payload.fetch("skills").map { |skill| skill["client"] }.uniq
  end

  def test_missing_codex_validator_is_reported_without_guessing
    codex_root = File.join(CLIENT_HOME, ".codex", "skills")
    stdout, stderr, status = Open3.capture3({ "SKILL_MANAGER_CODEX_VALIDATOR" => "" }, "ruby", SCRIPT, "--root", codex_root, "--json")
    assert status.success?, stderr
    payload = JSON.parse(stdout)
    compat = by_dir(payload, "compat-skill")

    assert_nil compat.dig("validation", "codex", "valid")
    assert_equal "validator_unavailable", compat.dig("validation", "codex", "status")
    assert_equal 1, payload.dig("summary", "validator_unavailable")
  end

  def test_duplicates_preserve_exact_copies_and_same_name_variants
    group = inventory.fetch("duplicates").find { |item| item["name"] == "duplicate-skill" }

    assert group["has_exact_copy"]
    assert group["has_same_name_different_content"]
    assert_equal "same-name-different-content", group["kind"]
    assert_equal 2, group.fetch("exact_copy_sets").first.fetch("entries").length
    assert_equal 3, group.fetch("entries").length
  end

  def test_code_block_links_are_ignored
    code_link = by_dir(inventory, "code-link-skill")
    targets = code_link.fetch("references").map { |ref| ref["target"] }

    refute_includes targets, "missing-from-code.md"
    assert_includes targets, "missing-outside.md"
    assert_equal "suspect", code_link.fetch("references").find { |ref| ref["target"] == "missing-outside.md" }["status"]
  end

  def test_encoding_errors_have_explicit_parse_status
    payload = inventory(SPECIAL_ROOT)
    encoding = by_dir(payload, "encoding-skill")

    assert_equal "error", encoding.dig("parse", "status")
    assert_match(/invalid byte sequence|control characters are not allowed|UTF-8|Psych/, encoding.dig("parse", "error"))
  end

  def test_directory_symlink_is_scanned_once_and_cycle_does_not_loop
    payload = inventory(SYMLINK_ROOT)
    skills = payload.fetch("skills")

    assert_equal 1, skills.length
    assert_equal "linked-skill", skills.first["name"]
    assert skills.first.dig("path_info", "symlink")
    assert skills.first.dig("path_info", "realpath").end_with?("real-skills/linked-skill/SKILL.md")
  end

  def test_permission_errors_have_explicit_readability_status
    path = File.join(SPECIAL_ROOT, "permission-skill", "SKILL.md")
    File.chmod(0, path)
    payload = inventory(SPECIAL_ROOT)
    permission = by_dir(payload, "permission-skill")

    assert_equal "error", permission.dig("parse", "status")
    refute permission.dig("path_info", "readable")
    assert_match(/Permission|denied|EACCES|read failed/i, permission.dig("parse", "error"))
  ensure
    File.chmod(0o644, path) if path && File.exist?(path)
  end
end
