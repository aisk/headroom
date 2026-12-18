namespace Headroom.Script;

/// <summary>Static checks made when a document is loaded (SPEC §1.1, §3.3).</summary>
internal static class ScriptValidator
{
    /// <summary>Allowed attributes of each special form (required ones are checked where the form is evaluated).</summary>
    public static readonly IReadOnlyDictionary<string, string[]> SpecialForms = new Dictionary<string, string[]>
    {
        ["s"] = [], ["num"] = [], ["true"] = [], ["false"] = [], ["null"] = [], ["list"] = [], ["map"] = [],
        ["get"] = ["name", "path"], ["let"] = ["name"], ["do"] = [], ["fn"] = ["params"], ["call"] = [],
        ["if"] = [], ["when"] = [], ["cond"] = [], ["and"] = [], ["or"] = [], ["for"] = ["name", "index"],
        ["fail"] = ["kind"], ["raise"] = [], ["try"] = [],
    };

    private static readonly string[] Misplaced = ["case", "else", "catch", "finally"];

    public static void Validate(IEnumerable<object> block, IReadOnlySet<string> reserved, IReadOnlyDictionary<string, ScriptBuiltin> builtins)
    {
        foreach (var node in block)
        {
            if (node is ScriptElement element)
            {
                Validate(element, reserved, builtins);
            }
        }
    }

    private static void Validate(ScriptElement element, IReadOnlySet<string> reserved, IReadOnlyDictionary<string, ScriptBuiltin> builtins)
    {
        var name = element.Name;
        if (SpecialForms.TryGetValue(name, out var allowed))
        {
            CheckAttributes(allowed, element);
        }
        else if (builtins.TryGetValue(name, out var builtin))
        {
            CheckAttributes(builtin.Attributes, element);
        }
        else if (Misplaced.Contains(name))
        {
            throw element.Error($"<{name}> is not allowed here");
        }
        else
        {
            CheckAttributes([], element);
        }

        switch (name)
        {
            case "s":
            case "num":
                if (element.ElementChildren.Any())
                {
                    throw element.Error($"<{name}> may only contain text");
                }

                break;
            case "let":
                CheckName(element.Attribute("name"), element);
                Children(element);
                break;
            case "fn":
                foreach (var parameter in (element.Attribute("params") ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))
                {
                    CheckName(parameter, element);
                }

                Children(element);
                break;
            case "for":
                CheckName(element.Attribute("name"), element);
                CheckName(element.Attribute("index"), element);
                Children(element);
                break;
            case "fail":
                if (element.Attribute("kind") == "script")
                {
                    throw element.Error("a script cannot raise kind script");
                }

                Children(element);
                break;
            case "map":
                foreach (var child in element.Children)
                {
                    if (child is not ScriptElement entry)
                    {
                        throw element.Error("<map> may only contain key elements");
                    }

                    CheckAttributes([], entry);
                    Children(entry);
                }

                break;
            case "cond":
                foreach (var child in element.Children)
                {
                    if (child is not ScriptElement { Name: "case" or "else" } branch)
                    {
                        throw element.Error("<cond> may only contain <case> and <else>");
                    }

                    CheckAttributes([], branch);
                    Children(branch);
                }

                break;
            case "try":
                foreach (var child in element.Children)
                {
                    if (child is ScriptElement { Name: "catch" or "finally" } part)
                    {
                        CheckAttributes(part.Name == "catch" ? ["name", "kinds"] : [], part);
                        if (part.Name == "catch")
                        {
                            CheckName(part.Attribute("name"), part);
                        }

                        Children(part);
                    }
                    else if (child is ScriptElement expression)
                    {
                        Validate(expression, reserved, builtins);
                    }
                }

                break;
            default:
                Children(element);
                break;
        }

        void Children(ScriptElement target) => Validate(target.Children, reserved, builtins);

        void CheckName(string? bound, ScriptElement target)
        {
            if (bound is not null && reserved.Contains(bound))
            {
                throw target.Error($"{bound} is a reserved name");
            }
        }
    }

    private static void CheckAttributes(IReadOnlyCollection<string> allowed, ScriptElement target)
    {
        var unknown = target.Attributes.Keys.Where(key => !allowed.Contains(key)).Order(StringComparer.Ordinal).FirstOrDefault();
        if (unknown is not null)
        {
            throw target.Error($"unknown attribute {unknown} on <{target.Name}>");
        }
    }
}
