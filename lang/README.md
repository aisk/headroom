# Headroom Script

A small language for embedding in applications. It works like Scheme (expressions, lexical scope, closures, immutable values), but it has no text syntax of its own: **an XML document is the syntax tree**. Each element is a special form or a function call, attributes are static options, and child elements are arguments.

```xml
<module lang="1">
  <let name="factorial">
    <fn params="n">
      <if>
        <le><get name="n"/><num>1</num></le>
        <num>1</num>
        <mul>
          <get name="n"/>
          <factorial>
            <sub><get name="n"/><num>1</num></sub>
          </factorial>
        </mul>
      </if>
    </fn>
  </let>

  <let name="main">
    <fn params="">
      <log>
        <factorial><num>5</num></factorial>
      </log>
    </fn>
  </let>
</module>
```

A function is called by writing its name as an element, so `<factorial>` is used exactly like the built-in `<mul>`. The application loads the module and calls `main`; the script prints `120` through `log`, and the application decides where that goes: a log file, standard error, or nowhere.

The language itself can only compute: lists, maps, strings, regular expressions, JSON and time. Everything else comes from the host, which registers its own functions and calls the functions scripts define. Evaluation is bounded in depth, steps and sizes, so a script cannot hang or exhaust the application.

| Path | Contents |
| --- | --- |
| [`SPEC.md`](SPEC.md) | The specification every interpreter follows. |
| [`headroom-script.xsd`](headroom-script.xsd) | An XML Schema for editors and `xmllint`. |
| [`conformance/`](conformance) | The tests every interpreter must pass. |

Interpreters exist in C# ([`windows/src/Headroom.Script`](../windows/src/Headroom.Script)), Swift ([`macos/Sources/HeadroomCore/Script`](../macos/Sources/HeadroomCore/Script)), JavaScript ([`gnome/script`](../gnome/script)) and Python ([`cli/headroom/script`](../cli/headroom/script)). Headroom's own use of the language is in [`core/`](../core).
