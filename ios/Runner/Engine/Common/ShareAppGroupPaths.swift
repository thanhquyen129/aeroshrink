import Foundation

enum ShareAppGroupPaths {
    static let groupIdentifier = AeroShrinkAppGroup.identifier

    static func containerRoot() -> URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) {
            return url
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("AeroShrinkGroupFallback", isDirectory: true)
    }

    static func shareStagingRoot(sessionId: String) -> URL {
        containerRoot()
            .appendingPathComponent("aeroshrink_work/share_staging/\(sessionId)", isDirectory: true)
    }

    static func shareOutRoot(sessionId: String) -> URL {
        containerRoot()
            .appendingPathComponent("aeroshrink_work/share_out/\(sessionId)", isDirectory: true)
    }

    static func handoffDirectory(token: String) -> URL {
        containerRoot()
            .appendingPathComponent("\(AeroShrinkAppGroup.shareHandoffRoot)/\(token)", isDirectory: true)
    }

    static func handoffURL(token: String) -> URL {
        URL(string: "\(AeroShrinkAppGroup.urlScheme)://share-handoff/\(token)")!
    }

    @discardableResult
    static func deleteSessionDirs(sessionId: String) -> Void {
        let fm = FileManager.default
        try? fm.removeItem(at: shareStagingRoot(sessionId: sessionId))
        try? fm.removeItem(at: shareOutRoot(sessionId: sessionId))
    }
}