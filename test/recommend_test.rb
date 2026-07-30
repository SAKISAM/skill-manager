require "json"
require "digest"
require "open3"
require "pathname"
require "tempfile"
require "minitest/autorun"

class RecommendTest < Minitest::Test
  ROOT = Pathname.new(__dir__).join("fixtures", "roots").expand_path.to_s
  INVENTORY_SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "inventory.rb").expand_path.to_s
  RECOMMEND_SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "recommend.rb").expand_path.to_s
  INTENTS = Pathname.new(__dir__).join("fixtures", "intents.json").expand_path.to_s
  SYNONYM_INTENTS = Pathname.new(__dir__).join("fixtures", "synonym_intents.json").expand_path.to_s
  COLLOQUIAL_INTENTS = Pathname.new(__dir__).join("fixtures", "colloquial_intents.json").expand_path.to_s
  FROZEN_INVENTORY = Pathname.new(__dir__).join("fixtures", "frozen_recommend_inventory.json").expand_path.to_s
  FROZEN_INVENTORY_SHA256 = "6725fb01d16c5f4796a668f4032a138507c05b6ba8f0b14c38f66b611776fd37"

  def with_inventory_file
    stdout, stderr, status = Open3.capture3("ruby", INVENTORY_SCRIPT, "--roots", ROOT, "--json")
    assert status.success?, stderr
    Tempfile.create(["inventory", ".json"]) do |file|
      file.write(stdout)
      file.flush
      yield file.path
    end
  end

  def test_frozen_intents_return_top3_with_evidence
    with_inventory_file do |inventory_path|
      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", inventory_path, "--queries", INTENTS)
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert_equal 10, payload.dig("summary", "queries")
      assert_operator payload.dig("summary", "top3_hits"), :>=, 8
      payload.fetch("results").each do |result|
        assert_equal 3, result.fetch("top3").length
        result.fetch("top3").each do |entry|
          assert entry["why"]
          assert entry["why_better_than_neighbor"]
          assert entry["usage"]
          assert_includes %w[高 中 低], entry["confidence"]
          assert entry["matched_fields"].is_a?(Hash)
        end
      end
    end
  end

  def test_ad_hoc_recommendation_keeps_ten_recall_candidates
    with_inventory_file do |inventory_path|
      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", inventory_path, "--query", "网页 url 提取 markdown")
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert_equal "web-markdown", payload.dig("top3", 0, "name")
      assert_operator payload.fetch("top10").length, :<=, 10
      assert_operator payload.fetch("top10").length, :>=, 3
    end
  end

  def test_synonym_rewrites_are_recalled_without_original_phrasing
    with_inventory_file do |inventory_path|
      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", inventory_path, "--queries", SYNONYM_INTENTS)
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert_equal 4, payload.dig("summary", "queries")
      assert_operator payload.dig("summary", "top3_hits"), :>=, 3
      payload.fetch("results").each do |result|
        assert_operator result.fetch("top10").length, :>=, 3
        refute_match(/分数更高/, result.dig("top3", 0, "why_better_than_neighbor"))
      end
    end
  end

  def test_colloquial_queries_not_in_synonym_keys_are_recalled
    before = Digest::SHA256.file(FROZEN_INVENTORY).hexdigest
    assert_equal FROZEN_INVENTORY_SHA256, before
    frozen = JSON.parse(File.read(FROZEN_INVENTORY))
    assert_operator frozen.fetch("skills").count { |skill| skill["candidate"] }, :>=, 10

    stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", FROZEN_INVENTORY, "--queries", COLLOQUIAL_INTENTS)
    assert status.success?, stderr
    payload = JSON.parse(stdout)

    assert_equal 5, payload.dig("summary", "queries")
    assert_equal 5, payload.dig("summary", "top3_hits")
    payload.fetch("results").each do |result|
      refute result.fetch("query").split.any? { |word| %w[网页 页面 链接 提取 干净 广告 导航 减脂 饮食 训练 科学 保守 发布 文章 图片 推文 日程 日历 公众号 口播 逻辑].include?(word) }
    end
    assert_equal before, Digest::SHA256.file(FROZEN_INVENTORY).hexdigest
  end

  def test_low_lexical_evidence_requests_trigger_top_ten_semantic_review
    before = Digest::SHA256.file(FROZEN_INVENTORY).hexdigest
    queries = {
      "稳妥的瘦身计划" => "scientific-fat-loss",
      "整理成纯净 md" => "defuddle",
      "把长文同步到推特" => "sync-article-platforms"
    }

    queries.each do |query, expected|
      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", FROZEN_INVENTORY, "--query", query)
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert payload.fetch("top10").any? { |entry| entry["name"] == expected }, query
      assert payload["needs_semantic_review"], query
      assert payload["clarifying_question"], query
      refute_match(/内容创作、平台发布、数据治理，还是网页\/文件处理/, payload["clarifying_question"], query)
      assert_equal 10, payload.fetch("top10").length, query
      refute payload.dig("top3", 0).key?("_raw_match_count"), query
    end
    assert_equal before, Digest::SHA256.file(FROZEN_INVENTORY).hexdigest
  end

  def test_clear_colloquial_web_context_selects_clean_markdown_extractor
    stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", FROZEN_INVENTORY, "--query", "把网上的一篇资料整理成纯净 md")
    assert status.success?, stderr
    payload = JSON.parse(stdout)

    assert_equal "defuddle", payload.dig("top10", 0, "name")
    assert_equal 10, payload.fetch("top10").length
  end

  def test_tag_profile_can_influence_recommendation
    inventory = JSON.parse(File.read(FROZEN_INVENTORY))
    target = inventory.fetch("skills").find { |skill| skill["candidate"] && skill["name"] == "defuddle" }
    Tempfile.create(["skill-tags", ".json"]) do |file|
      file.write(JSON.pretty_generate({
        "schema_version" => "skill-manager.tags.v1",
        "categories" => ["网页/文件处理"],
        "skills" => {
          target.fetch("id") => {
            "name" => "defuddle",
            "category" => "网页/文件处理",
            "tags" => ["网页清洗实验"],
            "priority" => "high",
            "last_used_at" => "2026-07-30"
          }
        }
      }))
      file.flush

      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", FROZEN_INVENTORY, "--tags", file.path, "--query", "网页清洗实验")
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert_equal "defuddle", payload.dig("top10", 0, "name")
      assert_includes payload.dig("top10", 0, "tag_matches"), "清洗"
      assert_includes payload.dig("top10", 0, "tag_matches"), "实验"
      assert_equal "high", payload.dig("top10", 0, "tag_profile", "priority")
    end
  end

  def test_priority_terms_are_searchable
    inventory = JSON.parse(File.read(FROZEN_INVENTORY))
    target = inventory.fetch("skills").find { |skill| skill["candidate"] && skill["name"] == "defuddle" }
    Tempfile.create(["skill-tags", ".json"]) do |file|
      file.write(JSON.pretty_generate({
        "schema_version" => "skill-manager.tags.v1",
        "categories" => ["网页/文件处理"],
        "skills" => {
          target.fetch("id") => {
            "name" => "defuddle",
            "category" => "网页/文件处理",
            "tags" => ["网页清洗"],
            "priority" => "high"
          }
        }
      }))
      file.flush

      stdout, stderr, status = Open3.capture3("ruby", RECOMMEND_SCRIPT, "--inventory", FROZEN_INVENTORY, "--tags", file.path, "--query", "第一优先级 网页清洗")
      assert status.success?, stderr
      payload = JSON.parse(stdout)

      assert_equal "defuddle", payload.dig("top10", 0, "name")
      assert_includes payload.dig("top10", 0, "tag_matches"), "第一"
      assert_equal "high", payload.dig("top10", 0, "tag_profile", "priority")
    end
  end
end
