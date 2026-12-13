# Lint kit: TypeScript with ESLint

An example for one stack: a TypeScript repo linted with ESLint 9.24 or later
(the release that added the suppressions file), using pnpm, husky and
lint-staged. It is a working copy of the checks from a real NestJS and TypeORM
backend, cut down to the parts any repo of that stack can use. For another
stack, read it as a picture of what to build, not as files to copy.
`/setup-guardrails` uses this folder as its reference.

## What each file does

| File | What it does |
| --- | --- |
| `eslint.config.mjs` | The always-on part: ESLint and typescript-eslint recommended rules, and a 50-line limit per function under `src/`, tests left out |
| `eslint.layering.mjs` | The opt-in layering rules, see below. Off until you switch it on in `eslint.config.mjs` |
| `eslint-suppressions.json` | The frozen list of existing violations. Empty here; yours is written by ESLint |
| `scripts/suppressions-growth.mjs` | Compares two suppressions files per rule and names each rule whose total grew |
| `scripts/suppressions-growth.test.mjs` | Its test, run with Node's test runner |
| `scripts/check-suppressions-growth.mjs` | Reads the list on the base branch with git and fails when this branch has more |
| `.husky/pre-commit` | Lints the staged files on commit |
| `.husky/pre-push` | Runs `verify` and the unit tests on push |
| `.github/workflows/quality.yml` | The pull request job: prunes the list, checks it did not grow, runs `verify` and the unit tests. Skips draft pull requests |
| `.github/dependabot.yml` | Weekly, one grouped pull request per ecosystem, a 7-day cooldown, major versions left out; the same for GitHub Actions |
| `package.json` | Only the fields to merge into yours: scripts, the lint-staged entry and the dev dependencies |

## The frozen list

A new rule is an error from the first day, without a cleanup pull request
first. ESLint writes every existing violation into `eslint-suppressions.json`,
counted per file and rule, and stops reporting those. A new violation still
fails.

The list may only shrink:

- `--prune-suppressions` drops entries that were fixed. CI runs it and fails
  when the file changed, so a fix also commits the smaller list.
- Pruning never catches a new entry, so `suppressions:check <base-ref>` compares
  the totals per rule with the base branch and fails when one grew. It counts
  per rule, not per file, so renaming a file does not read as growth.

## The layering rules

Two rules, switched on by choice, because they only fit a repo whose file
names say which layer a file is in. They match NestJS and TypeORM file names:

| Rule | Files it checks | What fails |
| --- | --- | --- |
| No database query outside a repository | `src/**/*.service.ts` | Importing `typeorm` or `@nestjs/typeorm`; calling `createQueryBuilder`, `getRepository` or `query`; an uppercase SQL string |
| No util that imports a service | `src/**/*.util.ts`, `src/**/utils/**/*.ts` | Importing a `*.service` or `*.repository` file, `typeorm` or `@nestjs/typeorm`; an uppercase SQL string |

Spec files (`*.spec.ts`, `*.e2e-spec.ts`) are left out of both. Repository
files (`*.repository.ts`) are where queries belong, so neither rule checks them.

To switch them on, uncomment the import and the `...layering` line in
`eslint.config.mjs`. For other names or another ORM, change the globs and the
package names in `eslint.layering.mjs`.

## Applying it by hand

1. Install the dev dependencies from `package.json` and merge its `scripts`
   and `lint-staged` fields into yours. Set `test:unit` to your unit test
   command.
2. Copy `eslint.config.mjs`, and `eslint.layering.mjs` if you want the layering
   rules, to the repo root. Keep the rules you already have.
3. Copy the `scripts/` folder. Run `pnpm test:lint-kit` to see its test pass.
4. Freeze what fails today: `pnpm lint:check --suppress-all`. Commit the
   `eslint-suppressions.json` it writes.
5. Run `pnpm verify` until it passes.
6. Copy `.husky/` and run `pnpm install` so `prepare` sets up husky.
7. Copy `.github/` and set the base branch where the files say "Placeholder".
   If you already have a Dependabot file, merge the two.
8. Open a pull request, mark it ready for review, and check the job runs.

## What is not here

Custom lint rules, naming rules and the CI jobs that have nothing to do with
lint (audit, secret scan, deploy) stay with the repo they came from. Add your
own rules to `eslint.config.mjs`; the frozen list covers them too.
