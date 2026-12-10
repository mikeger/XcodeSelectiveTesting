//
//  Created by Mike Gerasymenko <mike@gera.cx>
//

import Foundation
import PathKit
import Logging
import Workspace

public extension WorkspaceInfo {
    /// - Parameter changedFolders: folders whose every file is considered changed, e.g. checkouts of updated packages
    func affectedTargets(changedFiles: Set<Path>,
                         changedFolders: Set<Path> = [],
                         incldueIndirectlyAffected: Bool = true) -> Set<TargetIdentity> {
        let directlyChanged = directlyChangedTargets(changedFiles: changedFiles)
            .union(targetsInside(changedFolders))

        if incldueIndirectlyAffected {
            let indirectlyAffected = indirectlyAffectedTargets(targets: directlyChanged)
            return directlyChanged.union(indirectlyAffected)
        }

        let directlyAffected = directlyAffectedTargets(targets: directlyChanged)
        return directlyChanged.union(directlyAffected)
    }

    private func directlyChangedTargets(changedFiles: Set<Path>) -> Set<TargetIdentity> {
        var result = Set<TargetIdentity>()

        for path in changedFiles {
            if let targets = targetsForFiles[path] {
                result = result.union(targets)
            } else if let targetFromFolder = targetForFolder(path) {
                result.insert(targetFromFolder)
            } else {
                logger.info("Changed file at \(path) appears not to belong to any target")
            }
        }

        return result
    }

    private func targetsInside(_ changedFolders: Set<Path>) -> Set<TargetIdentity> {
        let prefixes = changedFolders.map { $0.string + "/" }
        guard !prefixes.isEmpty else {
            return []
        }

        func isInside(_ path: Path) -> Bool {
            prefixes.contains { path.string.hasPrefix($0) }
        }

        let targetsWithFiles = files.filter { _, paths in paths.contains(where: isInside) }.keys
        let targetsWithFolders = folders.filter { path, _ in isInside(path) }.values

        return Set(targetsWithFiles).union(targetsWithFolders)
    }

    func directlyAffectedTargets(targets: Set<TargetIdentity>) -> Set<TargetIdentity> {
        var result = Set<TargetIdentity>()

        for targetAffected in targets {
            result = result.union(dependencyStructure.affected(by: targetAffected))
        }

        return result
    }

    internal func targetForFolder(_ path: Path) -> TargetIdentity? {
        return folders.first { folder, _ in
            path.string.contains(folder.string + "/")
        }?.value
    }

    func indirectlyAffectedTargets(targets: Set<TargetIdentity>) -> Set<TargetIdentity> {
        var result = Set<TargetIdentity>()

        for targetAffected in targets {
            let affected = dependencyStructure.affected(by: targetAffected)
            let nextLevelAffected = indirectlyAffectedTargets(targets: affected)
            result = result.union(affected).union(nextLevelAffected)
        }

        return result
    }
}
