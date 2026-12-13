# Code Style

Enforced by lint, run `verify`: typed arguments and return types, `type` over `interface`, no `any`, exported type and constant placement, method length, test file length, and `.tsx` only for files with JSX.

## Types and constants

- Types go in `types` files. Constants go in `constants` files. Do not invent a third layer name (`model`, etc.).
- A type or constant that is not exported may stay in the file that uses it. UI copy used in one place stays at the call site.
- If a generic types or constants file already exists in that feature, put 1–2 new entries there rather than creating a file.

## Names

- Spell identifiers in full words. `transaction`, not `Tx`. `manager`, not `Mgr`.

## Annotations

- Each class and method has a comment that says why it exists, not what it does. No `// Handles submit` on `handleSubmit()`. Keep `@param` and `@returns`.
- In a large method with distinct phases, comment each phase.
