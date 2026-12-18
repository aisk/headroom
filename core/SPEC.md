# Headroom provider scripts

Providers (the code that asks a CLI for its usage and turns the answer into a usage snapshot) are written once, as XML scripts in `core/providers/`, and run by a small interpreter that each frontend implements in its own language (C# on Windows, Swift on macOS, Python for the CLI). This document is the contract every interpreter follows. Behaviour not described here is a bug in the spec; `core/conformance/` holds the tests every interpreter must pass.

The language is expression oriented, lexically scoped and has first-class closures, like Scheme, but it has no text syntax of its own: **the XML document is the syntax tree**. It has built-in lists and maps instead of pairs, no `define`, no macros, no continuations and no mutation.

Scripts cannot start processes, read the environment or touch files. Everything that talks to a CLI is a **probe**: a host function, compiled into each frontend, that runs fixed commands with fixed arguments and settings and returns their raw output (§8). Scripts only decide what that output means. Changing a script can therefore make Headroom show wrong numbers, but never run a different command, send a prompt, or change the user's settings.

## 1. Documents

### 1.1 Loading

Documents are UTF-8. A document with a `DOCTYPE` declaration is rejected. XML normalizes line breaks to `\n`; a carriage return is written `&#13;`. XML 1.0 cannot contain most control characters (U+0000–U+001F other than tab, line feed and carriage return), not even as character references; a script that needs one builds it with `json-parse` (`"\u001b"`).

Release builds load providers and the prelude **only from inside the shipped program**: the signed bundle's resources on macOS, resources embedded in the assembly on Windows, the files inside the zipapp archive for the CLI. They never read scripts from the working directory, the data directory, or a path given by an environment variable. Debug builds (for the CLI: running from a source checkout) may additionally honour `HEADROOM_CORE_DIR`. Tests load from the repository.

When a document is loaded the host checks it statically and rejects it with a `script` error (§3.5) on: unknown attributes, binding a reserved name (§3.3), and a malformed header.

### 1.2 Providers

```xml
<provider id="grok" name="Grok" binary="grok">
  <let name="helper">…</let>
  <fetch>…</fetch>
</provider>
```

| Attribute | Required | Meaning |
| --- | --- | --- |
| `id` | yes | Stable identifier, used in settings (`claude`, `codex`, …). |
| `name` | yes | Display name. |
| `binary` | yes | CLI whose presence makes the provider count as installed. |
| `override-env` | no | Environment variable that may hold an explicit path to the binary. |
| `pause-when-signed-out` | no | `true`: after a `sign-in` failure, automatic refreshes stop until the user refreshes manually. Default `false`. |

The root's children are any number of `<let>` elements followed by exactly one `<fetch>`.

The `<let>` elements form the **module scope**. They are evaluated once when the script is loaded, with probes unavailable, so in practice they bind functions and constants. `<fetch>` is a block (§3.3) evaluated on every refresh in a fresh child scope of the module scope. Its value is the result (§7).

`core/prelude.xml` has the root `<module>` and contains only `<let>` elements. It is loaded once into the global scope, which sits between the built-ins and every module scope.

## 2. Values

| Type | Notes |
| --- | --- |
| `null` | |
| `bool` | |
| `number` | IEEE 754 double. NaN and infinities never escape a built-in: an operation that would produce one is a `script` error. `-0` is treated as `0`. |
| `string` | A sequence of Unicode scalar values. Lengths, indices, comparison and map keys work on scalar values, never on UTF-16 units, grapheme clusters, or canonical equivalence. |
| `list` | Ordered, zero-based. |
| `map` | String keys, insertion ordered. |
| `fn` | A closure or a built-in function. |

All values are immutable. Operations that "change" a list or map return a new one.

**Truthiness:** `false` and `null` are false; every other value, including `0`, `""` and empty collections, is true.

**Equality** (`eq`, `ne`, `index-of` on lists): same type and same value. Numbers compare numerically, strings by scalar values, lists and maps structurally (map key order is ignored), functions by identity. Values of different types are never equal (`"0"` ≠ `0`).

**Text form** (used by `str`, `join`, `fail` and `log`): a string is itself; `null` is the empty string; booleans are `true` and `false`; a number is written as ECMAScript's `Number::toString` writes it (`42`, `0.5`, `1e+21`, `1e-7`). Lists, maps and functions have no text form: using one is a `script` error (use `to-json`).

**Number grammar** (for `<num>` and `to-number`, after trimming whitespace): `[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?`. Nothing else is a number: no `nan`, `infinity`, hex, or leading `.`.

**Whitespace** (for `trim`, `trim-end`, `first-line`, the number grammar and text normalization): the characters with the Unicode `White_Space` property.

**Case:** `lower`, `upper` and every `ignore-case` option map ASCII letters only. Other characters are compared and returned unchanged.

## 3. Evaluation

### 3.1 Nodes

Comments and processing instructions are ignored everywhere and do not split text.

All character data between two elements (or between an element boundary and an element), including entity references and CDATA sections, forms **one text literal**. Unless the run contains a CDATA section, it is normalized: a run consisting only of whitespace is dropped; otherwise, when its leading whitespace contains a line break, the leading whitespace is removed, and the same for trailing whitespace. Whitespace without a line break is kept, so `Failed: <x/>` keeps its space. A run that contains CDATA is used exactly as written.

An **element** is an expression. Its name selects what it does:

1. a special form (§4), else
2. a function in scope with that name: the element is a call (§3.4), else
3. a `script` error: unknown element.

Built-in functions (§5) and prelude functions are ordinary bindings in the outer scopes. XML names cannot contain `?` or `!`; predicates are named `is-…`.

### 3.2 Attributes and arguments

Attributes are **static**: they are never evaluated. They carry names (`<let name="x">`), options (`ignore-case="true"`) and other constants. Each special form and built-in declares the attributes it accepts; any other attribute is an error, so typos fail loudly. Boolean attributes accept exactly `true` and `false`; numeric attributes follow the number grammar. Calls of user functions accept no attributes.

Children are **dynamic**: the positional arguments of a call, evaluated left to right, each child (element or text literal) giving one argument.

### 3.3 Blocks, scope and names

A **block** is a sequence of children evaluated in order; its value is the value of the last child, or `null` when it is empty or ends in `<let>`. Text literals in a block are string values like anywhere else.

`<let name="x">block</let>` may only appear as a child of a block. It evaluates its content (a block) and binds the result to `x` for the **rest of the enclosing block**. A later `<let>` with the same name shadows it from there on, so step-by-step rebinding works: `<let name="text"><trim><get name="text"/></trim></let>` reads the outer `text`. The one exception: when the content is a single `<fn>` element, the name is already bound inside that function, so it can call itself. A function can only call functions bound before it.

Scope is lexical: a closure sees the bindings in scope where its `<fn>` was evaluated.

**Reserved names:** names of special forms, built-ins and prelude functions cannot be bound by `<let>`, `<fn params>`, `<for name|index>` or `<catch name>`. This is checked when a document is loaded, so a variable never hides a function.

### 3.4 Calls

`<name>args…</name>` calls the function bound to `name` with the children as arguments. Calling a user function with the wrong number of arguments is a `script` error; built-ins document their arity. A function value that is not bound to a name is called with `<call>` (§4). Calls nest at most 256 deep; deeper is a `script` error.

### 3.5 Errors

An error has a `kind` (string) and a `message` (string). It is raised by `<fail>` and `<raise>`, by built-ins, and by the interpreter.

| Kind | Raised for |
| --- | --- |
| `general` | The default for `<fail>`; also process failures in probes (§8). |
| `sign-in` | The CLI needs the user to sign in. |
| `timeout` | A process or request outlived its timeout. |
| `rpc` | A JSON-RPC error response. |
| `not-found` | A probe could not find its CLI. |
| `script` | A mistake in the script: unknown element, bad arity, wrong type, unbound variable, a limit exceeded. **Never caught by `<catch>`.** |

When the host cancels a fetch (the user quit, the app is shutting down, the fetch deadline passed), evaluation stops with a cancellation that no `<catch>` sees; `<finally>` blocks still run.

`script` errors include the file name and the element's line, e.g. `grok.xml:23: unknown element <exce>`. (Columns differ between XML parsers and are not part of the contract.)

## 4. Special forms

| Form | Value |
| --- | --- |
| `<s>text</s>` | The character data exactly as written, without normalization. `<s/>` is `""`. Only character data inside. |
| `<num>12.5</num>` | A number, by the number grammar. |
| `<true/>`, `<false/>`, `<null/>` | Literals. |
| `<list>items…</list>` | A list of the evaluated children. |
| `<map><key>block</key>…</map>` | A map. Each child element's **name is the key** and its content, a block, is the value. Keys must be unique. For keys that are not XML names or are computed, use `put`. |
| `<get name="x" path="a.b.0"/>` | The value of variable `x`. With `path`, follows the dot-separated steps: on a map a step looks up the key; on a list it is a non-negative integer index; a missing key, a step that is not a valid index, an index out of range, or a step on any value that is not a collection gives `null`. |
| `<let name="x">block</let>` | §3.3. |
| `<do>block</do>` | The block's value, in a nested scope. |
| `<fn params="a b">block</fn>` | A closure. `params`: space-separated names, possibly none. |
| `<call>f args…</call>` | Calls the function that the first child evaluates to. |
| `<if>test then else</if>` | Two or three children, each a single expression (use `<do>` for more). With two children and a false test, `null`. |
| `<when>test block…</when>` | When the test is true, the remaining children as a block; otherwise `null`. |
| `<cond><case>test block…</case>…<else>block</else></cond>` | The block of the first `case` whose test is true, else the `else` block, else `null`. Only `case` and an optional final `else`. |
| `<and>…</and>`, `<or>…</or>` | Short-circuit. The value of the last child evaluated; `<and/>` is `true`, `<or/>` is `null`. |
| `<for name="x" index="i">list block…</for>` | Evaluates the first child, which must be a list, then the remaining children as a block for each item, with `x` (and optionally `i`, zero-based) bound. The value is the list of block results **without the `null` results**, so it maps and filters at once. |
| `<fail kind="k">parts…</fail>` | Raises an error whose message is the text forms of the children concatenated. `kind` defaults to `general` and cannot be `script`. |
| `<raise>error</raise>` | Raises the error described by a `{kind, message}` map, e.g. one bound by `<catch>`. `kind` cannot be `script`. |
| `<try>block… <catch name="e" kinds="rpc timeout">block</catch> <finally>block</finally></try>` | Evaluates the leading children as a block. If that raises an error whose kind is listed in `kinds` (default: every kind except `script`), the `catch` block runs with `e` bound to `{kind, message}`, and its value is the value of the `try`. The `finally` block always runs afterwards, also on `script` errors and cancellation; its value is discarded, and an error it raises replaces the original one. Bindings made in the leading block are not visible in `catch` or `finally`. `catch` and `finally` are each optional, at least one is required, and they come last in that order. |

## 5. Built-in functions

`?` marks an optional argument. Arguments of the wrong type are a `script` error unless stated otherwise.

### 5.1 Values and numbers

| Function | Value |
| --- | --- |
| `eq a b`, `ne a b` | Equality as in §2. |
| `lt a b`, `le`, `gt`, `ge` | Two numbers, or two strings compared by scalar values. |
| `not x` | Negated truthiness. |
| `add a b`, `sub`, `mul`, `div` | Arithmetic. Division by zero is a `script` error. |
| `mod a b` | Remainder with the sign of `a` (`-7 mod 3` is `-1`). |
| `floor x` | Largest integer ≤ `x`. |
| `round x` | Nearest integer, halves away from zero. |
| `clamp x lo hi` | `x` limited to `[lo, hi]`. |
| `is-integer x` | Whether `x` is a number without a fraction. |
| `is-null x`, `is-bool`, `is-number`, `is-string`, `is-list`, `is-map`, `is-fn` | Type tests. |

### 5.2 Collections

| Function | Value |
| --- | --- |
| `len x` | Length of a string, list or map. |
| `at x key` | One `<get path>` step with a computed key (string for maps, number for lists). |
| `put map key value` | A copy of `map` with `key` set; an existing key keeps its position. |
| `keys map` | The keys, in order. |
| `append list item` | A copy of `list` with `item` at the end. |
| `concat list…` | The lists joined. |
| `flatten list` | The items of the items, one level deep. Every item must be a list. |
| `range n` | `[0, 1, …, n-1]`. |
| `first list`, `last list` | The item, or `null` for an empty list. |
| `slice x start end?` | Sub-list or substring from `start` (inclusive) to `end` (exclusive, default the end). Indices are clamped to the valid range. |
| `index-of x item` | First index of `item` in a list, or of a substring in a string, else `-1`. `last-index-of` searches from the end. |
| `any list f`, `all list f` | Whether `f` is true for some / every item. `any` of an empty list is `false`, `all` is `true`. |
| `find list f`, `find-index list f` | The first item (index) for which `f` is true, else `null` (`-1`). |
| `fold list init f` | `f(acc, item)` over the items, starting from `init`. |

### 5.3 Strings

| Function | Value |
| --- | --- |
| `str parts…` | The text forms of the arguments concatenated. |
| `contains s sub`, `starts-with`, `ends-with` | Attribute `ignore-case` (default `false`). |
| `lower s`, `upper s` | ASCII case mapping. |
| `capitalize s` | The first scalar uppercased (ASCII), the rest unchanged; `null` for `null`, `""` or only whitespace. |
| `trim s`, `trim-end s` | Without leading and trailing (only trailing) whitespace. |
| `lines s` | Split on `\r\n`, `\n` and `\r`. |
| `split s sep` | Split on a literal, non-empty separator. |
| `join list sep` | Text forms of the items, separated. |
| `first-line s` | The first line (split on `\n`) that is not empty after trimming, trimmed, cut to 200 scalars plus `…` when longer; `null` when there is none or `s` is `null`. |
| `strip-ansi s` | Without ANSI escape sequences: CSI (`ESC [ … final byte`), OSC (`ESC ] … BEL` or `ESC ] … ESC \`) and two-character escapes (`ESC` followed by one of `@`–`Z`, `\`, `]`–`_`). |
| `to-number s` | The number by the number grammar, or `null`. |
| `to-json x` | Compact JSON: map keys in order, numbers in their text form, strings escaping only `"`, `\` and characters below U+0020 (`\n`, `\r`, `\t`, `\b`, `\f`, else `\u00XX` with lowercase hex). Functions are a `script` error. |
| `json-parse s` | The value in JSON text `s` (RFC 8259): objects become maps in document order, a duplicate key keeps its first position and its last value, arrays become lists, numbers doubles. Nesting deeper than 64 is a `script` error. Invalid JSON raises `general` with the message `invalid JSON`. |

### 5.4 Regular expressions

The pattern is the static attribute `pattern`; it only needs XML escaping (`&lt;`, `&amp;`, `&quot;`). Options: the boolean attributes `ignore-case` (only ASCII letters are guaranteed to fold the same on every host), `multiline` (`^`/`$` match at `\n`) and `dotall` (`.` matches `\n`). Only `\n` is a line terminator.

Patterns use what .NET (`RegexOptions.CultureInvariant`) and ICU (`NSRegularExpression` with `useUnixLineSeparators`) agree on: literals, character classes with ranges and negation, `.`, quantifiers `* + ? {n} {n,} {n,m}` and their lazy forms, anchors `^ $`, alternation, groups, `(?:…)`, named groups `(?<name>…)` where `name` matches `[A-Za-z][A-Za-z0-9]*`, lookahead `(?=…) (?!…)`, and the escapes `\d \s \w \b \t \n \\` plus escaped metacharacters. `\d`, `\s` and `\w` may differ between hosts on non-ASCII text; use explicit classes when that matters. Scripts must not use patterns whose time can grow faster than linearly with the input (nested quantifiers over overlapping classes); hosts stop a match after 2 seconds with a `script` error where the engine allows it.

| Function | Value |
| --- | --- |
| `test s` | Whether the pattern matches somewhere in `s`. |
| `match s` | For the first match, a map with key `0` for the whole match, then one key per named group in pattern order (`null` when the group did not participate); `null` when there is no match. |
| `scan s` | The list of such maps for all non-overlapping matches. |
| `replace s with` | All matches replaced by the literal string `with` (no group references). |

### 5.5 Time and versions

| Function | Value |
| --- | --- |
| `version s` | The first `major.minor[.patch]` in `s` as `x.y.z` (patch defaults to `0`), or `null`. |
| `version-compare a b` | `-1`, `0` or `1`, comparing two such strings numerically. |
| `now` | The current time as `YYYY-MM-DDTHH:MM:SSZ` (UTC, whole seconds). |
| `parse-time x` | `x` as `YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds, or `null` when it cannot be read or is `null`. `x` is a number of seconds since the Unix epoch, a string holding such a number, an ISO 8601 date-time string (`T` or a space between date and time) with an optional fraction of any length and an offset or `Z` (none means UTC), or a date `YYYY-MM-DD` (midnight UTC). |
| `parse-reset s` | A human reset description read as in §6, as `YYYY-MM-DDTHH:MM:SSZ`, or `null`. |
| `log parts…` | Writes the concatenated text forms to the host's debug log in debug builds; does nothing in release builds. Never log raw CLI output: it contains account details. |

Probes are in §8.

## 6. Reset descriptions

`parse-reset` reads descriptions such as `resets Nov 5, 7pm (Asia/Tokyo)`, `Resets 11:30pm (Europe/Paris)`, `resets Nov 5 at 7:30pm` or `resets 3am`:

1. Trim; remove a leading `reset` or `resets` (any case) and the whitespace after it.
2. If the text ends in `(Zone)` where `Zone` matches `[A-Za-z_]+(/[A-Za-z0-9_+-]+)*`, remove it; it is an IANA time zone. An unknown zone, or none, means the local zone.
3. Replace ` at ` (any case, surrounded by whitespace) and `,` with a space; collapse runs of whitespace; trim. Empty text gives `null`.
4. Try, in order, with English month names (`MMM` = `Jan`, `MMMM` = `January`, any case) and `am`/`pm` in any case directly after the number or after a space:
   - time only: `h:mm am`, `h am`, `H:mm` (24-hour). The result is today at that time in the zone; if that is not after now, tomorrow.
   - date and time: `MMM d h:mm am`, `MMM d h am`, `MMM d yyyy h:mm am`, `MMM d yyyy h am`, `MMMM d h:mm am`, `MMMM d h am`, `MMM d`, `MMMM d`, `MMM d yyyy` (a date alone is midnight). Without a year, the year is the current year in the zone, plus one when the result would be more than a day before now.
5. Anything else gives `null`.

Hosts let tests fix "now" and the local zone, so `parse-reset`, `now` and `parse-time` are covered by conformance tests.

## 7. Results

`<fetch>` must evaluate to a map:

| Key | Type | Meaning |
| --- | --- | --- |
| `windows` | list, optional (default empty) | Quota windows. |
| `account` | string or null | Account shown in the panel. |
| `plan` | string or null | Plan name. |
| `note` | string or null | A message shown in place of, or below, the windows. |

Each window is a map with `label` (string, required), `used` (number, required; the host clamps it to 0–100), `group` (string or null), `resets-at` (`YYYY-MM-DDTHH:MM:SSZ` or null) and `reset-text` (string or null: raw text, shown when there is no `resets-at`). Unknown keys and wrong types are a `script` error. The host stamps the fetch time.

An error leaving `<fetch>` becomes the provider's failure: kind `sign-in` means sign-in required; every other kind is a general failure with the error's message. A `script` error is also written to the debug log with its location.

## 8. Probes

Probes are the only way a script reaches a CLI. Each one is implemented by the host, runs exactly the commands described here, and is available only inside `<fetch>`. They take no arguments.

### 8.1 Common behaviour

- The provider's binary (with its `override-env`) is located once per fetch; every process of the fetch uses that absolute path. When it is missing, the probe raises `not-found` with `{name} not found.`, where `{name}` is the probe's CLI name below; scripts usually catch it to add install instructions.
- Processes run with standard input closed, standard output and standard error decoded as UTF-8 (invalid bytes become U+FFFD) and kept up to 1 MiB each, and `PATH` set to the host's CLI search path (so `#!/usr/bin/env node` shims work). When a process exits or times out, its whole process tree is killed. On Windows, `.cmd` and `.bat` files run through `%SystemRoot%\System32\cmd.exe /d /s /c`.
- **Versions.** `grok-version`, `agy-version` and `claude-version` run the binary with `--version`, with the same working directory and environment as that CLI's other probes, and return the first `major.minor[.patch]` in its standard output as `x.y.z`, or `null`. The result is cached for the rest of the fetch. Scripts compare it with the minimum themselves (`version-compare`) and write their own messages.
- **Version gate.** Old CLIs may treat `/usage` as a prompt, so the host does not rely on scripts for this: before the main command of a probe with a minimum version, the host takes the version (running the version probe if the script has not) and, when it is unknown or lower than the minimum, raises a `script` error instead of running anything. A correct script checks first and never hits this.
- Main commands return `{code, stdout, stderr}`. A non-zero exit is not an error.
- Failures the probe raises itself (`{bin}` is the binary's file name without extension, `{n}` a timeout in whole seconds; `{reason}` is the platform's own text and not part of the conformance tests):

  | Situation | Kind | Message |
  | --- | --- | --- |
  | Start failed | `general` | `Failed to start {file name}: {reason}` |
  | Process timed out | `timeout` | `{bin} timed out after {n}s.` |
  | RPC error response | `rpc` | `{method}: {error message}` |
  | RPC request timed out | `timeout` | `{label} did not answer {method} within {n}s.` |
  | RPC server exited | `general` | `{label} exited: {line}`, where `{line}` is the last standard error line containing `ERROR`, else the last non-empty one, as `first-line` gives it; or `{label} exited unexpectedly.` |
  | RPC write failed | `general` | `{label} connection failed: {reason}` |

### 8.2 Grok

`grok-version` and `grok-usage`. CLI name `Grok CLI`. Minimum version `2.0.0`, version timeout 15 s. Main command `grok usage --json`, timeout 30 s, in the app's working directory (the CLI uses `/`, like an app started from the macOS Finder).

### 8.3 Antigravity

`agy-version` and `agy-usage`. CLI name `agy CLI`. Minimum version `1.1.11`, version timeout 10 s. Main command `agy -p /usage --output-format json`, timeout 90 s. Both commands run in a new temporary directory (`headroom-agy-…`) that is deleted afterwards, with `AGY_CLI_DISABLE_AUTO_UPDATE=true`, `NO_COLOR=1`, and a browser launcher that always fails: `BROWSER` points to it, and except on Windows, its directory (which also holds failing `open` and `xdg-open`) comes first in `PATH`. This keeps a signed-out CLI from opening sign-in pages.

### 8.4 Claude Code

`claude-version`, `claude-auth-status` and `claude-usage`. CLI name `Claude Code`. Minimum version `2.0.0` (gating both main commands), version timeout 15 s. All run in the probe directory `ClaudeProbe` inside Headroom's data directory (`%LOCALAPPDATA%\Headroom` on Windows, `~/Library/Application Support/Headroom` on macOS, `$XDG_DATA_HOME/Headroom` or `~/.local/share/Headroom` on Linux).

- `claude-auth-status`: `claude auth status --json`, timeout 15 s.
- `claude-usage`: writes `probe-settings.json` (`{"remoteControlAtStartup":false,"disableAllHooks":true}`) into the probe directory, then runs `claude --strict-mcp-config --settings <that file> /usage` with `NO_COLOR=1`, timeout 60 s. Afterwards it deletes the transcript folder Claude Code created for the probe directory: `<config>/projects/<name>`, where `<config>` is `CLAUDE_CONFIG_DIR` or `~/.claude` and `<name>` is the probe directory's full path with every character that is not an ASCII letter or digit replaced by `-`; only when `<name>` ends with `-Headroom-ClaudeProbe`.

### 8.5 Codex

`codex-usage`. CLI name `Codex CLI`. No version gate. Starts `codex -s read-only -a never app-server` as a JSON-RPC 2.0 server (newline-delimited JSON on stdin/stdout, label `codex app-server`) and:

1. requests `initialize` with `{"clientInfo":{"name":"headroom","version":"0.1.0"}}` (timeout 30 s), then sends the notification `initialized`; failures are raised;
2. requests `account/read` with `{}` (timeout 20 s);
3. requests `account/rateLimits/read` without params (timeout 20 s);
4. stops the server: closes its standard input, waits up to 2 s, kills its process tree.

It returns `{account, account-error, rate-limits, rate-limits-error}`: each request's `result` (`null` when absent or failed) and its failure as `{kind, message}` (`null` when it succeeded). The client ignores notifications and requests from the server and responses whose `id` does not match, and keeps draining standard error.

## 9. Limits

- A fetch has a deadline of 180 seconds; when it passes the fetch is cancelled (§3.5). The interpreter checks for cancellation at every element.
- Calls nest at most 256 deep (§3.4); JSON nests at most 64 deep (§5.3); output limits are in §8.1, regex limits in §5.4.

## 10. Future third-party scripts

Today every script ships inside the app. Because scripts can only call the probes above, a third-party script could at most misreport usage from CLIs Headroom already knows; adding a new CLI always means adding a probe to every host. If users can ever add scripts, they live in a separate directory, are off by default, and are enabled per file; the approval is tied to the file's hash. Their `note` and failure messages are shown as plain text, without links, and cut to a fixed length. Built-in provider ids cannot be reused.
