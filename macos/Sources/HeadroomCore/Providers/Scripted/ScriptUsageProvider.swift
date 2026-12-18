import Foundation

/// A usage provider implemented by a provider script and the macOS probes.
public struct ScriptUsageProvider: UsageProvider {
    let document: ScriptProviderDocument

    init(document: ScriptProviderDocument) {
        self.document = document
    }

    public var id: String { document.id }

    public var displayName: String { document.name }

    public var pauseAutoRefreshWhenSignedOut: Bool { document.pauseWhenSignedOut }

    public func isInstalled() -> Bool {
        CliLocator.find(document.binary, overrideEnvironmentVariable: document.overrideEnvironmentVariable) != nil
    }

    public func fetch() async throws -> UsageSnapshot {
        let session = MacProbeSession()
        defer { session.close() }
        return try await document.fetchSnapshot(context: ScriptContext(functions: session.functions()))
    }
}

/// Finds and loads the bundled scripts (PROFILE.md §1).
public enum ScriptCatalog {
    /// Release builds read only the app bundle's `Resources/core`. Debug builds also honour
    /// `HEADROOM_CORE_DIR` and fall back to the repository's `core/headroom` folder.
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
        // macos/Sources/HeadroomCore/Providers/Scripted/ScriptUsageProvider.swift -> repository root.
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return repository.appendingPathComponent("core/headroom", isDirectory: true)
        #else
        return nil
        #endif
    }

    /// Loads the prelude and the named provider scripts from `directory`.
    public static func loadProviders(_ ids: [String], from directory: URL) async throws -> [ScriptUsageProvider] {
        let prelude = try Data(contentsOf: directory.appendingPathComponent("prelude.xml"))
        let engine = try await HeadroomProfile.makeEngine(prelude: prelude)
        var providers = [ScriptUsageProvider]()
        for id in ids {
            let file = "\(id).xml"
            let data = try Data(contentsOf: directory.appendingPathComponent("providers").appendingPathComponent(file))
            let module = try await engine.load(data, file: file)
            providers.append(ScriptUsageProvider(document: try ScriptProviderDocument(module: module)))
        }
        return providers
    }

    /// Loads providers synchronously at app start. Loading only parses and evaluates the scripts' module
    /// scopes (no processes), so this takes milliseconds.
    public static func loadProvidersBlocking(_ ids: [String]) -> Result<[ScriptUsageProvider], Error> {
        guard let directory = coreDirectory else {
            return .failure(UsageProviderError("The provider scripts are missing from the app bundle."))
        }
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.result = .success(try await loadProviders(ids, from: directory))
            } catch {
                box.result = .failure(error)
            }
            done.signal()
        }
        done.wait()
        return box.result!
    }

    private final class ResultBox: @unchecked Sendable {
        var result: Result<[ScriptUsageProvider], Error>?
    }
}
