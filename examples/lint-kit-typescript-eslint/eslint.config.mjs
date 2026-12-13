// @ts-check
import eslint from '@eslint/js';
import globals from 'globals';
import tseslint from 'typescript-eslint';

// Opt-in layering rules for a NestJS and TypeORM layout. Uncomment the import
// and the spread at the end of the config once your file names match the ones
// listed in eslint.layering.mjs.
// import layering from './eslint.layering.mjs';

const SPEC_FILES = ['**/*.spec.ts', '**/*.e2e-spec.ts'];

export default tseslint.config(
  {
    ignores: ['eslint.config.mjs', 'eslint.layering.mjs', 'scripts/**'],
  },
  eslint.configs.recommended,
  ...tseslint.configs.recommendedTypeChecked,
  {
    languageOptions: {
      globals: {
        ...globals.node,
        ...globals.jest,
      },
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
  },
  {
    // A long method hides several jobs; a test reads better as one long case,
    // so specs are left out. Blank lines and comments do not count.
    files: ['src/**/*.ts'],
    ignores: SPEC_FILES,
    rules: {
      'max-lines-per-function': [
        'error',
        { max: 50, skipBlankLines: true, skipComments: true },
      ],
    },
  },
  // ...layering,
);
