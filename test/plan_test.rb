require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "tempfile"
require "tmpdir"
require "minitest/autorun"

class PlanTest < Minitest::Test
  ROOT = Pathname.new(__dir__).join("fixtures", "roots").expand_path.to_s
  INVENTORY_SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "inventory.rb").expand_path.to_s
  PLAN_SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "plan.rb").expand_path.to_s
  VALID_SKILL = File.join(ROOT, "valid-skill", "SKILL.md")

  def setup
    @skill_original = File.read(VALID_SKILL)
    @tmpdirs = []
  end

  def teardown
    File.write(VALID_SKILL, @skill_original)
    @tmpdirs.reverse_each { |dir| FileUtils.rm_rf(dir) }
  end

  def tmp_home
    dir = Dir.mktmpdir("skill-manager-home")
    @tmpdirs << dir
    FileUtils.mkdir_p(File.join(dir, ".codex"))
    FileUtils.mkdir_p(File.join(dir, ".claude"))
    dir
  end

  def empty_home
    dir = Dir.mktmpdir("skill-manager-empty-home")
    @tmpdirs << dir
    dir
  end

  def sha(path)
    Digest::SHA256.file(path).hexdigest
  end

  def inventory_file
    stdout, stderr, status = Open3.capture3("ruby", INVENTORY_SCRIPT, "--roots", ROOT, "--json")
    assert status.success?, stderr
    file = Tempfile.new(["inventory", ".json"])
    file.write(stdout)
    file.flush
    file
  end

  def write_plan(json)
    file = Tempfile.new(["plan", ".json"])
    file.write(JSON.pretty_generate(json))
    file.flush
    file
  end

  def plan_file(home:, action: "disable", client: "codex")
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", action, "--client", client, "--name", "valid-skill", "--home", home)
    inv.close!
    assert status.success?, stderr.empty? ? stdout : stderr
    file = Tempfile.new(["plan", ".json"])
    file.write(stdout)
    file.flush
    [file, JSON.parse(stdout)]
  end

  def apply(plan_file, plan)
    Open3.capture3("ruby", PLAN_SCRIPT, "--apply", plan_file.path, "--confirm", plan.fetch("plan_id"))
  end

  def codex_config_for(home, enabled: true)
    path = File.join(home, ".codex", "config.toml")
    File.write(path, <<~TOML)
      title = "keep-me"

      [[skills.config]]
      path = "#{VALID_SKILL}"
      enabled = #{enabled ? "true" : "false"}

      [[skills.config]]
      path = "/elsewhere/SKILL.md"
      enabled = true
    TOML
    path
  end

  def codex_single_quote_config_for(home, enabled: true)
    path = File.join(home, ".codex", "config.toml")
    File.write(path, <<~TOML)
      title = 'keep-me'

      [[skills.config]]
      path = '#{VALID_SKILL}'
      enabled = #{enabled ? "true" : "false"}
    TOML
    path
  end

  def codex_custom_config_for(home, body)
    path = File.join(home, ".codex", "config.toml")
    File.write(path, "title = \"keep-me\"\n\n#{body}")
    path
  end

  def claude_config_for(home, value_marker)
    path = File.join(home, ".claude", "settings.json")
    overrides = { "unrelated-skill" => "on" }
    overrides["valid-skill"] = value_marker unless value_marker == :absent
    File.write(path, JSON.pretty_generate({ "theme" => "keep-me", "skillOverrides" => overrides }) + "\n")
    path
  end

  def test_apply_without_confirm_fails_and_config_is_unchanged
    home = tmp_home
    config = codex_config_for(home)
    before = sha(config)
    file, = plan_file(home: home, client: "codex")
    _stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--apply", file.path)

    refute status.success?
    assert_match(/confirm mismatch/, stderr)
    assert_equal before, sha(config)
  ensure
    file&.close!
  end

  def test_plan_generation_is_read_only_and_does_not_create_client_dirs
    home = empty_home
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", "disable", "--client", "codex", "--name", "valid-skill", "--home", home)

    assert status.success?, stderr
    payload = JSON.parse(stdout)
    assert_equal "ready", payload["status"]
    refute Dir.exist?(File.join(home, ".codex"))
    refute Dir.exist?(File.join(home, ".claude"))
    assert_nil payload.dig("actions", 0, "config_sha256")
  ensure
    inv&.close!
  end

  def test_apply_after_skill_tamper_fails_before_writing
    home = tmp_home
    config = codex_config_for(home)
    before = sha(config)
    file, plan = plan_file(home: home, client: "codex")
    File.write(VALID_SKILL, @skill_original + "\nTampered.\n")
    _stdout, stderr, status = apply(file, plan)

    refute status.success?
    assert_match(/fingerprint changed/, stderr)
    assert_equal before, sha(config)
  ensure
    file&.close!
  end

  def test_apply_after_config_tamper_fails_before_writing
    home = tmp_home
    config = codex_config_for(home)
    before_plan_file, before_plan = plan_file(home: home, client: "codex")
    File.write(config, File.read(config) + "\n# changed after plan\n")
    changed = sha(config)
    _stdout, stderr, status = apply(before_plan_file, before_plan)

    refute status.success?
    assert_match(/config fingerprint changed/, stderr)
    assert_equal changed, sha(config)
  ensure
    before_plan_file&.close!
  end

  def test_apply_rejects_plan_config_path_mismatch
    home = tmp_home
    config = codex_config_for(home)
    before = sha(config)
    file, plan = plan_file(home: home, client: "codex")
    outside = File.join(Dir.mktmpdir("skill-manager-outside"), "config.toml")
    @tmpdirs << File.dirname(outside)
    plan["actions"][0]["config_path"] = outside
    bad_plan = write_plan(plan)
    stdout, stderr, status = apply(bad_plan, plan)

    refute status.success?
    assert_empty stderr
    payload = JSON.parse(stdout)
    assert_equal "apply_unsupported", payload["status"]
    assert_match(/plan integrity mismatch/, payload["error"])
    assert_equal before, sha(config)
  ensure
    file&.close!
    bad_plan&.close!
  end

  def test_old_confirmation_cannot_redirect_plan_from_home_a_to_home_b
    home_a = tmp_home
    home_b = tmp_home
    config_a = codex_config_for(home_a)
    config_b = codex_config_for(home_b, enabled: false)
    before_a = sha(config_a)
    before_b = sha(config_b)
    original_file, plan = plan_file(home: home_a, client: "codex")
    plan["home"] = home_b
    plan["actions"][0]["config_path"] = config_b
    plan["actions"][0]["config_sha256"] = before_b
    attack_file = write_plan(plan)

    stdout, stderr, status = apply(attack_file, plan)

    refute status.success?
    assert_empty stderr
    assert_match(/plan integrity mismatch/, JSON.parse(stdout).fetch("error"))
    assert_equal before_a, sha(config_a)
    assert_equal before_b, sha(config_b)
  ensure
    original_file&.close!
    attack_file&.close!
  end

  def test_modifying_action_client_or_skill_path_invalidates_plan
    home = tmp_home
    config = codex_config_for(home)
    before = sha(config)
    original_file, original_plan = plan_file(home: home, client: "codex")
    mutations = {
      "action" => ->(plan) { plan["actions"][0]["action"] = "restore" },
      "client" => ->(plan) { plan["actions"][0]["client"] = "claude" },
      "Skill path" => ->(plan) { plan["actions"][0]["path"] = File.join(ROOT, "compat-skill", "SKILL.md") }
    }

    mutations.each do |label, mutate|
      plan = JSON.parse(JSON.generate(original_plan))
      mutate.call(plan)
      attack_file = write_plan(plan)
      stdout, stderr, status = apply(attack_file, plan)

      refute status.success?, label
      assert_empty stderr, label
      assert_match(/plan integrity mismatch/, JSON.parse(stdout).fetch("error"), label)
      assert_equal before, sha(config), label
    ensure
      attack_file&.close!
    end
  ensure
    original_file&.close!
  end

  def test_every_plan_content_leaf_is_covered_by_plan_id
    home = tmp_home
    config = codex_config_for(home)
    before = sha(config)
    original_file, original_plan = plan_file(home: home, client: "codex")
    leaf_paths = []
    visit = nil
    visit = lambda do |value, path|
      case value
      when Hash
        value.each { |key, child| visit.call(child, path + [key]) unless path.empty? && key == "plan_id" }
      when Array
        value.each_with_index { |child, index| visit.call(child, path + [index]) }
      else
        leaf_paths << path
      end
    end
    visit.call(original_plan, [])

    leaf_paths.each do |path|
      plan = JSON.parse(JSON.generate(original_plan))
      parent = path[0...-1].reduce(plan) { |value, key| value.fetch(key) }
      key = path.last
      original = parent.fetch(key)
      parent[key] = case original
                    when String then "#{original}-tampered"
                    when TrueClass, FalseClass then !original
                    when NilClass then "tampered"
                    when Numeric then original + 1
                    else raise "unhandled plan leaf: #{original.class}"
                    end
      attack_file = write_plan(plan)
      begin
        stdout, stderr, status = apply(attack_file, plan)
        refute status.success?, path.join(".")
        assert_empty stderr, path.join(".")
        assert_match(/plan integrity mismatch/, JSON.parse(stdout).fetch("error"), path.join("."))
        assert_equal before, sha(config), path.join(".")
      ensure
        attack_file.close!
      end
    end
  ensure
    original_file&.close!
  end

  def test_codex_disable_then_restore_returns_config_sha
    home = tmp_home
    config = codex_config_for(home, enabled: true)
    before = sha(config)
    disable_file, disable_plan = plan_file(home: home, client: "codex")
    stdout, stderr, status = apply(disable_file, disable_plan)
    assert status.success?, stderr
    applied = JSON.parse(stdout)
    assert_equal "applied", applied["status"]
    assert_match(/enabled = false/, File.read(config))

    restore_file = write_plan(applied.fetch("restore_plan"))
    restore_plan = JSON.parse(File.read(restore_file.path))
    _stdout, stderr, status = apply(restore_file, restore_plan)
    assert status.success?, stderr
    assert_equal before, sha(config)
  ensure
    disable_file&.close!
    restore_file&.close!
  end

  def test_codex_single_quote_toml_path_disable_then_restore
    home = tmp_home
    config = codex_single_quote_config_for(home, enabled: true)
    before = sha(config)
    disable_file, disable_plan = plan_file(home: home, client: "codex")
    assert disable_plan.dig("actions", 0, "config_target_exists")
    stdout, stderr, status = apply(disable_file, disable_plan)
    assert status.success?, stderr
    assert_match(/enabled = false/, File.read(config))

    restore_file = write_plan(JSON.parse(stdout).fetch("restore_plan"))
    restore_plan = JSON.parse(File.read(restore_file.path))
    _stdout, stderr, status = apply(restore_file, restore_plan)
    assert status.success?, stderr
    assert_equal before, sha(config)
  ensure
    disable_file&.close!
    restore_file&.close!
  end

  def test_legal_but_unsupported_toml_never_gets_modified_or_duplicated
    variants = {
      "quoted path key" => %([[skills.config]]\n"path" = "#{VALID_SKILL}"\nenabled = true\n),
      "spaced array header" => %([[ skills.config ]]\npath = "#{VALID_SKILL}"\nenabled = true\n),
      "quoted config header" => %([[skills."config"]]\npath = "#{VALID_SKILL}"\nenabled = true\n),
      "multiline path string" => %([[skills.config]]\npath = """#{VALID_SKILL}"""\nenabled = true\n)
    }

    variants.each do |label, body|
      home = tmp_home
      config = codex_custom_config_for(home, body)
      before = sha(config)
      file, plan = plan_file(home: home, client: "codex")
      assert plan.dig("actions", 0, "config_target_exists"), label

      stdout, stderr, status = apply(file, plan)

      refute status.success?, label
      assert_empty stderr, label
      payload = JSON.parse(stdout)
      assert_equal "apply_unsupported", payload["status"], label
      assert_match(/cannot safely preserve/, payload["error"], label)
      assert_equal before, sha(config), label
      assert_equal 1, File.read(config).scan(VALID_SKILL).length, label
    ensure
      file&.close!
    end
  end

  def test_claude_disable_then_restore_absent_on_and_user_invocable_only
    [:absent, "on", "user-invocable-only"].each do |original|
      home = tmp_home
      config = claude_config_for(home, original)
      before = sha(config)
      disable_file, disable_plan = plan_file(home: home, client: "claude")
      stdout, stderr, status = apply(disable_file, disable_plan)
      assert status.success?, stderr
      disabled = JSON.parse(File.read(config))
      assert_equal "off", disabled.fetch("skillOverrides").fetch("valid-skill")
      assert_equal "on", disabled.fetch("skillOverrides").fetch("unrelated-skill")

      restore_file = write_plan(JSON.parse(stdout).fetch("restore_plan"))
      restore_plan = JSON.parse(File.read(restore_file.path))
      _stdout, stderr, status = apply(restore_file, restore_plan)
      assert status.success?, stderr
      assert_equal before, sha(config), "Claude restore did not return original SHA for #{original.inspect}"
      restored = JSON.parse(File.read(config))
      if original == :absent
        refute restored.fetch("skillOverrides").key?("valid-skill")
      else
        assert_equal original, restored.fetch("skillOverrides").fetch("valid-skill")
      end
    ensure
      disable_file&.close!
      restore_file&.close!
    end
  end

  def test_bad_codex_toml_is_rejected_without_a_plan_or_write
    home = tmp_home
    config = File.join(home, ".codex", "config.toml")
    bad = "[[skills.config]]\npath = [broken\n"
    File.write(config, bad)
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", "disable", "--client", "codex", "--name", "valid-skill", "--home", home)

    refute status.success?
    assert_empty stderr
    payload = JSON.parse(stdout)
    assert_equal "apply_unsupported", payload["status"]
    assert_match(/cannot parse TOML/, payload["error"])
    assert_equal bad, File.read(config)
  ensure
    inv&.close!
  end

  def test_bad_claude_json_is_rejected_without_a_plan_or_write
    home = tmp_home
    config = File.join(home, ".claude", "settings.json")
    bad = "{ broken json"
    File.write(config, bad)
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", "disable", "--client", "claude", "--name", "valid-skill", "--home", home)

    refute status.success?
    assert_empty stderr
    assert_equal "apply_unsupported", JSON.parse(stdout)["status"]
    assert_equal bad, File.read(config)
  ensure
    inv&.close!
  end

  def test_restore_plan_integrity_is_checked_before_writing
    home = tmp_home
    config = codex_config_for(home, enabled: true)
    disable_file, disable_plan = plan_file(home: home, client: "codex")
    stdout, stderr, status = apply(disable_file, disable_plan)
    assert status.success?, stderr
    disabled_sha = sha(config)
    restore_plan = JSON.parse(stdout).fetch("restore_plan")
    restore_plan["actions"][0]["original_value"] = false
    restore_file = write_plan(restore_plan)

    stdout, stderr, status = apply(restore_file, restore_plan)

    refute status.success?
    assert_empty stderr
    assert_match(/plan integrity mismatch/, JSON.parse(stdout).fetch("error"))
    assert_equal disabled_sha, sha(config)
  ensure
    disable_file&.close!
    restore_file&.close!
  end

  def test_config_symlink_and_parent_escape_are_rejected
    home = tmp_home
    outside = Dir.mktmpdir("skill-manager-outside")
    @tmpdirs << outside
    FileUtils.rm_rf(File.join(home, ".codex"))
    File.symlink(outside, File.join(home, ".codex"))
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", "disable", "--client", "codex", "--name", "valid-skill", "--home", home)
    refute status.success?
    assert_empty stderr
    assert_equal "apply_unsupported", JSON.parse(stdout)["status"]
  ensure
    inv&.close!
  end

  def test_config_file_symlink_is_rejected
    home = tmp_home
    outside = Dir.mktmpdir("skill-manager-outside")
    @tmpdirs << outside
    outside_config = File.join(outside, "config.toml")
    File.write(outside_config, "")
    File.symlink(outside_config, File.join(home, ".codex", "config.toml"))
    inv = inventory_file
    stdout, stderr, status = Open3.capture3("ruby", PLAN_SCRIPT, "--inventory", inv.path, "--action", "disable", "--client", "codex", "--name", "valid-skill", "--home", home)

    refute status.success?
    assert_empty stderr
    payload = JSON.parse(stdout)
    assert_equal "apply_unsupported", payload["status"]
    assert_match(/symlink/, payload["error"])
  ensure
    inv&.close!
  end
end
