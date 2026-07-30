require "open3"
require "base64"
require "json"
require "pathname"
require "tempfile"
require "minitest/autorun"

class DashboardTest < Minitest::Test
  DASHBOARD_SCRIPT = Pathname.new(__dir__).join("..", "skill-manager", "scripts", "dashboard.rb").expand_path.to_s
  FROZEN_INVENTORY = Pathname.new(__dir__).join("fixtures", "frozen_recommend_inventory.json").expand_path.to_s
  TAGS = Pathname.new(__dir__).join("..", "skill-manager", "tags.example.json").expand_path.to_s

  def test_dashboard_renders_standalone_html
    Tempfile.create(["skill-dashboard", ".html"]) do |file|
      stdout, stderr, status = Open3.capture3("ruby", DASHBOARD_SCRIPT, "--inventory", FROZEN_INVENTORY, "--tags", TAGS, "--output", file.path)

      assert status.success?, stderr
      assert_empty stdout
      html = File.read(file.path)
      assert_includes html, "<title>Skill 管理看板</title>"
      assert_includes html, "encodedInventory"
      assert_includes html, "encodedTags"
      assert_includes html, 'TextDecoder("utf-8")'
      assert_includes html, "客户端分布"
      assert_includes html, "分类与标签"
      assert_includes html, "待分类"
      assert_includes html, "导出标签 JSON"
      assert_includes html, "久未使用"
      assert_includes html, "高优先级"
      assert_includes html, "lastUsedInput"
      assert_includes html, "priorityInput"
      encoded_tags = html[/const encodedTags = "([^"]+)";/, 1]
      decoded_tags = JSON.parse(Base64.decode64(encoded_tags))
      assert_includes decoded_tags.fetch("categories"), "Web"
      assert decoded_tags.fetch("skills").values.any? { |meta| meta["priority"] == "high" }
      assert decoded_tags.fetch("skills").values.all? { |meta| meta.key?("last_used_at") }
      assert_operator html.bytesize, :>, 40_000
    end
  end
end
