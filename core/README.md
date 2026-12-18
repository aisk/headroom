# Headroom provider scripts

Each AI CLI is read by one [Headroom Script](../lang) module, shared by the frontends instead of a parser per platform. The macOS app and the command line run them; the Windows app still has its own C# parsers until its interpreter is written.

| Path | Contents |
| --- | --- |
| [`PROFILE.md`](PROFILE.md) | The Headroom profile: provider modules, results, and the host functions that run the CLIs. |
| [`prelude.xml`](prelude.xml) | Helpers shared by every provider script. |
| [`providers/`](providers) | One script per CLI. |
| [`conformance/`](conformance) | Tests of the prelude and of each provider, with the CLIs stubbed. |
