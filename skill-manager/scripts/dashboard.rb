#!/usr/bin/env ruby

require "base64"
require "json"
require "optparse"
require "time"

module SkillManagerDashboard
  module_function

  DEFAULT_TAGS = {
    "schema_version" => "skill-manager.tags.v1",
    "categories" => %w[内容创作 网页/文件处理 数据/知识库 运营发布 健康/生活 开发/工具 可视化/设计 个人管理 未分类],
    "skills" => {}
  }.freeze

  def normalized_tags(tags)
    source = tags.is_a?(Hash) ? tags : {}
    {
      "schema_version" => "skill-manager.tags.v1",
      "categories" => Array(source["categories"]).map(&:to_s).reject(&:empty?) | DEFAULT_TAGS.fetch("categories"),
      "skills" => source["skills"].is_a?(Hash) ? source["skills"] : {}
    }
  end

  def html(inventory, tags = DEFAULT_TAGS)
    encoded = Base64.strict_encode64(JSON.generate(inventory))
    encoded_tags = Base64.strict_encode64(JSON.generate(normalized_tags(tags)))
    generated_at = Time.now.iso8601

    <<~HTML
      <!doctype html>
      <html lang="zh-CN">
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Skill 管理看板</title>
        <style>
          :root {
            color-scheme: light;
            --bg: #f6f7f9;
            --panel: #ffffff;
            --ink: #17202a;
            --muted: #657181;
            --line: #d9dee7;
            --accent: #0f766e;
            --accent-soft: #d8f3ee;
            --warn: #b45309;
            --danger: #b91c1c;
            --ok: #15803d;
            --blue: #2563eb;
            --shadow: 0 1px 2px rgba(15, 23, 42, 0.07);
          }

          * { box-sizing: border-box; }
          body {
            margin: 0;
            min-height: 100vh;
            background: var(--bg);
            color: var(--ink);
            font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
          }

          header {
            border-bottom: 1px solid var(--line);
            background: #fbfcfd;
          }

          .wrap {
            width: min(1280px, calc(100vw - 32px));
            margin: 0 auto;
          }

          .topbar {
            min-height: 72px;
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 16px;
          }

          h1 {
            margin: 0;
            font-size: 24px;
            font-weight: 720;
            letter-spacing: 0;
          }

          .subtle { color: var(--muted); }

          .stamp {
            text-align: right;
            font-size: 12px;
            color: var(--muted);
          }

          main { padding: 22px 0 40px; }

          .metrics {
            display: grid;
            grid-template-columns: repeat(8, minmax(0, 1fr));
            gap: 12px;
            margin-bottom: 16px;
          }

          .metric, .panel, .skill-row {
            background: var(--panel);
            border: 1px solid var(--line);
            border-radius: 8px;
            box-shadow: var(--shadow);
          }

          .metric {
            padding: 14px;
            min-height: 88px;
          }

          .metric .value {
            font-size: 28px;
            line-height: 1;
            font-weight: 760;
            margin-bottom: 8px;
          }

          .metric .label {
            color: var(--muted);
            font-size: 12px;
          }

          .grid {
            display: grid;
            grid-template-columns: 1.15fr 0.85fr;
            gap: 16px;
            margin-bottom: 16px;
          }

          .panel { padding: 16px; }

          .panel h2 {
            margin: 0 0 12px;
            font-size: 15px;
            letter-spacing: 0;
          }

          .bars {
            display: grid;
            gap: 10px;
          }

          .bar-line {
            display: grid;
            grid-template-columns: 92px 1fr 44px;
            gap: 10px;
            align-items: center;
          }

          .bar-track {
            height: 10px;
            background: #edf0f4;
            border-radius: 999px;
            overflow: hidden;
          }

          .bar-fill {
            height: 100%;
            width: var(--w);
            background: var(--accent);
          }

          .risk-list {
            display: grid;
            gap: 8px;
          }

          .risk {
            display: flex;
            justify-content: space-between;
            gap: 12px;
            padding: 9px 10px;
            border: 1px solid var(--line);
            border-radius: 6px;
            background: #fbfcfd;
          }

          .toolbar {
            display: grid;
            grid-template-columns: minmax(220px, 1fr) repeat(4, minmax(140px, 180px));
            gap: 10px;
            margin-bottom: 12px;
          }

          input, select, button {
            width: 100%;
            min-height: 38px;
            border: 1px solid var(--line);
            border-radius: 6px;
            padding: 8px 10px;
            background: #fff;
            color: var(--ink);
            font: inherit;
          }

          button {
            width: auto;
            cursor: pointer;
            background: var(--accent);
            color: #fff;
            border-color: var(--accent);
            font-weight: 650;
          }

          button.secondary {
            background: #fff;
            color: var(--accent);
          }

          .tag-actions {
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 12px;
            flex-wrap: wrap;
          }

          .tag-summary {
            display: flex;
            gap: 8px;
            flex-wrap: wrap;
          }

          .skill-list {
            display: grid;
            gap: 8px;
            max-height: 640px;
            overflow: auto;
            padding-right: 2px;
          }

          .skill-row {
            display: grid;
            grid-template-columns: 1fr auto;
            gap: 14px;
            padding: 12px;
          }

          .skill-name {
            display: flex;
            align-items: center;
            gap: 8px;
            font-weight: 700;
            min-width: 0;
          }

          .skill-name code {
            white-space: nowrap;
            overflow: hidden;
            text-overflow: ellipsis;
          }

          .desc {
            margin-top: 5px;
            color: #374151;
            display: -webkit-box;
            -webkit-line-clamp: 2;
            -webkit-box-orient: vertical;
            overflow: hidden;
          }

          .path {
            margin-top: 6px;
            color: var(--muted);
            font-size: 12px;
            white-space: nowrap;
            overflow: hidden;
            text-overflow: ellipsis;
          }

          .tag-editor {
            display: grid;
            grid-template-columns: minmax(140px, 180px) minmax(120px, 150px) minmax(150px, 180px) minmax(180px, 1fr);
            gap: 8px;
            margin-top: 10px;
          }

          .badges {
            display: flex;
            justify-content: flex-end;
            align-items: start;
            flex-wrap: wrap;
            gap: 6px;
            min-width: 210px;
          }

          .badge {
            display: inline-flex;
            align-items: center;
            min-height: 24px;
            padding: 3px 8px;
            border-radius: 999px;
            border: 1px solid var(--line);
            background: #fff;
            color: #344054;
            font-size: 12px;
            white-space: nowrap;
          }

          .badge.ok { color: var(--ok); border-color: #bbf7d0; background: #f0fdf4; }
          .badge.warn { color: var(--warn); border-color: #fed7aa; background: #fff7ed; }
          .badge.danger { color: var(--danger); border-color: #fecaca; background: #fef2f2; }
          .badge.info { color: var(--blue); border-color: #bfdbfe; background: #eff6ff; }

          table {
            width: 100%;
            border-collapse: collapse;
          }

          th, td {
            border-bottom: 1px solid var(--line);
            padding: 9px 8px;
            text-align: left;
            vertical-align: top;
          }

          th {
            color: var(--muted);
            font-weight: 650;
            font-size: 12px;
          }

          td code { word-break: break-word; }

          .empty {
            color: var(--muted);
            padding: 18px;
            border: 1px dashed var(--line);
            border-radius: 8px;
            text-align: center;
          }

          @media (max-width: 920px) {
            .metrics { grid-template-columns: repeat(2, minmax(0, 1fr)); }
            .grid { grid-template-columns: 1fr; }
            .toolbar { grid-template-columns: 1fr 1fr; }
            .skill-row { grid-template-columns: 1fr; }
            .badges { justify-content: flex-start; min-width: 0; }
            .tag-editor { grid-template-columns: 1fr; }
          }

          @media (max-width: 560px) {
            .wrap { width: min(100vw - 20px, 1280px); }
            .topbar { align-items: flex-start; flex-direction: column; padding: 14px 0; }
            .stamp { text-align: left; }
            .metrics { grid-template-columns: 1fr; }
            .toolbar { grid-template-columns: 1fr; }
          }
        </style>
      </head>
      <body>
        <header>
          <div class="wrap topbar">
            <div>
              <h1>Skill 管理看板</h1>
              <div class="subtle" id="rootSummary"></div>
            </div>
            <div class="stamp">
              <div>看板生成时间 #{escape_html(generated_at)}</div>
              <div id="inventoryGenerated"></div>
            </div>
          </div>
        </header>

        <main class="wrap">
          <section class="metrics" id="metrics"></section>

          <section class="panel" style="margin-bottom:16px">
            <div class="tag-actions">
              <div>
                <h2>分类与标签</h2>
                <div class="subtle" id="tagReminder"></div>
              </div>
              <div class="tag-summary" id="categorySummary"></div>
              <button id="exportTags" type="button">导出标签 JSON</button>
            </div>
          </section>

          <section class="grid">
            <div class="panel">
              <h2>客户端分布</h2>
              <div class="bars" id="clientBars"></div>
            </div>
            <div class="panel">
              <h2>健康队列</h2>
              <div class="risk-list" id="riskList"></div>
            </div>
          </section>

          <section class="panel">
            <h2>Skill 列表</h2>
            <div class="toolbar">
              <input id="search" type="search" placeholder="搜索名称、描述、路径">
              <select id="clientFilter"></select>
              <select id="scopeFilter"></select>
              <select id="healthFilter">
                <option value="all">全部健康状态</option>
                <option value="ok">已知校验通过</option>
                <option value="warning">有警告</option>
                <option value="parse">解析问题</option>
                <option value="reference">引用问题</option>
              </select>
              <select id="categoryFilter"></select>
            </div>
            <div class="skill-list" id="skillList"></div>
          </section>

          <section class="grid" style="margin-top:16px">
            <div class="panel">
              <h2>重名 Skill</h2>
              <div id="duplicates"></div>
            </div>
            <div class="panel">
              <h2>解析与引用问题</h2>
              <div id="issues"></div>
            </div>
          </section>
        </main>

        <script>
          const encodedInventory = "#{encoded}";
          const encodedTags = "#{encoded_tags}";
          const inventory = decodeBase64Json(encodedInventory);
          const embeddedTags = decodeBase64Json(encodedTags);
          const skills = inventory.skills || [];
          const summary = inventory.summary || {};
          const duplicates = inventory.duplicates || [];
          const tagStorageKey = "skill-manager.tags.v1";

          const $ = (id) => document.getElementById(id);
          function decodeBase64Json(encoded) {
            const binary = atob(encoded);
            const bytes = Uint8Array.from(binary, (char) => char.charCodeAt(0));
            return JSON.parse(new TextDecoder("utf-8").decode(bytes));
          }

          const countBy = (items, key) => items.reduce((acc, item) => {
            const value = item[key] || "unknown";
            acc[value] = (acc[value] || 0) + 1;
            return acc;
          }, {});
          const validState = (skill, key) => skill.validation && skill.validation[key] && skill.validation[key].valid;
          const hasWarning = (skill) => ["standard", "codex", "claude"].some((key) => validState(skill, key) === false);
          const parseIssue = (skill) => (skill.parse && skill.parse.status) !== "ok";
          const referenceIssue = (skill) => (skill.references || []).some((ref) => ref.status !== "ok");
          const text = (value) => String(value == null ? "" : value);
          const clientLabels = { codex: "Codex", agents: "Agents", claude: "Claude", custom: "自定义", unknown: "未知" };
          const scopeLabels = { user: "用户", system: "系统", artifact: "排除项", unknown: "未知" };
          const healthLabels = { ok: "通过", warning: "警告", parse: "解析问题", reference: "引用问题" };
          const duplicateKindLabels = { "exact-copy": "完全重复", "same-name-different-content": "同名不同内容" };
          const defaultCategory = "未分类";
          const priorityLabels = { high: "高优先级", medium: "中优先级", low: "低优先级" };
          const staleDays = 90;
          let tagState = loadTagState();

          function loadTagState() {
            try {
              const saved = JSON.parse(localStorage.getItem(tagStorageKey) || "null");
              return mergeTags(embeddedTags, saved);
            } catch (_error) {
              return normalizeTags(embeddedTags);
            }
          }

          function mergeTags(base, override) {
            const normalizedBase = normalizeTags(base || {});
            const normalizedOverride = override ? normalizeTags(override) : { categories: [], skills: {} };
            return {
              schema_version: "skill-manager.tags.v1",
              categories: Array.from(new Set([...normalizedBase.categories, ...normalizedOverride.categories, defaultCategory].filter(Boolean))),
              skills: { ...normalizedBase.skills, ...normalizedOverride.skills }
            };
          }

          function normalizeTags(source) {
            const categories = Array.from(new Set([...(source.categories || []), defaultCategory].filter(Boolean)));
            return {
              schema_version: "skill-manager.tags.v1",
              categories,
              skills: source.skills && typeof source.skills === "object" ? source.skills : {}
            };
          }

          function skillKey(skill) {
            return skill.id || skill.path || skill.name || "";
          }

          function tagMeta(skill) {
            const key = skillKey(skill);
            const meta = tagState.skills[key] || {};
            return {
              category: meta.category || defaultCategory,
              tags: Array.isArray(meta.tags) ? meta.tags : [],
              priority: meta.priority || "medium",
              last_used_at: meta.last_used_at || "",
              notes: meta.notes || ""
            };
          }

          function hasUserTags(skill) {
            return Boolean(tagState.skills[skillKey(skill)]);
          }

          function saveTagState() {
            localStorage.setItem(tagStorageKey, JSON.stringify(tagState));
          }

          function badge(label, tone) {
            return `<span class="badge ${tone || ""}">${escapeHtml(label)}</span>`;
          }

          function escapeHtml(value) {
            return text(value).replace(/[&<>"']/g, (ch) => ({
              "&": "&amp;",
              "<": "&lt;",
              ">": "&gt;",
              '"': "&quot;",
              "'": "&#39;"
            }[ch]));
          }

          function metric(label, value, tone) {
            return `<div class="metric"><div class="value" style="color:${tone || "var(--ink)"}">${escapeHtml(value)}</div><div class="label">${escapeHtml(label)}</div></div>`;
          }

          function renderMetrics() {
            $("metrics").innerHTML = [
              metric("Skill 文件", summary.skill_files || skills.length),
              metric("推荐候选", summary.catalog_candidates || skills.filter((s) => s.candidate).length, "var(--accent)"),
              metric("唯一名称", summary.unique_names || new Set(skills.map((s) => s.name)).size),
              metric("重名分组", summary.duplicate_name_groups || duplicates.length, "var(--warn)"),
              metric("解析错误", summary.parse_errors || skills.filter(parseIssue).length, "var(--danger)"),
              metric("可管理", skills.filter((s) => s.manageable).length, "var(--blue)"),
              metric("待分类", untaggedCandidates().length, "var(--warn)"),
              metric("久未使用", staleSkills().length, "var(--warn)")
            ].join("");
          }

          function renderBars() {
            const counts = countBy(skills, "client");
            const max = Math.max(...Object.values(counts), 1);
            $("clientBars").innerHTML = Object.entries(counts).sort((a, b) => b[1] - a[1]).map(([client, count]) => {
              const width = Math.max(4, Math.round((count / max) * 100));
              return `<div class="bar-line"><div>${escapeHtml(clientLabels[client] || client)}</div><div class="bar-track"><div class="bar-fill" style="--w:${width}%"></div></div><strong>${count}</strong></div>`;
            }).join("");
          }

          function renderRiskList() {
            const risks = [
              ["标准格式未通过", summary.standard_invalid || 0, "danger"],
              ["Codex 校验未通过", summary.codex_invalid || 0, "warn"],
              ["Claude 兼容问题", summary.claude_invalid || 0, "warn"],
              ["引用问题", skills.filter(referenceIssue).length, "warn"],
              ["新 Skill 待分类", untaggedCandidates().length, "warn"],
              ["高优先级 Skill", highPrioritySkills().length, "info"],
              ["90 天未使用/未知", staleSkills().length, "warn"],
              ["已排除项", skills.filter((s) => s.scope === "artifact").length, "info"]
            ];
            $("riskList").innerHTML = risks.map(([label, value, tone]) =>
              `<div class="risk"><span>${escapeHtml(label)}</span>${badge(value, tone)}</div>`
            ).join("");
          }

          function optionList(id, label, values) {
            const select = $(id);
            select.innerHTML = `<option value="all">${escapeHtml(label)}</option>` + values.sort().map((value) =>
              `<option value="${escapeHtml(value)}">${escapeHtml(clientLabels[value] || scopeLabels[value] || value)}</option>`
            ).join("");
          }

          function skillHealth(skill) {
            if (parseIssue(skill)) return "parse";
            if (referenceIssue(skill)) return "reference";
            if (hasWarning(skill)) return "warning";
            return "ok";
          }

          function untaggedCandidates() {
            return skills.filter((skill) => skill.candidate && !hasUserTags(skill));
          }

          function highPrioritySkills() {
            return skills.filter((skill) => skill.candidate && tagMeta(skill).priority === "high");
          }

          function staleSkills() {
            const cutoff = Date.now() - staleDays * 24 * 60 * 60 * 1000;
            return skills.filter((skill) => {
              if (!skill.candidate) return false;
              const lastUsed = tagMeta(skill).last_used_at;
              if (!lastUsed) return true;
              const time = Date.parse(lastUsed);
              return Number.isNaN(time) || time < cutoff;
            });
          }

          function renderCategorySummary() {
            const counts = tagState.categories.reduce((acc, category) => {
              acc[category] = 0;
              return acc;
            }, {});
            skills.filter((skill) => skill.candidate).forEach((skill) => {
              const category = tagMeta(skill).category;
              counts[category] = (counts[category] || 0) + 1;
            });
            $("tagReminder").textContent = untaggedCandidates().length
              ? `${untaggedCandidates().length} 个候选 Skill 还没有打标签；新装 Skill 会自动出现在这里。另有 ${staleSkills().length} 个候选 Skill 没有最近使用记录或超过 ${staleDays} 天未用。`
              : `所有候选 Skill 都已经有分类记录；${staleSkills().length} 个候选 Skill 没有最近使用记录或超过 ${staleDays} 天未用。`;
            $("categorySummary").innerHTML = Object.entries(counts)
              .filter(([, count]) => count > 0)
              .sort((a, b) => b[1] - a[1])
              .slice(0, 8)
              .map(([category, count]) => badge(`${category} ${count}`, category === defaultCategory ? "warn" : "info"))
              .join("");
          }

          function renderCategoryFilter() {
            const categories = tagState.categories.slice().sort((a, b) => a.localeCompare(b, "zh-Hans-CN"));
            $("categoryFilter").innerHTML = `<option value="all">全部分类</option><option value="__untagged">待分类</option>` +
              categories.map((category) => `<option value="${escapeHtml(category)}">${escapeHtml(category)}</option>`).join("");
          }

          function renderSkills() {
            const query = $("search").value.trim().toLowerCase();
            const client = $("clientFilter").value;
            const scope = $("scopeFilter").value;
            const health = $("healthFilter").value;
            const category = $("categoryFilter").value;
            const filtered = skills.filter((skill) => {
              const meta = tagMeta(skill);
              const haystack = [skill.name, skill.description, skill.path, skill.client, skill.scope].join(" ").toLowerCase();
              return (!query || haystack.includes(query)) &&
                (client === "all" || skill.client === client) &&
                (scope === "all" || skill.scope === scope) &&
                (health === "all" || skillHealth(skill) === health) &&
                (category === "all" || category === meta.category || category === "__untagged" && skill.candidate && !hasUserTags(skill));
            });

            $("skillList").innerHTML = filtered.length ? filtered.map((skill) => {
              const tone = skillHealth(skill);
              const key = skillKey(skill);
              const meta = tagMeta(skill);
              const healthBadge = tone === "ok" ? badge("校验通过", "ok") : badge(healthLabels[tone] || tone, tone === "parse" ? "danger" : "warn");
              const categoryOptions = tagState.categories.map((category) =>
                `<option value="${escapeHtml(category)}"${category === meta.category ? " selected" : ""}>${escapeHtml(category)}</option>`
              ).join("");
              const priorityOptions = ["high", "medium", "low"].map((priority) =>
                `<option value="${priority}"${priority === meta.priority ? " selected" : ""}>${priorityLabels[priority]}</option>`
              ).join("");
              return `<article class="skill-row">
                <div>
                  <div class="skill-name"><code>$${escapeHtml(skill.name || skill.directory_name || "未命名")}</code>${skill.candidate ? badge("候选", "info") : ""}${!hasUserTags(skill) && skill.candidate ? badge("待分类", "warn") : ""}</div>
                  <div class="desc">${escapeHtml(skill.description || "")}</div>
                  <div class="path">${escapeHtml(skill.path || "")}</div>
                  <div class="tag-editor">
                    <select class="categoryInput" data-skill-id="${escapeHtml(key)}">${categoryOptions}</select>
                    <select class="priorityInput" data-skill-id="${escapeHtml(key)}">${priorityOptions}</select>
                    <input class="lastUsedInput" type="date" data-skill-id="${escapeHtml(key)}" value="${escapeHtml(meta.last_used_at)}" title="最近使用日期">
                    <input class="tagsInput" data-skill-id="${escapeHtml(key)}" value="${escapeHtml(meta.tags.join(', '))}" placeholder="标签，用逗号分隔">
                  </div>
                </div>
                <div class="badges">
                  ${badge(clientLabels[skill.client] || skill.client || "未知")}
                  ${badge(scopeLabels[skill.scope] || skill.scope || "未知")}
                  ${badge(meta.category, meta.category === defaultCategory ? "warn" : "info")}
                  ${badge(priorityLabels[meta.priority] || meta.priority, meta.priority === "high" ? "danger" : "")}
                  ${badge(meta.last_used_at ? `最近使用 ${meta.last_used_at}` : "未记录使用", meta.last_used_at ? "" : "warn")}
                  ${skill.manageable ? badge("可管理", "ok") : badge("只读")}
                  ${healthBadge}
                </div>
              </article>`;
            }).join("") : `<div class="empty">没有符合当前筛选条件的 Skill。</div>`;
          }

          function renderDuplicates() {
            if (!duplicates.length) {
              $("duplicates").innerHTML = `<div class="empty">没有发现重名 Skill。</div>`;
              return;
            }
            $("duplicates").innerHTML = `<table><thead><tr><th>名称</th><th>类型</th><th>数量</th></tr></thead><tbody>${
              duplicates.map((group) => `<tr><td><code>${escapeHtml(group.name)}</code></td><td>${escapeHtml(duplicateKindLabels[group.kind] || group.kind)}</td><td>${(group.entries || []).length}</td></tr>`).join("")
            }</tbody></table>`;
          }

          function renderIssues() {
            const issueRows = skills.filter((skill) => parseIssue(skill) || referenceIssue(skill)).slice(0, 20);
            if (!issueRows.length) {
              $("issues").innerHTML = `<div class="empty">没有发现解析或引用问题。</div>`;
              return;
            }
            $("issues").innerHTML = `<table><thead><tr><th>Skill</th><th>问题</th></tr></thead><tbody>${
              issueRows.map((skill) => {
                const refs = (skill.references || []).filter((ref) => ref.status !== "ok").map((ref) => ref.target).join(", ");
                const issue = parseIssue(skill) ? `解析：${skill.parse.status}` : `缺失引用：${refs}`;
                return `<tr><td><code>${escapeHtml(skill.name || skill.directory_name)}</code></td><td>${escapeHtml(issue)}</td></tr>`;
              }).join("")
            }</tbody></table>`;
          }

          function boot() {
            $("rootSummary").textContent = `${skills.length} 个已扫描文件 · ${(summary.catalog_candidates || 0)} 个推荐候选`;
            $("inventoryGenerated").textContent = inventory.generated_at ? `Inventory 生成时间 ${inventory.generated_at}` : "";
            optionList("clientFilter", "全部客户端", [...new Set(skills.map((s) => s.client || "unknown"))]);
            optionList("scopeFilter", "全部范围", [...new Set(skills.map((s) => s.scope || "unknown"))]);
            renderCategoryFilter();
            ["search", "clientFilter", "scopeFilter", "healthFilter", "categoryFilter"].forEach((id) => $(id).addEventListener("input", renderSkills));
            $("skillList").addEventListener("input", handleTagEdit);
            $("exportTags").addEventListener("click", exportTags);
            renderMetrics();
            renderBars();
            renderRiskList();
            renderCategorySummary();
            renderSkills();
            renderDuplicates();
            renderIssues();
          }

          function handleTagEdit(event) {
            const target = event.target;
            const key = target.dataset.skillId;
            if (!key) return;
            const current = tagState.skills[key] || {};
            if (target.classList.contains("categoryInput")) {
              current.category = target.value || defaultCategory;
            }
            if (target.classList.contains("priorityInput")) {
              current.priority = target.value || "medium";
            }
            if (target.classList.contains("lastUsedInput")) {
              current.last_used_at = target.value || "";
            }
            if (target.classList.contains("tagsInput")) {
              current.tags = target.value.split(/[，,]/).map((item) => item.trim()).filter(Boolean);
            }
            tagState.skills[key] = current;
            saveTagState();
            renderMetrics();
            renderRiskList();
            renderCategorySummary();
          }

          function exportTags() {
            const payload = JSON.stringify(tagState, null, 2);
            const blob = new Blob([payload], { type: "application/json" });
            const url = URL.createObjectURL(blob);
            const link = document.createElement("a");
            link.href = url;
            link.download = "skill-tags.json";
            link.click();
            URL.revokeObjectURL(url);
          }

          boot();
        </script>
      </body>
      </html>
    HTML
  end

  def escape_html(value)
    value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;")
  end

  def cli(argv)
    default_tags_path = File.expand_path("../tags.json", __dir__)
    options = { tags: default_tags_path }
    OptionParser.new do |parser|
      parser.on("--inventory PATH") { |value| options[:inventory] = value }
      parser.on("--tags PATH") { |value| options[:tags] = value }
      parser.on("--output PATH") { |value| options[:output] = value }
    end.parse!(argv)

    abort "--inventory is required" unless options[:inventory]

    inventory = JSON.parse(File.read(options[:inventory]))
    tags = File.file?(options[:tags].to_s) ? JSON.parse(File.read(options[:tags])) : DEFAULT_TAGS
    output = html(inventory, tags)
    if options[:output]
      File.write(options[:output], output)
    else
      puts output
    end
  end
end

SkillManagerDashboard.cli(ARGV) if __FILE__ == $PROGRAM_NAME
