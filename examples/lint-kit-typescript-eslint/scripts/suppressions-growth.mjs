/**
 * Counts per rule, not per file, so renaming a file with suppressions does not read as growth.
 *
 * @param {Record<string, Record<string, { count: number }>>} suppressions - Parsed suppressions file
 * @returns {Map<string, number>} Suppressed violations per rule
 */
function totalsByRule(suppressions) {
  const totals = new Map();
  for (const rules of Object.values(suppressions)) {
    for (const [rule, { count }] of Object.entries(rules)) {
      totals.set(rule, (totals.get(rule) ?? 0) + count);
    }
  }
  return totals;
}

/**
 * Prune only drops stale entries, so this is what stops a new violation hiding in the baseline.
 *
 * @param {Record<string, Record<string, { count: number }>>} base - Suppressions on the base branch
 * @param {Record<string, Record<string, { count: number }>>} head - Suppressions on the pull request
 * @returns {{ rule: string, base: number, head: number }[]} Rules with more suppressions than the base
 */
export function grownRules(base, head) {
  const baseTotals = totalsByRule(base);
  return [...totalsByRule(head)]
    .map(([rule, count]) => ({
      rule,
      base: baseTotals.get(rule) ?? 0,
      head: count,
    }))
    .filter(({ base: baseCount, head: headCount }) => headCount > baseCount);
}
