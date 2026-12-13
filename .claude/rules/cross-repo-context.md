# You are in the workspace

This repo is an umbrella that gives agents and humans context across several
component repos. It holds no deployed code of its own. The component repos live
under `repos/` as plain git clones, made by `scripts/setup.sh` from
`workspace.json`. They are deliberately **not** git-ignored by the workspace
root (see the comment in `.gitignore`) so that search picks them up. Git still
won't recurse into them: their nested `.git` dirs make `repos/` show as a single
`?? repos/` untracked entry.

## Finding code under `repos/`: search works, use it normally

Search reaches `repos/` from the workspace root. `Grep`, `Glob`, `rg` and
semantic search all see the component code. Each repo's own nested
`.gitignore` is honored, so build output is excluded while source is fully
searchable. `Read` on a `repos/...` path works too.

Therefore:

- **Search `repos/` the same as any other path. Do not reach for `rg --no-ignore`,
  `cd repos/<repo>`, or per-repo scoping as a workaround**: those are not
  needed and just add noise.
- An empty search result means **no match**, not "repo not cloned" or "ignored".
  Trust it. If you genuinely doubt a clone exists, a single `ls repos/<repo>`
  settles it.
- Only generic ripgrep caveats apply: hidden files and folders (e.g. `.gitignore`,
  `.github/`) are skipped unless you pass `--hidden`, and each repo's nested
  `.gitignore` excludes its build output by design.
