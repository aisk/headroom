import Foundation

/// Finds and loads the bundled scripts (PROFILE.md §1).
public enum ProviderCatalog {
    /// Release builds read only the app bundle's `Resources/core`. Debug builds also honour
    /// `HEADROOM_CORE_DIR` and fall back to the repository's `core` folder.
    public static var coreDirectory: URL? {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["HEADROOM_CORE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("core", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("prelude.xml").path)
        {
            return bundled
        }
        #if DEBUG
        return repositoryCore(above: URL(fileURLWithPath: #filePath))
        #else
        return nil
        #endif
    }

    /// The repository's `core` folder: the first folder named `core` holding a `prelude.xml`, looking up from `file`.
    public static func repositoryCore(above file: URL) -> URL? {
        var directory = file.deletingLastPathComponent()
        while directory.pathComponents.count > 1 {
            let core = directory.appendingPathComponent("core", isDirectory: true)
            if FileManager.default.fileExists(atPath: core.appendingPathComponent("prelude.xml").path) {
                return core
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    /// The id of every provider script in `directory/providers` (`<id>.xml`), in alphabetical order.
    public static func providerIds(in directory: URL) throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: directory.appendingPathComponent("providers", isDirectory: true).path)
            .filter { $0.hasSuffix(".xml") }
            .map { String($0.dropLast(".xml".count)) }
            .sorted()
    }

    /// Loads the prelude and the named provider scripts from `directory`.
    public static func loadProviders(_ ids: [String], from directory: URL) async throws -> [ScriptUsageProvider] {
        let engine = try await makeEngine(directory)
        var providers = [ScriptUsageProvider]()
        for id in ids {
            providers.append(try await load(id, from: directory, engine: engine))
        }
        return providers
    }

    /// Every bundled provider. A script that cannot be loaded is a build bug; its provider shows why in the
    /// panel instead of disappearing, and the other providers still load.
    public static func loadBundled() async -> [any UsageProvider] {
        guard let directory = coreDirectory, let ids = try? providerIds(in: directory) else {
            NSLog("Headroom: the provider scripts are missing from the app bundle.")
            return []
        }
        let engine: ScriptEngine
        do {
            engine = try await makeEngine(directory)
        } catch {
            NSLog("Headroom: could not load the prelude: \(error)")
            return ids.map(unavailable)
        }
        var providers = [any UsageProvider]()
        for id in ids {
            do {
                providers.append(try await load(id, from: directory, engine: engine))
            } catch {
                NSLog("Headroom: could not load the \(id) script: \(error)")
                providers.append(unavailable(id))
            }
        }
        return providers
    }

    /// `loadBundled` for the app's start. Loading only parses the scripts and evaluates their module scopes (no
    /// processes, nothing on the main actor), so blocking for it takes milliseconds.
    public static func loadBundledBlocking() -> [any UsageProvider] {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.providers = await loadBundled()
            done.signal()
        }
        done.wait()
        return box.providers
    }

    private static func makeEngine(_ directory: URL) async throws -> ScriptEngine {
        let prelude = try Data(contentsOf: directory.appendingPathComponent("prelude.xml"))
        return try await HeadroomProfile.makeEngine(prelude: prelude)
    }

    private static func load(_ id: String, from directory: URL, engine: ScriptEngine) async throws -> ScriptUsageProvider {
        let file = "\(id).xml"
        let data = try Data(contentsOf: directory.appendingPathComponent("providers").appendingPathComponent(file))
        let module = try await engine.load(data, file: file)
        return ScriptUsageProvider(document: try ProviderModule(module: module))
    }

    private static func unavailable(_ id: String) -> UnavailableUsageProvider {
        // The script's own name is not known; the id ("claude") is close to it.
        let name = id.prefix(1).uppercased() + id.dropFirst()
        return UnavailableUsageProvider(id: id, displayName: name, message: "Headroom could not load its \(name) script.")
    }

    private final class ResultBox: @unchecked Sendable {
        var providers: [any UsageProvider] = []
    }
}
