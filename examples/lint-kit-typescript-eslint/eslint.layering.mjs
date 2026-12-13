// @ts-check
// Two layering rules, switched on by choice from eslint.config.mjs. They find
// each layer by its file name, NestJS and TypeORM style:
//
//   *.service.ts                 business logic, no database query
//   *.repository.ts              the only place a query lives
//   *.util.ts or utils/**/*.ts   pure functions, no service import
//
// A repo with other names or another ORM changes the globs and the package
// names below; the rules stay the same.

const SPEC_FILES = ['**/*.spec.ts', '**/*.e2e-spec.ts'];

const NO_QUERY_MESSAGE =
  'Database queries live in a repository. Call a repository method from the service.';

// Method calls that start a query through the ORM or the driver.
const NO_QUERY_CALLS = ['createQueryBuilder', 'getRepository', 'query'].map(
  (method) => ({
    selector: `CallExpression[callee.property.name='${method}']`,
    message: NO_QUERY_MESSAGE,
  }),
);

// Uppercase only: lowercase would match copy such as "select a file from".
const SQL_PATTERN =
  '/\\b(SELECT\\b[\\s\\S]+\\bFROM|INSERT\\s+INTO|UPDATE\\b[\\s\\S]+\\bSET|DELETE\\s+FROM|WHERE|JOIN|GROUP\\s+BY|ORDER\\s+BY)\\b/';
const NO_SQL = [
  `Literal[value=${SQL_PATTERN}]`,
  `TemplateElement[value.raw=${SQL_PATTERN}]`,
].map((selector) => ({
  selector,
  message: NO_QUERY_MESSAGE,
}));

const PURE_UTIL_MESSAGE =
  'A util is a pure function. It must not import a service, a repository or the ORM.';

export default [
  {
    // Rule 1: no database query outside a repository.
    files: ['src/**/*.service.ts'],
    ignores: SPEC_FILES,
    rules: {
      'no-restricted-imports': [
        'error',
        {
          paths: [
            { name: 'typeorm', message: NO_QUERY_MESSAGE },
            { name: '@nestjs/typeorm', message: NO_QUERY_MESSAGE },
          ],
        },
      ],
      'no-restricted-syntax': ['error', ...NO_QUERY_CALLS, ...NO_SQL],
    },
  },
  {
    // Rule 2: no util that imports a service. A util holds no query either.
    files: ['src/**/*.util.ts', 'src/**/utils/**/*.ts'],
    ignores: SPEC_FILES,
    rules: {
      'no-restricted-imports': [
        'error',
        {
          patterns: [
            {
              group: [
                '**/*.service',
                '**/*.repository',
                'typeorm',
                '@nestjs/typeorm',
              ],
              message: PURE_UTIL_MESSAGE,
            },
          ],
        },
      ],
      'no-restricted-syntax': ['error', ...NO_SQL],
    },
  },
];
