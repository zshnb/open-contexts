import Foundation

public struct InstalledApp: Equatable {
    public let name: String
    public let bundleID: String

    public init(name: String, bundleID: String) {
        self.name = name
        self.bundleID = bundleID
    }
}

public enum InstalledApps {
    public static func load() -> [InstalledApp] {
        let fileManager = FileManager.default
        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]

        var seenBundleIDs = Set<String>()
        var apps: [InstalledApp] = []

        for root in roots {
            guard let contents = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in contents where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.isEmpty,
                      !seenBundleIDs.contains(bundleID) else { continue }

                let info = bundle.localizedInfoDictionary ?? bundle.infoDictionary ?? [:]
                let name = (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                guard !name.isEmpty else { continue }

                seenBundleIDs.insert(bundleID)
                apps.append(InstalledApp(name: name, bundleID: bundleID))
            }
        }

        return apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedAscending || (order == .orderedSame && $0.bundleID < $1.bundleID)
        }
    }
}
