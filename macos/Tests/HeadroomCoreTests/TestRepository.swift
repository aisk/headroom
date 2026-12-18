import Foundation
@testable import HeadroomCore

/// The repository the tests run in, for the files shared by every frontend (lang/, core/).
enum TestRepository {
    static let core: URL = {
        guard let core = ProviderCatalog.repositoryCore(above: URL(fileURLWithPath: #filePath)) else {
            fatalError("The repository's core folder (with prelude.xml) was not found above \(#filePath).")
        }
        return core
    }()

    static let root: URL = core.deletingLastPathComponent()
}
