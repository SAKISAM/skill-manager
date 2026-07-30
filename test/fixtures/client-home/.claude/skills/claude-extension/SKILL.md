---
name: claude-extension
description: This fixture includes a Claude Code invocation extension.
disable-model-invocation: true
when_to_use: Use when testing Claude extension compatibility.
argument-hint: FILE
arguments:
  file: string
user-invocable: user-invocable-only
disallowed-tools:
  - Bash
context:
  max_files: 3
agent: helper
background: false
effort: low
hooks:
  before: []
paths:
  - references/example.md
---

# Claude Extension
