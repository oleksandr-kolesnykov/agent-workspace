# Example rules

Rules that are off by default. Claude Code loads only the files in
`.claude/rules/`, so nothing here reaches a session until you switch it on.

To switch one on, copy it into the rules folder and commit:

```bash
cp examples/rules/no-em-dashes.md .claude/rules/
```

| File | What it shows |
| ---- | ------------- |
| `chat-response-style.md` | A house style for chat replies: length caps, one example, a recommendation in every question |
| `no-em-dashes.md` | A one-character writing ban with good and bad examples |
| `code-style.md` | Naming, file placement and comment conventions for a TypeScript repo |
| `tests-path-scoped.md` | A rule with `paths:` frontmatter: it loads only when the agent reads a matching file |

Every rule in `.claude/rules/` is context the agent carries, so keep only the
ones you want enforced. A rule a linter can check belongs in lint instead:
`/setup-guardrails` offers that move.
