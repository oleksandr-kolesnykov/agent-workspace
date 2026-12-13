# No em dashes

Never use the em dash character (`—`, U+2014) or its HTML encodings (`&mdash;`, `&#8212;`) in anything you write: code, comments, docs, PRDs, issues, commit messages, PR bodies, emails, chat, and rule/skill files.

Use a comma, colon, semicolon, parentheses, period, or ASCII hyphen (`-`) instead. En dashes (`–`) in numeric ranges like `1–3` are allowed.

```
# Bad
The job runs nightly — it skips paused accounts.

# Good
The job runs nightly; it skips paused accounts.
The job runs nightly. It skips paused accounts.
The job runs nightly (it skips paused accounts).
```

Do not introduce em dashes when editing existing files. Leave pre-existing em dashes in files you are not otherwise changing.
