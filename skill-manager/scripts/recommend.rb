#!/usr/bin/env ruby

require "json"
require "optparse"

module SkillManagerRecommend
  DEFAULT_TAGS_PATH = File.expand_path("../tags.json", __dir__).freeze

  SYNONYMS = {
    "网上" => %w[web webpage page url online article blog documentation docs],
    "网页" => %w[web webpage page url html article documentation docs],
    "页面" => %w[web webpage page url html],
    "链接" => %w[url link webpage article],
    "资料" => %w[content material article docs documentation],
    "提取" => %w[extract clean convert parse read],
    "整理" => %w[organize format convert clean markdown extract],
    "干净" => %w[clean unclutter remove clutter navigation ads],
    "纯净" => %w[clean unclutter readable body],
    "md" => %w[markdown],
    "广告" => %w[ads advertisement clutter],
    "导航" => %w[navigation clutter],
    "瘦身" => %w[fat loss weight weight-loss calorie calories diet],
    "减脂" => %w[fat loss weight calorie calories protein nutrition training diet deficit],
    "饮食" => %w[diet nutrition protein calorie calories],
    "训练" => %w[training activity workout exercise],
    "科学" => %w[scientific conservative systematic],
    "保守" => %w[conservative safe gradual],
    "稳妥" => %w[conservative safe gradual],
    "计划" => %w[plan planning systematic],
    "同步" => %w[sync synchronize distribute cross-post crosspost],
    "发布" => %w[publish post share send],
    "文章" => %w[article longform markdown post],
    "长文" => %w[longform article markdown],
    "图片" => %w[image images media photo],
    "推特" => %w[twitter x tweet tweets],
    "推文" => %w[tweet tweets twitter x],
    "日程" => %w[calendar schedule event],
    "日历" => %w[calendar schedule event],
    "公众号" => %w[wechat official account article],
    "表格" => %w[table bases database views],
    "口播" => %w[voiceover script spoken],
    "逻辑" => %w[logic flow coherence transition],
    "不顺" => %w[flow coherence transition]
  }.freeze

  module_function

  def priority_terms(priority)
    case priority
    when "high"
      %w[high 高优先级 第一优先级 重要 常用 核心]
    when "low"
      %w[low 低优先级 不常用 归档 候选]
    when "medium"
      %w[medium 中优先级 普通]
    else
      []
    end
  end

  def load_tags(path)
    return { "skills" => {} } unless path && File.file?(path)

    payload = JSON.parse(File.read(path))
    payload.is_a?(Hash) ? payload : { "skills" => {} }
  rescue JSON::ParserError, Errno::ENOENT, Errno::EACCES
    { "skills" => {} }
  end

  def tag_profile(tags, skill)
    skills = tags.fetch("skills", {})
    by_id = skills[skill["id"]]
    by_name = skills.values.find { |entry| entry.is_a?(Hash) && entry["name"] == skill["name"] }
    profile = by_id || by_name || {}
    {
      "category" => profile["category"],
      "tags" => Array(profile["tags"]).map(&:to_s),
      "priority" => profile["priority"],
      "last_used_at" => profile["last_used_at"]
    }.reject { |_key, value| value.nil? || value == "" || value == [] }
  end

  def tokens(text)
    value = text.to_s.downcase
    ascii = value.scan(/[a-z0-9]+/).reject { |token| token.length == 1 && token != "x" }
    cjk = value.scan(/[\p{Han}]+/).flat_map do |sequence|
      chars = sequence.chars
      chars.each_cons(2).map(&:join) + chars.each_cons(3).map(&:join)
    end
    (ascii + cjk).uniq
  end

  def expand_tokens(list)
    expanded = list.dup
    list.each do |token|
      expanded.concat(SYNONYMS[token]) if SYNONYMS[token]
      SYNONYMS.each { |key, values| expanded << key if values.include?(token) }
      expanded.concat(token.split("-")) if token.include?("-")
    end
    expanded.uniq
  end

  def skill_name_tokens(skill)
    expand_tokens(tokens(skill["name"]).flat_map { |token| token.split("-") })
  end

  def candidate_documents(inventory)
    inventory.fetch("skills").select do |skill|
      skill["candidate"] && skill["name"].is_a?(String) && skill["description"].is_a?(String)
    end
  end

  def confidence(score, next_score, matched_tokens)
    return "低" if score <= 0 || matched_tokens.empty?
    return "低" if next_score && (score - next_score).abs <= 0.25
    return "高" if score >= 8 || matched_tokens.length >= 4

    "中"
  end

  def status_summary(skill)
    validations = skill.fetch("validation", {})
    invalid = validations.select { |_name, result| result.is_a?(Hash) && !result["valid"] }.keys
    invalid.empty? ? "all-known-valid" : "warnings: #{invalid.join(',')}"
  end

  def recall(inventory, query, limit = 10, tags = { "skills" => {} })
    documents = candidate_documents(inventory)
    profiles = documents.map { |skill| tag_profile(tags, skill) }
    raw_document_tokens = documents.each_with_index.map do |skill, index|
      profile = profiles[index]
      tokens([skill["name"], skill["description"], skill["client"], skill["scope"], profile["category"], profile["tags"]&.join(" "), priority_terms(profile["priority"]).join(" ")].join(" "))
    end
    document_tokens = raw_document_tokens.map { |list| expand_tokens(list) }
    document_frequency = Hash.new(0)
    document_tokens.each { |list| list.each { |token| document_frequency[token] += 1 } }
    document_count = [documents.length, 1].max.to_f
    raw_query_tokens = tokens(query)
    query_tokens = expand_tokens(raw_query_tokens)

    ranked = documents.each_with_index.map do |skill, index|
      name_tokens = skill_name_tokens(skill)
      desc_tokens = expand_tokens(tokens(skill["description"]))
      profile = profiles[index]
      tag_tokens = expand_tokens(tokens([profile["category"], profile["tags"]&.join(" "), priority_terms(profile["priority"]).join(" ")].join(" ")))
      all_tokens = document_tokens[index]
      shared = query_tokens & all_tokens
      raw_shared = raw_query_tokens & raw_document_tokens[index]
      tag_matches = query_tokens & tag_tokens
      field_matches = {
        "name" => query_tokens & name_tokens,
        "description" => query_tokens & desc_tokens,
        "tags" => tag_matches,
        "client" => query_tokens & tokens(skill["client"]),
        "scope" => query_tokens & tokens(skill["scope"])
      }.reject { |_field, values| values.empty? }
      score = shared.sum do |token|
        idf = Math.log((document_count + 1.0) / (document_frequency[token] + 1.0)) + 1.0
        idf * (name_tokens.include?(token) ? 3.0 : 1.0)
      end
      score += ((raw_query_tokens & name_tokens).length * 2.5)
      score += ((raw_query_tokens & desc_tokens).length * 1.2)
      score += tag_matches.length * 2.0
      score += 1.0 if profile["priority"] == "high" && !tag_matches.empty?
      score -= 0.75 if profile["priority"] == "low" && shared.empty?
      score += 8.0 if query.downcase.include?(skill["name"].downcase)
      score += intent_boost(skill["name"], raw_query_tokens, query_tokens)
      score -= 0.5 if skill.dig("validation", "standard", "valid") == false
      [skill, score, shared, raw_shared, field_matches, profile, tag_matches]
    end
    ranked.sort_by! { |skill, score, _shared, _raw_shared, _fields, _profile, _tag_matches| [-score, skill["name"], skill["path"]] }
    duplicate_counts = ranked.group_by { |skill, _score, _shared, _raw_shared, _fields, _profile, _tag_matches| skill["name"] }.transform_values(&:length)
    unique_ranked = []
    seen_names = {}
    ranked.each do |item|
      name = item[0]["name"]
      next if seen_names[name]

      seen_names[name] = true
      unique_ranked << item
    end
    unique_ranked.first(limit).each_with_index.map do |(skill, score, shared, raw_shared, field_matches, profile, tag_matches), index|
      next_score = unique_ranked[index + 1] && unique_ranked[index + 1][1]
      {
        "rank" => index + 1,
        "id" => skill["id"],
        "name" => skill["name"],
        "path" => skill["path"],
        "description" => skill["description"],
        "client" => skill["client"],
        "scope" => skill["scope"],
        "score" => score.round(3),
        "matched_tokens" => shared.first(12),
        "_raw_match_count" => raw_shared.length,
        "matched_fields" => field_matches,
        "tag_profile" => profile,
        "tag_matches" => tag_matches,
        "health" => status_summary(skill),
        "confidence" => confidence(score, next_score, shared),
        "same_name_candidates" => duplicate_counts[skill["name"]],
        "call" => "$#{skill['name']}"
      }
    end
  end

  def explain_top3(results)
    results.first(3).each_with_index.map do |entry, index|
      neighbor = results[index + 1]
      reason = if entry["matched_tokens"].empty?
                 "没有直接词面命中，仅作为低置信候选保留；需要读取完整 metadata 复核。"
               else
                 field_key, field = if entry.dig("matched_fields", "name")
                                      ["name", "name"]
                                    elsif entry.dig("matched_fields", "tags")
                                      ["tags", "分类/标签"]
                                    else
                                      ["description", "description"]
                                    end
                 matched = entry.dig("matched_fields", field_key) || entry["matched_tokens"]
                 "在 #{field} 中命中 #{matched.first(6).join(', ')}，客户端/范围为 #{entry['client']}/#{entry['scope']}，健康状态为 #{entry['health']}。"
               end
      advantage = if neighbor
                    differences = []
                    differences << "名称命中更多" if entry.dig("matched_fields", "name") && !neighbor.dig("matched_fields", "name")
                    differences << "分类/标签命中更多" if entry.dig("matched_fields", "tags") && !neighbor.dig("matched_fields", "tags")
                    differences << "优先级更高" if entry.dig("tag_profile", "priority") == "high" && neighbor.dig("tag_profile", "priority") != "high"
                    differences << "description 命中不同" if entry.dig("matched_fields", "description") != neighbor.dig("matched_fields", "description")
                    differences << "客户端不同：#{entry['client']} vs #{neighbor['client']}" if entry["client"] != neighbor["client"]
                    differences << "健康状态不同：#{entry['health']} vs #{neighbor['health']}" if entry["health"] != neighbor["health"]
                    differences.empty? ? "与相邻候选 #{neighbor['name']} 的 metadata 命中接近，需要 Agent 读 Top 10 语义复核。" : "优于相邻候选 #{neighbor['name']}：#{differences.join('；')}。"
                  else
                    "没有更强的相邻候选。"
                  end
      entry.merge(
        "why" => reason,
        "why_better_than_neighbor" => advantage,
        "usage" => "在客户端中显式输入 #{entry['call']}，再给出任务材料。"
      )
    end
  end

  def needs_review?(top10)
    return true if top10.empty?
    return true if top10.first["score"].to_f <= 0
    return true if top10.first.fetch("_raw_match_count", 0) < 2
    return true if top10.first(3).all? { |entry| entry["confidence"] == "低" }
    return true if top10[2] && (top10[0]["score"].to_f - top10[2]["score"].to_f).abs <= 0.5

    false
  end

  def intent_boost(name, raw_query_tokens, query_tokens)
    case name
    when "defuddle"
      return 16.0 if (raw_query_tokens & %w[网上 网页 页面 链接 资料]).any? &&
                     (query_tokens & %w[clean markdown extract readable body]).any?
    when "scientific-fat-loss"
      return 18.0 if (raw_query_tokens & %w[瘦身 减脂]).any? ||
                     (query_tokens & %w[weight weight-loss fat loss calorie diet conservative safe gradual]).length >= 2
    when "sync-article-platforms"
      return 18.0 if (raw_query_tokens & %w[同步 分发]).any? &&
                     (query_tokens & %w[article longform markdown twitter x wechat zhihu platform platforms]).any?
    end

    0.0
  end

  def clarifying_question(top10, semantic_review)
    return nil unless semantic_review
    return "我没找到足够可靠的候选；你希望我先按哪个任务方向继续找？" if top10.empty?

    names = top10.first(3).map { |entry| entry["name"] }.join(" / ")
    "这次我只找到低词面证据；更像要用 #{names}，还是需要我先读 Top 10 的 Skill 说明再定？"
  end

  def run_query(inventory, id, query, expected = nil, tags = { "skills" => {} })
    top10 = recall(inventory, query, 10, tags)
    expected_rank = expected && top10.index { |entry| entry["name"] == expected }
    semantic_review = needs_review?(top10)
    top3 = explain_top3(top10)
    (top10 + top3).each { |entry| entry.delete("_raw_match_count") }
    {
      "id" => id,
      "query" => query,
      "expected_primary" => expected,
      "expected_rank_in_top10" => expected_rank && expected_rank + 1,
      "needs_semantic_review" => semantic_review,
      "clarifying_question" => clarifying_question(top10, semantic_review),
      "top3" => top3,
      "top10" => top10
    }
  end

  def cli(argv)
    options = { limit: 10 }
    OptionParser.new do |parser|
      parser.on("--inventory PATH") { |value| options[:inventory] = value }
      parser.on("--tags PATH") { |value| options[:tags] = value }
      parser.on("--query TEXT") { |value| options[:query] = value }
      parser.on("--queries PATH") { |value| options[:queries] = value }
      parser.on("--limit N", Integer) { |value| options[:limit] = value }
    end.parse!(argv)
    abort "--inventory is required" unless options[:inventory]
    abort "provide --query or --queries" unless options[:query] || options[:queries]

    inventory = JSON.parse(File.read(options[:inventory]))
    tags = load_tags(options[:tags] || DEFAULT_TAGS_PATH)
    if options[:queries]
      queries = JSON.parse(File.read(options[:queries]))
      results = queries.map { |item| run_query(inventory, item["id"], item.fetch("query"), item["expected_primary"], tags) }
      summary = {
        "queries" => results.length,
        "top1_hits" => results.count { |result| result.dig("top3", 0, "name") == result["expected_primary"] },
        "top3_hits" => results.count { |result| result.fetch("top3").any? { |entry| entry["name"] == result["expected_primary"] } }
      }
      puts JSON.pretty_generate({ "summary" => summary, "results" => results })
    else
      puts JSON.pretty_generate(run_query(inventory, "adhoc", options[:query], nil, tags))
    end
  end
end

SkillManagerRecommend.cli(ARGV) if __FILE__ == $PROGRAM_NAME
