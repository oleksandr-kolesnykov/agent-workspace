import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { grownRules } from './suppressions-growth.mjs';

const base = {
  'src/a.ts': { 'no-explicit-any': { count: 2 } },
  'src/b.ts': { 'no-explicit-any': { count: 1 }, 'max-lines': { count: 1 } },
};

describe('grownRules', () => {
  it('passes an unchanged baseline', () => {
    assert.deepEqual(grownRules(base, base), []);
  });

  it('passes a baseline that shrank', () => {
    const head = { 'src/a.ts': { 'no-explicit-any': { count: 1 } } };
    assert.deepEqual(grownRules(base, head), []);
  });

  it('passes a renamed file', () => {
    const head = {
      'src/renamed.ts': { 'no-explicit-any': { count: 2 } },
      'src/b.ts': base['src/b.ts'],
    };
    assert.deepEqual(grownRules(base, head), []);
  });

  it('reports a rule whose total grew', () => {
    const head = {
      ...base,
      'src/c.ts': { 'no-explicit-any': { count: 1 } },
    };
    assert.deepEqual(grownRules(base, head), [
      { rule: 'no-explicit-any', base: 3, head: 4 },
    ]);
  });

  it('reports a rule the base did not suppress', () => {
    const head = { ...base, 'src/c.ts': { 'max-params': { count: 1 } } };
    assert.deepEqual(grownRules(base, head), [
      { rule: 'max-params', base: 0, head: 1 },
    ]);
  });
});
