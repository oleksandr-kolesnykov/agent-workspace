---
paths:
  - "**/repos/**/*.test.*"
  - "**/repos/**/*.spec.*"
---

# Tests

Loads only when the agent reads a test file under `repos/`, so sessions that never touch tests do not carry it.

- One behavior per test. The test name says what the code does, not how.
- Test through the public interface. Do not reach into private state to assert.
- A test that needs a long setup is a hint that the code under test does too much: say so instead of adding more setup.
