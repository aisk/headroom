# Conformance tests

Every interpreter must pass every file in this folder. Tests are XML too:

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

`<error>` takes `kind` and optionally `message` (exact) or `contains`. For `script` errors only `contains` is useful: the `file:line:` prefix is part of the message. A `<test>` may set `now="2026-11-01T12:00:00Z"` and `zone="Asia/Tokyo"` to fix the clock and the local time zone (defaults: `2026-01-01T00:00:00Z`, `UTC`). A test whose `run` breaks a load-time rule (§1.1) must fail with a `script` error.

Provider tests (`providers/*.xml`) have the root `<provider-tests provider="grok">`. Each `<test>` may contain `<probe name="grok-usage">block</probe>` elements: the block's value is what that probe returns (it is evaluated when the probe is called). A probe the test does not define raises `script`. `<expect>` is compared with the provider's result map after the checks of §7; `<error>` with the failure.

Before comparing, map entries whose value is `null` are dropped on both sides, so expectations can leave out null fields.
