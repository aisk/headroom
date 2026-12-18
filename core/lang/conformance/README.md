# Language conformance tests

Every Headroom Script interpreter must pass every file in this folder. Tests are XML too:

```xml
<tests>
  <!-- An expression test: run evaluates as a block; its value must equal expect's (SPEC §2 equality). -->
  <test name="adds numbers">
    <run><add><num>1</num><num>2</num></add></run>
    <expect><num>3</num></expect>
  </test>

  <!-- An error test: run must raise this kind; message, when given, must match exactly. -->
  <test name="division by zero">
    <run><div><num>1</num><num>0</num></div></run>
    <error kind="script"/>
  </test>
</tests>
```

The runner creates an engine without a profile, loads no prelude, and registers one host function: `effect`, effectful, no arguments, without an implementation. `run` is evaluated as a block in a fresh scope inside the global scope, as one call (SPEC §6.3) whose context provides no implementations. Its static checks (§1.1) apply first; a test whose `run` breaks one must fail with a `script` error.

`<error>` takes `kind` and optionally `message` (exact) or `contains`. For `script` errors only `contains` is useful: the `file:line:` prefix is part of the message. A `<test>` may set `now="2026-11-01T12:00:00Z"` and `zone="Asia/Tokyo"` to fix the context's clock and local time zone (defaults: `2026-01-01T00:00:00Z`, `UTC`). `<expect>` is evaluated the same way.

Before comparing, map entries whose value is `null` are dropped on both sides, so expectations can leave out null fields.

## Module tests

Profiles test their modules with the same `<test>`, `<expect>` and `<error>` elements under a different root:

```xml
<module-tests module="grok" entry="fetch">
  <test name="parses a usage report" now="2026-11-01T12:00:00Z">
    <stub name="grok-usage" params="">block</stub>
    <expect>…</expect>
  </test>
</module-tests>
```

The runner loads the module (where the profile keeps it), then calls its function `entry` with no arguments. Each `<stub>` implements the effectful host function `name` for that call: a function with the given `params` (default none) whose body is the block, evaluated in the global scope when the function is called. An effectful function the test does not stub is not available. The profile says what else is checked about the result.
