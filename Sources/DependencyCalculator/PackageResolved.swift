import Foundation
import Git
@preconcurrency import PathKit
import SelectiveTestShell

/// Pins of a SwiftPM `Package.resolved` (format versions 1, 2 and 3)
struct PackageResolved {
    struct Pin: Equatable {
        let identity: String
        /// Name of the package directory in `.build/checkouts`: the last component of the repository URL
        let checkoutName: String
        let state: [String: String]
    }

    let pins: [String: Pin]

    init(pins: [Pin]) {
        self.pins = Dictionary(pins.map { ($0.identity, $0) }, uniquingKeysWith: { _, last in last })
    }

    init(contents: String) throws {
        guard let data = contents.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw "Failed de-serializing Package.resolved"
        }

        // Version 1 nests the pins in "object" and names the fields differently
        let pinsJSON = (json["pins"] ?? (json["object"] as? [String: Any])?["pins"]) as? [[String: Any]] ?? []

        self.init(pins: pinsJSON.compactMap { pin -> Pin? in
            guard let location = (pin["location"] ?? pin["repositoryURL"]) as? String else {
                return nil
            }
            let checkoutName = Path(location).lastComponentWithoutExtension
            let identity = (pin["identity"] as? String) ?? checkoutName.lowercased()
            let state = (pin["state"] as? [String: Any] ?? [:]).compactMapValues { $0 is NSNull ? nil : "\($0)" }

            return Pin(identity: identity, checkoutName: checkoutName, state: state)
        })
    }

    /// Pins added, removed or moved to another version or revision compared to `base`
    func changedPins(since base: PackageResolved) -> [Pin] {
        let identities = Set(pins.keys).union(base.pins.keys).filter { pins[$0] != base.pins[$0] }

        return identities.compactMap { pins[$0] ?? base.pins[$0] }
    }
}

public extension Git {
    /// Folders with the sources of remote Swift packages whose pins changed in the changed `Package.resolved` files.
    ///
    /// SwiftPM (and Tuist) check remote packages out into the git-ignored `.build/checkouts` folder next to
    /// `Package.resolved`, so bumping a package changes no tracked file of the targets built from it.
    /// - Parameter baseRevision: revision to compare `Package.resolved` with. Without it every checkout
    ///   next to a changed `Package.resolved` is considered changed.
    func changedPackageCheckouts(changedFiles: Set<Path>, baseRevision: String?) -> Set<Path> {
        var result = Set<Path>()

        for path in changedFiles where path.lastComponent == "Package.resolved" {
            let checkouts = path.parent() + ".build" + "checkouts"

            guard checkouts.isDirectory else {
                logger.info("No package checkouts at \(checkouts) for the changed \(path)")
                continue
            }

            guard let baseRevision else {
                result.insert(checkouts)
                continue
            }

            do {
                let current = try path.exists ? PackageResolved(contents: path.read()) : PackageResolved(pins: [])
                let base = try contents(of: path, at: baseRevision).map(PackageResolved.init(contents:)) ?? PackageResolved(pins: [])
                let checkoutFolders = (try? checkouts.children()) ?? []

                for pin in current.changedPins(since: base) {
                    let names = Set([pin.checkoutName.lowercased(), pin.identity.lowercased()])

                    if let folder = checkoutFolders.first(where: { names.contains($0.lastComponent.lowercased()) }) {
                        result.insert(folder)
                    } else {
                        logger.info("No checkout of the changed package \(pin.identity) in \(checkouts)")
                    }
                }
            } catch {
                logger.warning("Cannot compare \(path) with \(baseRevision), considering all its checkouts changed: \(error)")
                result.insert(checkouts)
            }
        }

        return result
    }
}
