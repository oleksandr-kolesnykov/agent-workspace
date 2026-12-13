import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';

import { grownRules } from './suppressions-growth.mjs';

const suppressionsFile = 'eslint-suppressions.json';

/**
 * A base without the file predates the baseline, so nothing can have grown yet.
 * A ref git cannot resolve throws here, so a broken checkout never reads as a pass.
 *
 * @param {string} baseRef - Commit or branch to compare against
 * @returns {Record<string, Record<string, { count: number }>> | null} Suppressions at that ref
 */
function suppressionsAt(baseRef) {
  const git = (...args) =>
    execFileSync('git', args, {
      encoding: 'utf8',
      maxBuffer: 64 * 1024 * 1024,
    });
  if (!git('ls-tree', '--name-only', baseRef, '--', suppressionsFile)) {
    console.log(`${suppressionsFile} is not on ${baseRef}; nothing to compare`);
    return null;
  }
  return JSON.parse(git('show', `${baseRef}:${suppressionsFile}`));
}

/**
 * Fails the pull request when a rule has more suppressions than the base branch.
 *
 * @returns {void}
 */
function main() {
  const baseRef = process.argv[2];
  if (!baseRef) throw new Error('Usage: suppressions:check <base-ref>');
  const base = suppressionsAt(baseRef);
  if (!base) return;
  const head = JSON.parse(readFileSync(suppressionsFile, 'utf8'));
  const grown = grownRules(base, head);
  if (grown.length === 0) return;
  for (const { rule, base: before, head: after } of grown) {
    console.error(`${rule}: ${before} suppressions on the base, ${after} here`);
  }
  console.error('Fix the violations instead of adding them to the baseline.');
  process.exitCode = 1;
}

main();
