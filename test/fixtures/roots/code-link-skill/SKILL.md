---
name: code-link-skill
description: This fixture checks links in code blocks are ignored while real links are reported.
---

# Code Link Skill

```markdown
[fake](missing-from-code.md)
```

Outside code, [missing](missing-outside.md) should be suspect.
