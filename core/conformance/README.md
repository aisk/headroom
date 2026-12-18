# Headroom profile conformance tests

Every Headroom frontend must pass these, in addition to the [language tests](../../lang/conformance/README.md), using the same format.

The runner creates an engine with the profile `headroom/1`, registers the host functions of [PROFILE.md](../PROFILE.md) §5 (the probes without implementations), and loads `../prelude.xml`.

- `profile.xml` has the root `<tests>`: tests of the prelude and the pure host functions, evaluated like language tests.
- Every other file has the root `<module-tests module="…" entry="fetch">` and tests `../providers/<module>.xml`. Probes are stubbed with `<stub name="grok-usage">`. A successful result must also pass the checks of PROFILE.md §3 before it is compared with `<expect>`.
