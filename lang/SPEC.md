# Headroom Script

Headroom Script is a small language for embedding in applications. Its power comes from the host: a program that embeds it registers host functions (reading a device, calling a service, running a fixed command) and calls functions that scripts define. Scripts decide what to do with what host functions return; they cannot reach the outside world any other way.

The language is expression oriented, lexically scoped and has first-class closures, like Scheme, but it has no text syntax of its own: **an XML document is the syntax tree**. It has built-in lists and ordered maps instead of pairs, no `define`, no macros, no continuations and no mutation.

This document is the contract every interpreter follows; `conformance/` holds the tests every interpreter must pass. Interpreters exist in C# (Windows), Swift (macOS), JavaScript (GNOME Shell) and Python (CLI). A host's own functions, document rules and policies form a **profile**, specified separately; Headroom's is [`../core/PROFILE.md`](../core/PROFILE.md).

[`headroom-script.xsd`](headroom-script.xsd) is an XML Schema for editors and `xmllint`. It catches structural mistakes (unknown attributes, malformed `<num>`, a `<let>` without a name) but not everything this document requires; where the two differ, this document wins. A module can point editors to it with `<?xml-model href="…/headroom-script.xsd"?>` before its root; processing instructions are ignored when it runs.

Language version: **1**.

## 1. Documents

### 1.1 Loading

Documents are UTF-8: a document that is not valid UTF-8 or whose XML declaration names another encoding is rejected, and so is a document with a `DOCTYPE` declaration. Elements nest at most 64 deep. XML normalizes line breaks to `\n`; a carriage return is written `&#13;`. XML 1.0 cannot contain most control characters (U+0000–U+001F other than tab, line feed and carriage return), not even as character references; a script that needs one builds it with `json-parse` (`"\u001b"`).

Where documents come from is the host's decision. A host that ships scripts with the application should load them only from inside the shipped program, never from a path the user's environment controls.

When a document is loaded the interpreter checks it statically and rejects it with a `script` error (§3.5) on: unknown attributes, binding a reserved name (§3.3), and a malformed header.

### 1.2 Modules

```xml
<module lang="1" profile="headroom/1">
  <let name="limit"><num>3</num></let>
  <let name="check"><fn params="">…</fn></let>
</module>
```

A document's root is `<module>`, and its children are `<let>` elements only.

| Attribute | Required | Meaning |
| --- | --- | --- |
| `lang` | yes | The language version the module is written for. Version 1 interpreters accept only `1`. |
| `profile` | when the host has one | The host profile the module is written for, `name/version`. A host that embeds the language with a profile rejects modules that do not name exactly that profile; a host without one rejects modules that name any. |

The `<let>` elements are evaluated once, in order, when the module is loaded, forming the **module scope**. While a module loads, effectful host functions (§6) are unavailable, so loading has no effects. Every top-level binding is visible to the host, which reads values by name and calls functions by name (§6.3); there is no export list.

**Preludes** are modules a host loads before any other. Their bindings form the **global scope**, which sits between the built-ins and every module scope. There is no `import`: what a module can see is decided by the host.

## 2. Values

| Type | Notes |
| --- | --- |
| `null` | |
| `bool` | |
| `number` | IEEE 754 double. NaN and infinities never escape a built-in: an operation that would produce one is a `script` error. `-0` is treated as `0`. |
| `string` | A sequence of Unicode scalar values. Lengths, indices, comparison and map keys work on scalar values, never on UTF-16 units, grapheme clusters, or canonical equivalence. |
| `list` | Ordered, zero-based. |
| `map` | String keys, insertion ordered. |
| `fn` | A closure or a host function. |

All values are immutable. Operations that "change" a list or map return a new one.

**Truthiness:** `false` and `null` are false; every other value, including `0`, `""` and empty collections, is true.

**Equality** (`eq`, `ne`, `index-of` on lists): same type and same value. Numbers compare numerically, strings by scalar values, lists and maps structurally (map key order is ignored), functions by identity. Values of different types are never equal (`"0"` ≠ `0`).

**Text form** (used by `str`, `join`, `fail` and `log`): a string is itself; `null` is the empty string; booleans are `true` and `false`; a number is written as ECMAScript's `Number::toString` writes it (`42`, `0.5`, `1e+21`, `1e-7`). Lists, maps and functions have no text form: using one is a `script` error (use `to-json`).

**Number grammar** (for `<num>` and `to-number`, after trimming whitespace): `[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?`. Nothing else is a number: no `nan`, `infinity`, hex, or leading `.`.

**Whitespace** (for `trim`, `trim-end`, the number grammar and text normalization): the characters with the Unicode `White_Space` property.

**Case:** `lower`, `upper` and every `ignore-case` option map ASCII letters only. Other characters are compared and returned unchanged.

## 3. Evaluation

### 3.1 Nodes

Comments and processing instructions are ignored everywhere and do not split text.

All character data between two elements (or between an element boundary and an element), including entity references and CDATA sections, forms **one text literal**. Unless the run contains a CDATA section, it is normalized: a run consisting only of whitespace is dropped; otherwise, when its leading whitespace contains a line break, the leading whitespace is removed, and the same for trailing whitespace. Whitespace without a line break is kept, so `Failed: <x/>` keeps its space. A run that contains CDATA is used exactly as written.

An **element** is an expression. Its name selects what it does:

1. a special form (§4), else
2. a function in scope with that name: the element is a call (§3.4), else
3. a `script` error: unknown element.

Built-in functions (§5), host functions (§6) and prelude functions are ordinary bindings in the outer scopes. XML names cannot contain `?` or `!`; predicates are named `is-…`.

### 3.2 Attributes and arguments

Attributes are **static**: they are never evaluated. They carry names (`<let name="x">`), options (`ignore-case="true"`) and other constants. Each special form, built-in and host function declares the attributes it accepts; any other attribute is an error, so typos fail loudly. Boolean attributes accept exactly `true` and `false`; numeric attributes follow the number grammar. Calls of user functions accept no attributes.

Children are **dynamic**: the positional arguments of a call, evaluated left to right, each child (element or text literal) giving one argument.

### 3.3 Blocks, scope and names

A **block** is a sequence of children evaluated in order; its value is the value of the last child, or `null` when it is empty or ends in `<let>`. Text literals in a block are string values like anywhere else.

`<let name="x">block</let>` may only appear as a child of a block or of `<module>`. It evaluates its content (a block) and binds the result to `x` for the **rest of the enclosing block**. A later `<let>` with the same name shadows it from there on, so step-by-step rebinding works: `<let name="text"><trim><get name="text"/></trim></let>` reads the outer `text`. The one exception: when the content is a single `<fn>` element, the name is already bound inside that function, so it can call itself. A function can only call functions bound before it.

Scope is lexical: a closure sees the bindings in scope where its `<fn>` was evaluated.

**Reserved names:** names of special forms, built-ins, host functions and prelude bindings cannot be bound by `<let>`, `<fn params>`, `<for name|index>` or `<catch name>`. This is checked when a document is loaded, so a variable never hides a function. Because a host function's name becomes reserved, adding one can break existing scripts; profiles treat that as a new profile version.

### 3.4 Calls

`<name>args…</name>` calls the function bound to `name` with the children as arguments. Calling a user function with the wrong number of arguments is a `script` error; built-ins and host functions declare their arity. A function value that is not bound to a name is called with `<call>` (§4).

### 3.5 Errors

An error has a `kind` (string) and a `message` (string). It is raised by `<fail>` and `<raise>`, by built-ins, by host functions and by the interpreter. Kinds are open: the language defines two, and profiles define their own.

| Kind | Raised for |
| --- | --- |
| `general` | The default for `<fail>` and for failures without a more specific kind; also `json-parse` on invalid JSON. |
| `script` | A mistake in the script: unknown element, bad arity, wrong type, unbound variable, a limit exceeded (§7). **Never caught by `<catch>`.** |

When the host cancels an evaluation (it was asked to stop, or a deadline passed), evaluation stops with a cancellation that no `<catch>` sees; `<finally>` blocks still run.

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
| `<try>block… <catch name="e" kinds="k1 k2">block</catch> <finally>block</finally></try>` | Evaluates the leading children as a block. If that raises an error whose kind is listed in `kinds` (default: every kind except `script`), the `catch` block runs with `e` bound to `{kind, message}`, and its value is the value of the `try`. The `finally` block always runs afterwards, also on `script` errors and cancellation; its value is discarded, and an error it raises replaces the original one. Bindings made in the leading block are not visible in `catch` or `finally`. `catch` and `finally` are each optional, at least one is required, and they come last in that order. |

## 5. Standard library

The built-in functions are always available. `?` marks an optional argument, `…` any number. Arguments of the wrong type are a `script` error unless stated otherwise.

### 5.1 Values and numbers

| Function | Value |
| --- | --- |
| `eq a b`, `ne a b` | Equality as in §2. |
| `lt a b`, `le`, `gt`, `ge` | Two numbers, or two strings compared by scalar values. |
| `not x` | Negated truthiness. |
| `add a b`, `sub`, `mul`, `div` | Arithmetic. Division by zero is a `script` error. |
| `mod a b` | Remainder with the sign of `a` (`-7 mod 3` is `-1`). |
| `min x…`, `max x…` | The smallest (largest) of one or more numbers. |
| `abs x` | Absolute value. |
| `floor x`, `ceil x` | Largest integer ≤ `x`; smallest integer ≥ `x`. |
| `round x` | Nearest integer, halves away from zero. |
| `clamp x lo hi` | `x` limited to `[lo, hi]`. |
| `is-integer x` | Whether `x` is a number without a fraction. |
| `is-null x`, `is-bool`, `is-number`, `is-string`, `is-list`, `is-map`, `is-fn` | Type tests. |

### 5.2 Collections

| Function | Value |
| --- | --- |
| `len x` | Length of a string, list or map. |
| `at x key` | One `<get path>` step with a computed key (string for maps, number for lists). |
| `has-key map key` | Whether `map` has `key`, also when its value is `null`. |
| `put map key value` | A copy of `map` with `key` set; an existing key keeps its position. |
| `remove map key` | A copy of `map` without `key` (unchanged when it is missing). |
| `keys map`, `values map` | The keys (values), in order. |
| `merge map…` | The maps combined left to right as by `put`: a later value wins, a key keeps its first position. No maps give an empty map. |
| `append list item` | A copy of `list` with `item` at the end. |
| `concat list…` | The lists joined. |
| `flatten list` | The items of the items, one level deep. Every item must be a list. |
| `range n` | `[0, 1, …, n-1]`. |
| `first list`, `last list` | The item, or `null` for an empty list. |
| `slice x start end?` | Sub-list or substring from `start` (inclusive) to `end` (exclusive, default the end). Indices are clamped to the valid range. |
| `index-of x item` | First index of `item` in a list, or of a substring in a string, else `-1`. `last-index-of` searches from the end. |
| `sort list` | The items in ascending order: all numbers, or all strings compared by scalar values; anything else is a `script` error. Stable. |
| `sort-by list f` | The items ordered by the keys `f(item)`, which follow the rules of `sort`. Stable; `f` is called once per item. |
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
| `strip-ansi s` | Without ANSI escape sequences: CSI (`ESC [ … final byte`), OSC (`ESC ] … BEL` or `ESC ] … ESC \`) and two-character escapes (`ESC` followed by one of `@`–`Z`, `\`, `]`–`_`). |
| `to-number s` | The number by the number grammar, or `null` (also when `s` is not a string). |
| `to-fixed x digits` | `x` written with exactly `digits` (an integer 0–20) decimals and no exponent, rounded half away from zero on the exact value of the double (`0.125` gives `0.13` with 2 digits, `1.005` gives `1.00` because that double is below 1.005). No minus sign when the result is zero. `x` must be below 1e21 in magnitude. |
| `to-json x` | Compact JSON: map keys in order, numbers in their text form, strings escaping only `"`, `\` and characters below U+0020 (`\n`, `\r`, `\t`, `\b`, `\f`, else `\u00XX` with lowercase hex). Functions are a `script` error. |
| `json-parse s` | The value in JSON text `s` (RFC 8259): objects become maps in document order, a duplicate key keeps its first position and its last value, arrays become lists, numbers doubles. Nesting deeper than 64 is a `script` error. Invalid JSON raises `general` with the message `invalid JSON`. |

### 5.4 Regular expressions

The pattern is the static attribute `pattern`; it only needs XML escaping (`&lt;`, `&amp;`, `&quot;`). Options: the boolean attributes `ignore-case` (only ASCII letters are guaranteed to fold the same on every host), `multiline` (`^`/`$` match at `\n`) and `dotall` (`.` matches `\n`). Only `\n` is a line terminator.

Patterns use what .NET (`RegexOptions.CultureInvariant`), ICU (`NSRegularExpression` with `useUnixLineSeparators`), Python's `re` and JavaScript's `RegExp` (in Unicode mode, with patterns rewritten so that only `\n` ends a line) agree on: literals, character classes with ranges and negation, `.`, quantifiers `* + ? {n} {n,} {n,m}` and their lazy forms, anchors `^ $`, alternation, groups, `(?:…)`, named groups `(?<name>…)` where `name` matches `[A-Za-z][A-Za-z0-9]*`, lookahead `(?=…) (?!…)`, and the escapes `\d \s \w \b \t \n \\` plus escaped metacharacters. `\d`, `\s` and `\w` may differ between hosts on non-ASCII text; use explicit classes when that matters. Scripts must not use patterns whose time can grow faster than linearly with the input (nested quantifiers over overlapping classes); hosts stop a match after 2 seconds with a `script` error where the engine allows it.

| Function | Value |
| --- | --- |
| `test s` | Whether the pattern matches somewhere in `s`. |
| `match s` | For the first match, a map with key `0` for the whole match, then one key per named group in pattern order (`null` when the group did not participate); `null` when there is no match. |
| `scan s` | The list of such maps for all non-overlapping matches. |
| `replace s with` | All matches replaced by the literal string `with` (no group references). |

### 5.5 Time and logging

The clock, the local time zone and the log come from the call's context (§6.3), so hosts and tests can fix them.

| Function | Value |
| --- | --- |
| `now` | The current time as `YYYY-MM-DDTHH:MM:SSZ` (UTC, whole seconds). |
| `parse-time x` | `x` as `YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds, or `null` when it cannot be read, is `null`, or falls outside the years 1–9999. `x` is a number of seconds since the Unix epoch, a string holding such a number, an ISO 8601 date-time string (`T` or a space between date and time) with an optional fraction of any length and an offset or `Z` (none means UTC), or a date `YYYY-MM-DD` (midnight UTC). |
| `log parts…` | Hands the concatenated text forms to the context's log, if it has one; otherwise does nothing. Value `null`. |

## 6. Embedding

### 6.1 Host functions

A host registers its functions before it loads any document. Each declares:

- a **name** (it becomes a reserved name, §3.3),
- its **arity** (minimum and maximum, or any number) and the **attributes** it accepts,
- whether it is **pure** or **effectful**.

Pure host functions behave like built-ins and may be called while modules load. Effectful ones touch the world, so they are unavailable while a module loads: calling one then is a `script` error. An effectful function may be declared without an implementation; each call (§6.3) then supplies one, and a call without one fails with a `script` error saying the function is not available. This is how a host binds per-call resources, and how tests replace host functions with stubs.

A host function returns a value or raises an error with a kind of its choice (§3.5), never `script` unless the script misused it.

### 6.2 Profiles

A profile is everything a host adds to the language, specified in its own document: its name and version (`headroom/1`), its host functions, its error kinds, its preludes, the bindings it expects modules to define and the shape of their values, its limits and its loading policy. Modules name the profile they are written for (§1.2).

### 6.3 Interface

Every interpreter offers the same operations, in its own language's style:

| Operation | Does |
| --- | --- |
| create an engine | with the profile name (or none) |
| register a host function | §6.1 |
| load a prelude | parse, check and evaluate a module; its bindings join the global scope |
| load a module | parse, check and evaluate a module; returns it |
| read a binding | a module's top-level value by name |
| call a function | a module's top-level function by name, with arguments and a **context**: the clock, the local time zone, a log, implementations of effectful functions, and a way to cancel (a deadline or a stop signal) |

Values cross the boundary as the host language's null, booleans, doubles, strings, lists and insertion-ordered maps; functions are opaque. Errors cross as `{kind, message}`; cancellation is distinct from every error.

## 7. Limits

These hold in every interpreter, so a script behaves the same on every host:

- Calls nest at most 256 deep, and a document's elements at most 64 (§1.1).
- An evaluation (loading one module, or one call from the host) evaluates at most 1,000,000 elements.
- A list or map has at most 1,000,000 items, and a string at most 8,388,608 scalars; a built-in or host function result over a limit is a `script` error.
- JSON nests at most 64 deep (§5.3); regex limits are in §5.4.
- The interpreter checks for cancellation at every element.

Exceeding a limit is a `script` error. Profiles may add their own limits, such as a deadline for a call.

## 8. Conformance

`conformance/` holds the language tests; see its README for the format. Profiles have their own tests, which use the same format plus module tests with stubbed host functions.
