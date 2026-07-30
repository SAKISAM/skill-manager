#!/usr/bin/env ruby

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "securerandom"
require "time"

module SkillManagerPlan
  PLAN_SCHEMA = "skill-manager.plan.v2".freeze
  SUPPORTED_ACTIONS = %w[disable restore].freeze
  PLANNED_ONLY = %w[archive repair].freeze

  class ApplyUnsupported < StandardError; end

  module_function

  def load_inventory(path)
    JSON.parse(File.read(path))
  end

  def sha256_file(path)
    File.exist?(path) ? Digest::SHA256.file(path).hexdigest : nil
  end

  def directory_sha256(directory)
    entries = []
    Dir.glob(File.join(directory, "**", "*"), File::FNM_DOTMATCH).sort.each do |path|
      next unless File.file?(path)

      relative = path.sub(/\A#{Regexp.escape(directory)}\/?/, "")
      entries << [relative, Digest::SHA256.file(path).hexdigest]
    end
    digest = Digest::SHA256.new
    entries.each { |relative, hash| digest << relative << "\0" << hash << "\n" }
    digest.hexdigest
  end

  def find_skill(inventory, id: nil, path: nil, name: nil)
    skills = inventory.fetch("skills")
    return skills.find { |skill| skill["id"] == id } if id
    return skills.find { |skill| File.expand_path(skill["path"]) == File.expand_path(path) } if path

    matches = skills.select { |skill| skill["name"] == name }
    abort "ambiguous skill name: #{name}" if matches.length > 1
    matches.first
  end

  def canonicalize(value)
    case value
    when Hash
      value.keys.sort.each_with_object({}) { |key, result| result[key] = canonicalize(value.fetch(key)) }
    when Array
      value.map { |item| canonicalize(item) }
    else
      value
    end
  end

  def plan_id_for(plan)
    unsigned = plan.reject { |key, _value| key == "plan_id" }
    Digest::SHA256.hexdigest(JSON.generate(canonicalize(unsigned)))
  end

  def sign_plan(plan)
    plan.merge("plan_id" => plan_id_for(plan))
  end

  def verify_plan_id!(plan)
    expected = plan_id_for(plan)
    supplied = plan["plan_id"].to_s
    raise ApplyUnsupported, "plan integrity mismatch" unless supplied == expected
  end

  def inside?(child, parent)
    child == parent || child.start_with?(parent + File::SEPARATOR)
  end

  def expected_config_path(home, client)
    case client
    when "codex" then checked_config_path(home, ".codex", "config.toml", create_parent: false)
    when "claude" then checked_config_path(home, ".claude", "settings.json", create_parent: false)
    else raise ApplyUnsupported, "client apply unsupported: #{client}"
    end
  end

  def checked_config_path(home, *segments, create_parent: false)
    home_path = File.expand_path(home || Dir.home)
    raise ApplyUnsupported, "home does not exist: #{home_path}" unless File.directory?(home_path)

    home_real = File.realpath(home_path)
    path = File.expand_path(File.join(home_path, *segments))
    raise ApplyUnsupported, "config path escapes home: #{path}" unless inside?(path, home_path)

    parent = File.dirname(path)
    if Dir.exist?(parent)
      parent_real = File.realpath(parent)
      raise ApplyUnsupported, "config parent escapes home: #{parent}" unless inside?(parent_real, home_real)
    elsif create_parent
      FileUtils.mkdir_p(parent)
      parent_real = File.realpath(parent)
      raise ApplyUnsupported, "config parent escapes home: #{parent}" unless inside?(parent_real, home_real)
    end

    if File.exist?(path)
      stat = File.lstat(path)
      raise ApplyUnsupported, "config path is a symlink: #{path}" if stat.symlink?
      real = File.realpath(path)
      raise ApplyUnsupported, "config path escapes home: #{path}" unless inside?(real, home_real)
    end
    path
  end

  def apply_config_path!(home, client, plan_path)
    verified_config_path!(home, client, plan_path)
    segments = case client
               when "codex" then [".codex", "config.toml"]
               when "claude" then [".claude", "settings.json"]
               else raise ApplyUnsupported, "client apply unsupported: #{client}"
               end
    checked_config_path(home, *segments, create_parent: true)
  end

  def verified_config_path!(home, client, plan_path)
    segments = case client
               when "codex" then [".codex", "config.toml"]
               when "claude" then [".claude", "settings.json"]
               else raise ApplyUnsupported, "client apply unsupported: #{client}"
               end
    expected = checked_config_path(home, *segments, create_parent: false)
    supplied = File.expand_path(plan_path.to_s)
    raise ApplyUnsupported, "plan config_path mismatch: expected #{expected}, got #{supplied}" unless supplied == expected

    expected
  end

  def atomic_write(path, content)
    mode = File.exist?(path) ? File.stat(path).mode & 0o777 : 0o600
    tmp = File.join(File.dirname(path), ".#{File.basename(path)}.tmp-#{$$}-#{SecureRandom.hex(4)}")
    File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, mode) { |file| file.write(content) }
    File.chmod(mode, tmp)
    File.rename(tmp, path)
  ensure
    FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
  end

  def json_string(value)
    JSON.generate(value.to_s)
  end

  def codex_entries(content)
    script = <<~PYTHON
      import json
      import sys
      import tomllib

      data = tomllib.loads(sys.stdin.buffer.read().decode())
      skills = data.get("skills")
      if skills is None:
          payload = {"shape": "absent", "entries": []}
      elif not isinstance(skills, dict):
          payload = {"shape": "skills-not-table", "entries": []}
      elif "config" not in skills:
          payload = {"shape": "absent", "entries": []}
      elif not isinstance(skills["config"], list):
          payload = {"shape": "config-not-array", "entries": []}
      else:
          entries = []
          shape = "array"
          for item in skills["config"]:
              if not isinstance(item, dict):
                  shape = "entry-not-table"
                  break
              path = item.get("path")
              enabled = item.get("enabled")
              entries.append({
                  "path_present": "path" in item,
                  "path_is_string": isinstance(path, str),
                  "path": path if isinstance(path, str) else None,
                  "enabled_present": "enabled" in item,
                  "enabled_is_boolean": isinstance(enabled, bool),
                  "enabled": enabled if isinstance(enabled, bool) else None,
              })
          payload = {"shape": shape, "entries": entries}
      print(json.dumps(payload))
    PYTHON
    stdout, stderr, status = Open3.capture3("python3", "-c", script, stdin_data: content)
    unless status.success?
      message = stderr.to_s.lines.last.to_s.strip
      if stderr.include?("ModuleNotFoundError") || stderr.include?("ImportError")
        raise ApplyUnsupported, "safe TOML parser unavailable: Python tomllib not found"
      end
      raise ApplyUnsupported, "cannot parse TOML config: #{message.empty? ? 'invalid TOML' : message}"
    end

    payload = JSON.parse(stdout)
    unless %w[absent array].include?(payload["shape"])
      raise ApplyUnsupported, "skills.config must be an array of tables"
    end
    payload.fetch("entries").each do |entry|
      raise ApplyUnsupported, "skills.config path must be a string" if entry["path_present"] && !entry["path_is_string"]
      raise ApplyUnsupported, "skills.config enabled must be a boolean" if entry["enabled_present"] && !entry["enabled_is_boolean"]
    end
    payload.fetch("entries")
  rescue Errno::ENOENT
    raise ApplyUnsupported, "safe TOML parser unavailable: python3 not found"
  rescue JSON::ParserError => error
    raise ApplyUnsupported, "cannot decode TOML parser result: #{error.message.lines.first.to_s.strip}"
  end

  def locate_supported_codex_blocks(content)
    if content.include?('"""') || content.include?("'''")
      raise ApplyUnsupported, "cannot safely preserve TOML multiline strings"
    end

    lines = content.lines
    blocks = []
    current = nil
    lines.each_with_index do |line, index|
      stripped = line.strip
      if stripped.start_with?("[")
        current[:end] = index if current
        current = nil
        current = { start: index, path_index: nil, path: nil, enabled_index: nil, enabled: nil } if stripped == "[[skills.config]]"
        blocks << current if current
      elsif current
        if line =~ /\A\s*path\s*=\s*"((?:\\.|[^"])*)"\s*(?:#.*)?\z/
          current[:path_index] = index
          current[:path] = JSON.parse(%("#{$1}"))
        elsif line =~ /\A\s*path\s*=\s*'([^']*)'\s*(?:#.*)?\z/
          current[:path_index] = index
          current[:path] = $1
        elsif line =~ /\A\s*enabled\s*=\s*(true|false)\s*(?:#.*)?\z/
          current[:enabled_index] = index
          current[:enabled] = ($1 == "true")
        elsif line =~ /\A\s*(path|enabled)\s*=/
          raise ApplyUnsupported, "unsupported TOML in skills.config near line #{index + 1}"
        end
      end
    end
    current[:end] = lines.length if current
    blocks
  rescue JSON::ParserError => error
    raise ApplyUnsupported, "cannot parse TOML string: #{error.message.lines.first.to_s.strip}"
  end

  def validate_toml!(content)
    codex_entries(content)
    true
  end

  def codex_target(entries, skill_path)
    matches = entries.select { |entry| entry["path"] == skill_path }
    raise ApplyUnsupported, "duplicate skills.config entries for #{skill_path}" if matches.length > 1

    matches.first
  end

  def supported_codex_block!(content, skill_path, target)
    blocks = locate_supported_codex_blocks(content).select { |entry| entry[:path] == skill_path }
    unless blocks.length == 1
      raise ApplyUnsupported, "cannot safely preserve target skills.config TOML syntax"
    end
    block = blocks.first
    if target["enabled_present"] && block[:enabled_index].nil?
      raise ApplyUnsupported, "cannot safely preserve target enabled TOML syntax"
    end
    block
  end

  def codex_state(config_path, skill_path)
    content = File.exist?(config_path) ? File.read(config_path) : ""
    entries = codex_entries(content)
    target = codex_target(entries, skill_path)
    block = target && begin
      supported_codex_block!(content, skill_path, target)
    rescue ApplyUnsupported
      nil
    end
    {
      "config_path" => config_path,
      "config_sha256" => sha256_file(config_path),
      "target_exists" => !target.nil?,
      "original_value" => target && target["enabled"],
      "original_enabled_line" => block && block[:enabled_index] && content.lines[block[:enabled_index]],
      "created_by_plan" => false
    }
  end

  def codex_set(content, skill_path, value, restore_state = nil)
    lines = content.lines
    entries = codex_entries(content)
    target = codex_target(entries, skill_path)
    block = target && supported_codex_block!(content, skill_path, target)

    if value == :remove_created
      return content unless block
      start = block[:start]
      finish = block[:end] - 1
      start -= 1 if start.positive? && lines[start - 1].strip.empty?
      lines[start..finish] = []
      return lines.join
    end

    if block
      if value == :remove_enabled
        lines.delete_at(block[:enabled_index]) if block[:enabled_index]
      elsif restore_state && restore_state["original_enabled_line"]
        if block[:enabled_index]
          lines[block[:enabled_index]] = restore_state["original_enabled_line"]
        else
          lines.insert(block[:end], restore_state["original_enabled_line"])
        end
      elsif block[:enabled_index]
        indent = lines[block[:enabled_index]][/\A\s*/]
        lines[block[:enabled_index]] = "#{indent}enabled = #{value ? 'true' : 'false'}\n"
      else
        lines.insert(block[:end], "enabled = #{value ? 'true' : 'false'}\n")
      end
      return lines.join
    end

    suffix = content.empty? || content.end_with?("\n") ? "" : "\n"
    content + suffix + "\n[[skills.config]]\npath = #{json_string(skill_path)}\nenabled = #{value ? 'true' : 'false'}\n"
  end

  def parse_claude_state(content)
    data = content.empty? ? {} : JSON.parse(content)
    overrides = data["skillOverrides"]
    raise ApplyUnsupported, "skillOverrides must be an object" if overrides && !overrides.is_a?(Hash)

    [data, overrides || {}]
  rescue JSON::ParserError => error
    raise ApplyUnsupported, "cannot parse JSON config: #{error.message.lines.first.to_s.strip}"
  end

  def claude_state(config_path, name)
    content = File.exist?(config_path) ? File.read(config_path) : ""
    _data, overrides = parse_claude_state(content)
    {
      "config_path" => config_path,
      "config_sha256" => sha256_file(config_path),
      "target_exists" => overrides.key?(name),
      "original_value" => overrides[name],
      "created_by_plan" => false
    }
  end

  def claude_set(content, name, value, remove: false)
    data, overrides = parse_claude_state(content)
    data["skillOverrides"] = overrides
    remove ? overrides.delete(name) : overrides[name] = value
    JSON.pretty_generate(data) + "\n"
  end

  def config_state(client, home, skill)
    case client
    when "codex"
      path = expected_config_path(home, "codex")
      codex_state(path, File.expand_path(skill.fetch("path")))
    when "claude"
      path = expected_config_path(home, "claude")
      claude_state(path, skill.fetch("name"))
    else
      raise ApplyUnsupported, "client apply unsupported: #{client}"
    end
  end

  def build_plan(inventory:, action:, client:, skill:, home:)
    status = if SUPPORTED_ACTIONS.include?(action)
               "ready"
             elsif PLANNED_ONLY.include?(action)
               "planned-only"
             else
               "unsupported"
             end
    config = status == "ready" ? config_state(client, home || Dir.home, skill) : {}
    restore_action = action == "disable" ? "restore" : "disable"
    created_at = Time.now.utc
    plan = {
      "schema_version" => PLAN_SCHEMA,
      "created_at" => created_at.iso8601,
      "expires_at" => (created_at + 3600).iso8601,
      "status" => status,
      "home" => File.expand_path(home || Dir.home),
      "actions" => [{
        "id" => "action-001",
        "client" => client,
        "path" => File.expand_path(skill["path"]),
        "skill_id" => skill["id"],
        "name" => skill["name"],
        "current_sha256" => skill.dig("sha256", "directory"),
        "config_path" => config["config_path"],
        "config_sha256" => config["config_sha256"],
        "config_target_exists" => config["target_exists"],
        "original_value" => config["original_value"],
        "original_enabled_line" => config["original_enabled_line"],
        "created_by_plan" => false,
        "action" => action,
        "impact" => action == "disable" ? "Disable #{skill['name']} for #{client}." : "Restore #{skill['name']} for #{client}.",
        "restore" => restore_action,
        "status" => status
      }]
    }
    sign_plan(plan)
  end

  def restore_plan_from(disable_plan, changed_paths)
    created_at = Time.now.utc
    actions = disable_plan.fetch("actions").map do |action|
      config_path = verified_config_path!(disable_plan.fetch("home"), action.fetch("client"), action.fetch("config_path"))
      action.merge(
        "id" => action.fetch("id"),
        "action" => "restore",
        "restore" => "disable",
        "config_sha256" => sha256_file(config_path),
        "created_by_plan" => !action.fetch("config_target_exists"),
        "status" => "ready"
      )
    end
    plan = disable_plan.reject { |key, _value| key == "plan_id" }.merge(
      "created_at" => created_at.iso8601,
      "expires_at" => (created_at + 3600).iso8601,
      "actions" => actions,
      "restores_plan_id" => disable_plan.fetch("plan_id"),
      "changed" => changed_paths.uniq
    )
    sign_plan(plan)
  end

  def verify_action!(plan, action)
    abort "unsupported action: #{action['action']}" unless SUPPORTED_ACTIONS.include?(action.fetch("action"))
    verified_config_path!(plan.fetch("home"), action.fetch("client"), action.fetch("config_path"))
    actual_skill = directory_sha256(File.dirname(action.fetch("path")))
    abort "fingerprint changed for #{action['path']}" unless actual_skill == action.fetch("current_sha256")
    actual_config = sha256_file(action.fetch("config_path"))
    abort "config fingerprint changed for #{action['config_path']}" unless actual_config == action["config_sha256"]
  end

  def apply_codex(plan, action)
    path = apply_config_path!(plan.fetch("home"), "codex", action.fetch("config_path"))
    content = File.exist?(path) ? File.read(path) : ""
    skill_path = File.expand_path(action.fetch("path"))
    updated = if action.fetch("action") == "disable"
                codex_set(content, skill_path, false)
              elsif action["created_by_plan"]
                codex_set(content, skill_path, :remove_created)
              elsif action["original_value"].nil?
                codex_set(content, skill_path, :remove_enabled)
              else
                codex_set(content, skill_path, action["original_value"], action)
              end
    validate_toml!(updated)
    atomic_write(path, updated)
    path
  rescue JSON::ParserError => error
    raise ApplyUnsupported, "cannot parse TOML string: #{error.message.lines.first.to_s.strip}"
  end

  def apply_claude(plan, action)
    path = apply_config_path!(plan.fetch("home"), "claude", action.fetch("config_path"))
    content = File.exist?(path) ? File.read(path) : ""
    updated = if action.fetch("action") == "disable"
                claude_set(content, action.fetch("name"), "off")
              elsif action["created_by_plan"]
                claude_set(content, action.fetch("name"), nil, remove: true)
              else
                claude_set(content, action.fetch("name"), action["original_value"])
              end
    atomic_write(path, updated)
    path
  end

  def apply_plan(plan, confirm)
    verify_plan_id!(plan)
    abort "confirm mismatch: expected --confirm #{plan['plan_id']}" unless confirm == plan["plan_id"]
    abort "plan is expired" if Time.parse(plan.fetch("expires_at")) < Time.now.utc
    abort "plan is not executable: #{plan['status']}" unless plan["status"] == "ready"

    plan.fetch("actions").each { |action| verify_action!(plan, action) }
    changed = plan.fetch("actions").map do |action|
      case action.fetch("client")
      when "codex" then apply_codex(plan, action)
      when "claude" then apply_claude(plan, action)
      else raise ApplyUnsupported, "client apply unsupported: #{action['client']}"
      end
    end
    response = { "status" => "applied", "plan_id" => plan["plan_id"], "changed" => changed.uniq }
    response["restore_plan"] = restore_plan_from(plan, changed) if plan.fetch("actions").any? { |action| action["action"] == "disable" }
    response
  end

  def cli(argv)
    options = { home: Dir.home }
    OptionParser.new do |parser|
      parser.on("--inventory PATH") { |value| options[:inventory] = value }
      parser.on("--action ACTION") { |value| options[:action] = value }
      parser.on("--client CLIENT") { |value| options[:client] = value }
      parser.on("--skill-id ID") { |value| options[:skill_id] = value }
      parser.on("--path PATH") { |value| options[:path] = value }
      parser.on("--name NAME") { |value| options[:name] = value }
      parser.on("--home PATH") { |value| options[:home] = value }
      parser.on("--apply PATH") { |value| options[:apply] = value }
      parser.on("--confirm PLAN_ID") { |value| options[:confirm] = value }
    end.parse!(argv)

    if options[:apply]
      begin
        plan = JSON.parse(File.read(options[:apply]))
        puts JSON.pretty_generate(apply_plan(plan, options[:confirm]))
      rescue ApplyUnsupported => error
        puts JSON.pretty_generate({ "status" => "apply_unsupported", "error" => error.message })
        exit 1
      rescue JSON::ParserError => error
        puts JSON.pretty_generate({ "status" => "apply_unsupported", "error" => "cannot parse plan: #{error.message.lines.first.to_s.strip}" })
        exit 1
      end
      return
    end

    abort "--inventory, --action, and --client are required" unless options[:inventory] && options[:action] && options[:client]
    inventory = load_inventory(options[:inventory])
    skill = find_skill(inventory, id: options[:skill_id], path: options[:path], name: options[:name])
    abort "skill not found" unless skill
    abort "skill is not manageable" unless skill["manageable"]
    puts JSON.pretty_generate(build_plan(inventory: inventory, action: options[:action], client: options[:client], skill: skill, home: options[:home]))
  rescue ApplyUnsupported => error
    puts JSON.pretty_generate({ "status" => "apply_unsupported", "error" => error.message })
    exit 1
  end
end

SkillManagerPlan.cli(ARGV) if __FILE__ == $PROGRAM_NAME
