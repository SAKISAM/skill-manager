#!/usr/bin/env ruby

require "digest"
require "find"
require "json"
require "open3"
require "optparse"
require "time"
require "yaml"

module SkillManagerInventory
  SCHEMA_VERSION = "skill-manager.inventory.v1".freeze
  ARTIFACT_SEGMENTS = %w[.update-backups venv .venv site-packages node_modules __pycache__].freeze
  STANDARD_KEYS = %w[name description license compatibility metadata allowed-tools].freeze
  CLAUDE_KEYS = (STANDARD_KEYS + %w[
    disable-model-invocation when_to_use argument-hint arguments user-invocable
    disallowed-tools context agent background effort hooks paths
  ]).freeze

  module_function

  def default_roots
    ["~/.codex/skills", "~/.agents/skills", "~/.claude/skills"].map { |path| File.expand_path(path) }
  end

  def parse_roots(values)
    return default_roots if values.empty?

    values.flat_map { |value| value.split(File::PATH_SEPARATOR) }.map { |path| File.expand_path(path) }
  end

  def safe_yaml(text)
    YAML.safe_load(text, [], [], false) || {}
  rescue ArgumentError
    YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false) || {}
  end

  def frontmatter(raw)
    return [{}, raw, "missing_frontmatter", nil] unless raw.start_with?("---\n") || raw.start_with?("---\r\n")

    lines = raw.lines
    close_index = lines[1..].to_a.index { |line| line.strip == "---" }
    return [{}, raw, "unterminated_frontmatter", nil] unless close_index

    close_line = close_index + 1
    yaml_text = lines[1...close_line].join
    metadata = safe_yaml(yaml_text)
    metadata = {} unless metadata.is_a?(Hash)
    [metadata, lines[(close_line + 1)..].to_a.join, "ok", nil]
  rescue Psych::Exception, EncodingError, ArgumentError => error
    [{}, raw.to_s, "error", "#{error.class}: #{error.message.lines.first.to_s.strip}"]
  end

  def file_sha256(path)
    Digest::SHA256.file(path).hexdigest
  rescue Errno::ENOENT, Errno::EACCES
    nil
  end

  def directory_sha256(directory)
    directory = File.realpath(directory) rescue directory
    entries = []
    Find.find(directory) do |path|
      next unless File.file?(path)

      relative = path.sub(/\A#{Regexp.escape(directory)}\/?/, "")
      entries << [relative, file_sha256(path)]
    rescue Errno::ENOENT, Errno::EACCES
      next
    end
    digest = Digest::SHA256.new
    entries.compact.sort.each { |relative, hash| digest << relative << "\0" << hash.to_s << "\n" }
    digest.hexdigest
  end

  def strip_code_blocks(markdown)
    markdown.gsub(/^(```|~~~).*?^\1\s*$/m, "")
  end

  def relative_references(markdown, skill_dir)
    stripped = strip_code_blocks(markdown)
    stripped.scan(/\[[^\]]*\]\(([^)]+)\)/).flatten.each_with_object([]) do |target, refs|
      clean = target.split("#", 2).first.to_s.strip
      next if clean.empty? || clean.match?(/\A(?:[a-z][a-z0-9+.-]*:|#|\/)/i)

      resolved = File.expand_path(clean, skill_dir)
      next unless resolved == skill_dir || resolved.start_with?(skill_dir + File::SEPARATOR)

      refs << { "target" => clean, "path" => resolved, "exists" => File.exist?(resolved), "status" => File.exist?(resolved) ? "ok" : "suspect" }
    end.uniq
  end

  def client_for_root(root)
    segments = File.expand_path(root).split(File::SEPARATOR)
    segments.each_cons(2) do |left, right|
      return "codex" if left == ".codex" && right == "skills"
      return "agents" if left == ".agents" && right == "skills"
      return "claude" if left == ".claude" && right == "skills"
    end

    "custom"
  end

  def discovery(path, root)
    relative = path.sub(/\A#{Regexp.escape(root)}\/?/, "")
    segments = relative.split(File::SEPARATOR)
    return ["system", true, false, "bundled system skill"] if segments.include?(".system")

    artifact = segments.find { |segment| ARTIFACT_SEGMENTS.include?(segment) || (segment.start_with?(".") && segment != ".system") }
    return ["artifact", false, false, "artifact path segment: #{artifact}"] if artifact

    ["user", true, true, nil]
  end

  def standard_validation(metadata, directory_name, parse_status)
    errors = []
    if parse_status != "ok"
      errors << "frontmatter #{parse_status}"
      return { "status" => "invalid", "valid" => false, "errors" => errors }
    end

    keys = metadata.keys.map(&:to_s)
    unknown = keys - STANDARD_KEYS
    name = metadata["name"]
    description = metadata["description"]

    errors << "missing or non-string name" unless name.is_a?(String)
    if name.is_a?(String)
      errors << "name must be 1-64 characters" unless name.length.between?(1, 64)
      errors << "name must use lowercase letters, digits, and single hyphens" unless name.match?(/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/)
      errors << "name must match parent directory" unless name == directory_name
    end
    errors << "missing or non-string description" unless description.is_a?(String)
    errors << "description must be 1-1024 characters" if description.is_a?(String) && !description.length.between?(1, 1024)
    errors << "unknown frontmatter keys: #{unknown.sort.join(', ')}" unless unknown.empty?

    { "status" => errors.empty? ? "valid" : "invalid", "valid" => errors.empty?, "errors" => errors }
  end

  def codex_validator_path
    return nil if ENV["SKILL_MANAGER_CODEX_VALIDATOR"] == ""
    return File.expand_path(ENV["SKILL_MANAGER_CODEX_VALIDATOR"]) if ENV["SKILL_MANAGER_CODEX_VALIDATOR"] && File.file?(ENV["SKILL_MANAGER_CODEX_VALIDATOR"])

    path = File.expand_path("~/.codex/skills/.system/skill-creator/scripts/quick_validate.py")
    File.file?(path) ? path : nil
  end

  def builtin_codex_validation(metadata, parse_status)
    return { "status" => "invalid", "valid" => false, "errors" => ["frontmatter #{parse_status}"] } if parse_status != "ok"

    keys = metadata.keys.map(&:to_s)
    errors = []
    errors << "compatibility is rejected by current Codex validator" if keys.include?("compatibility")
    errors << "missing or non-string name" unless metadata["name"].is_a?(String)
    errors << "missing or non-string description" unless metadata["description"].is_a?(String)
    { "status" => errors.empty? ? "valid" : "invalid", "valid" => errors.empty?, "errors" => errors }
  end

  def codex_validation(metadata, parse_status, skill_dir, client)
    return { "status" => "not_applicable", "valid" => nil, "errors" => ["unknown client root; Codex compatibility not inferred"] } unless %w[codex agents].include?(client)

    validator = codex_validator_path
    return { "status" => "validator_unavailable", "valid" => nil, "errors" => ["Codex quick_validate.py not found"] } unless validator

    stdout, stderr, status = Open3.capture3("python3", validator, skill_dir)
    message = [stdout, stderr].join.strip
    { "status" => status.success? ? "valid" : "invalid", "valid" => status.success?, "errors" => status.success? ? [] : [message] }
  end

  def claude_validation(metadata, parse_status, client)
    return { "status" => "not_applicable", "valid" => nil, "errors" => ["unknown client root; Claude compatibility not inferred"] } unless client == "claude"
    return { "status" => "invalid", "valid" => false, "errors" => ["frontmatter #{parse_status}"] } if parse_status != "ok"

    keys = metadata.keys.map(&:to_s)
    unknown = keys - CLAUDE_KEYS
    errors = []
    errors << "unknown frontmatter keys: #{unknown.sort.join(', ')}" unless unknown.empty?
    errors << "missing or non-string name" unless metadata["name"].is_a?(String)
    errors << "missing or non-string description" unless metadata["description"].is_a?(String)
    { "status" => errors.empty? ? "valid" : "invalid", "valid" => errors.empty?, "errors" => errors }
  end

  def stable_id(root, skill_path)
    relative = skill_path.sub(/\A#{Regexp.escape(root)}\/?/, "")
    Digest::SHA256.hexdigest([File.expand_path(root), relative].join("\0"))[0, 16]
  end

  def path_info(path)
    stat = File.lstat(path)
    realpath = (File.realpath(path) rescue nil)
    expanded = File.expand_path(path)
    {
      "symlink" => stat.symlink? || (realpath && realpath != expanded),
      "readable" => File.readable?(path),
      "realpath" => realpath
    }
  rescue Errno::ENOENT, Errno::EACCES => error
    { "symlink" => false, "readable" => false, "realpath" => nil, "error" => "#{error.class}: #{error.message}" }
  end

  def inside?(child, parent)
    child == parent || child.start_with?(parent + File::SEPARATOR)
  end

  def skill_files(root)
    root = File.expand_path(root)
    root_real = File.realpath(root)
    stack = [root]
    visited_dirs = {}
    seen_files = {}
    files = []

    until stack.empty?
      current = stack.pop
      real = File.realpath(current)
      next unless inside?(real, root_real)
      next if visited_dirs[real]

      visited_dirs[real] = true
      Dir.children(current).sort.reverse_each do |name|
        path = File.join(current, name)
        stat = File.lstat(path)
        if stat.directory? || stat.symlink? && File.directory?(path)
          target = File.realpath(path) rescue nil
          stack << path if target && inside?(target, root_real)
        elsif File.file?(path) && File.basename(path) == "SKILL.md"
          real_file = File.realpath(path) rescue File.expand_path(path)
          next if seen_files[real_file]

          seen_files[real_file] = true
          files << File.expand_path(path)
        end
      rescue Errno::EACCES, Errno::ENOENT, Errno::ELOOP
        next
      end
    end
    files.sort
  rescue Errno::ENOENT, Errno::EACCES
    []
  end

  def scan_skill(path, root)
    raw = File.read(path, encoding: "UTF-8")
    metadata, body, parse_status, parse_error = frontmatter(raw)
    dir = File.dirname(path)
    scope, candidate, manageable, reason = discovery(path, root)
    client = client_for_root(root)
    standard = standard_validation(metadata, File.basename(dir), parse_status)
    {
      "id" => stable_id(root, path),
      "path" => path,
      "root" => root,
      "client" => client,
      "directory_name" => File.basename(dir),
      "scope" => scope,
      "candidate" => candidate,
      "manageable" => manageable,
      "discovery_reason" => reason,
      "name" => metadata["name"],
      "description" => metadata["description"],
      "frontmatter_keys" => metadata.keys.map(&:to_s).sort,
      "path_info" => path_info(path),
      "sha256" => { "file" => Digest::SHA256.hexdigest(raw), "directory" => directory_sha256(dir) },
      "references" => parse_status == "ok" ? relative_references(body, dir) : [],
      "parse" => { "status" => parse_status, "error" => parse_error },
      "validation" => { "standard" => standard, "codex" => codex_validation(metadata, parse_status, dir, client), "claude" => claude_validation(metadata, parse_status, client) }
    }
  rescue EncodingError, Errno::EACCES => error
    dir = File.dirname(path)
    scope, candidate, manageable, reason = discovery(path, root)
    {
      "id" => stable_id(root, path),
      "path" => path,
      "root" => root,
      "client" => client_for_root(root),
      "directory_name" => File.basename(dir),
      "scope" => scope,
      "candidate" => candidate,
      "manageable" => manageable,
      "discovery_reason" => reason,
      "path_info" => path_info(path),
      "sha256" => { "file" => file_sha256(path), "directory" => directory_sha256(dir) },
      "references" => [],
      "parse" => { "status" => "error", "error" => "#{error.class}: #{error.message}" },
      "validation" => {
        "standard" => { "status" => "invalid", "valid" => false, "errors" => ["read failed"] },
        "codex" => { "status" => "invalid", "valid" => false, "errors" => ["read failed"] },
        "claude" => { "status" => "invalid", "valid" => false, "errors" => ["read failed"] }
      }
    }
  end

  def duplicate_groups(skills)
    skills.select { |skill| skill["candidate"] && skill["name"].is_a?(String) && !skill["name"].empty? }
          .group_by { |skill| skill["name"] }
          .select { |_name, entries| entries.length > 1 }
          .map do |name, entries|
            by_hash = entries.group_by { |entry| entry.dig("sha256", "directory") }
            hashes = by_hash.keys.uniq
            exact_sets = by_hash.select { |_hash, members| members.length > 1 }.map do |hash, members|
              {
                "directory_sha256" => hash,
                "entries" => members.map { |entry| { "id" => entry["id"], "path" => entry["path"], "scope" => entry["scope"], "client" => entry["client"] } }
              }
            end
            {
              "name" => name,
              "kind" => hashes.length == 1 ? "exact-copy" : "same-name-different-content",
              "has_exact_copy" => !exact_sets.empty?,
              "has_same_name_different_content" => hashes.length > 1,
              "exact_copy_sets" => exact_sets,
              "directory_sha256_values" => hashes,
              "entries" => entries.map { |entry| { "id" => entry["id"], "path" => entry["path"], "scope" => entry["scope"], "client" => entry["client"] } }
            }
          end.sort_by { |group| [group["name"], group["kind"]] }
  end

  def scan(roots)
    skills = []
    roots.each do |root|
      next unless File.directory?(root)

      skill_files(root).each do |path|
        skills << scan_skill(File.expand_path(path), root)
      end
    end
    skills.sort_by! { |skill| skill["path"] }
    candidates = skills.select { |skill| skill["candidate"] }
    names = skills.map { |skill| skill["name"] }.select { |name| name.is_a?(String) && !name.empty? }
    candidate_names = candidates.map { |skill| skill["name"] }.select { |name| name.is_a?(String) && !name.empty? }
    duplicates = duplicate_groups(skills)

    {
      "schema_version" => SCHEMA_VERSION,
      "generated_at" => Time.now.utc.iso8601,
      "roots" => roots,
      "summary" => {
        "skill_files" => skills.length,
        "unique_names" => names.uniq.length,
        "duplicate_name_groups" => names.group_by(&:itself).count { |_name, list| list.length > 1 },
        "catalog_candidates" => candidates.length,
        "candidate_unique_names" => candidate_names.uniq.length,
        "candidate_duplicate_name_groups" => duplicates.length,
        "parse_errors" => skills.count { |skill| skill.dig("parse", "status") == "error" },
        "standard_invalid" => skills.count { |skill| skill.dig("validation", "standard", "valid") == false },
        "codex_invalid" => skills.count { |skill| skill.dig("validation", "codex", "valid") == false },
        "claude_invalid" => skills.count { |skill| skill.dig("validation", "claude", "valid") == false },
        "validator_unavailable" => skills.count { |skill| skill.dig("validation", "codex", "status") == "validator_unavailable" }
      },
      "duplicates" => duplicates,
      "skills" => skills
    }
  end

  def cli(argv)
    options = { roots: [], pretty: false }
    OptionParser.new do |parser|
      parser.on("--root PATH") { |value| options[:roots] << value }
      parser.on("--roots PATHS") { |value| options[:roots] << value }
      parser.on("--json") { options[:json] = true }
      parser.on("--pretty") { options[:pretty] = true }
    end.parse!(argv)
    payload = scan(parse_roots(options[:roots]))
    puts(options[:pretty] ? JSON.pretty_generate(payload) : JSON.generate(payload))
  end
end

SkillManagerInventory.cli(ARGV) if __FILE__ == $PROGRAM_NAME
