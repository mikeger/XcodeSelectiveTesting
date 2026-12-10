//
//  Created by Mike Gerasymenko <mike@gera.cx>
//

import Foundation
import Git
@preconcurrency import PathKit
import Logging
import SelectiveTestShell
import Workspace
import XcodeProj

let logger = Logger(label: "cx.gera.XcodeSelectiveTesting")

extension PBXBuildFile {
    func paths(projectFolder: Path) -> [Path] {
        guard let file else {
            logger.warning("PBXBuildFile without file: self=\(self), \n self.product=\(String(describing: product))")
            return []
        }
        
        // Resolve paths through the whole group chain and the source tree of every element:
        // groups without a path (e.g. virtual groups) must not cut off the paths of their ancestors.
        let paths: [Path] = switch file {
        case let group as PBXGroup:
            group.children.compactMap { child in
                child.path.map { childPath in
                    ((try? group.parent?.fullPath(sourceRoot: projectFolder)) ?? projectFolder) + childPath
                }
            }
        default:
            ((try? file.fullPath(sourceRoot: projectFolder)) ?? nil).map { [$0] } ?? []
        }

        guard paths.count > 0 else {
            logger.warning("File without paths: self=\(self), \n self.file=\(String(describing: file)), \n self.product=\(String(describing: product))")
            return []
        }

        return paths
    }
}

extension PBXNativeTarget {
    func canProduce(_ productName: String) -> Bool {
        if productNameWithExtension()?.lowercased() == productName.lowercased() {
            return true
        }

        // A prebuilt .xcframework named after the target is a binary of this target
        // (e.g. external dependencies precompiled by the Tuist binary cache)
        let linkedPath = Path(productName)
        if linkedPath.extension?.lowercased() == "xcframework" {
            let binaryName = linkedPath.lastComponentWithoutExtension.lowercased()
            let producedName = productNameWithExtension().map { Path($0).lastComponentWithoutExtension.lowercased() }
            return binaryName == producedName || binaryName == name.lowercased()
        }

        guard let ext = productType?.fileExtension else {
            return false
        }
        // productNameWithExtension() is not always returning a correct name for the framework.
        // Assume a tragetName.extension is a correct framework name, as a last resort
        return "\(name).\(ext)".lowercased() == productName.lowercased()
    }
}

extension WorkspaceInfo {
    /// Checks if the root Package.swift should be evaluated. It depends if there is a project file already. Project file is considered a higher level definition and should be parsed first.
    private static func shouldIncludeRootPackage(at path: Path) throws -> Bool {
        switch path.extension {
        case "xcodeproj":
            return false
        case "xcworkspace":
            let workspace = try XCWorkspace(path: path)
            let projects = try workspace.allProjects(basePath: path.parent())
            
            if projects.contains(where: { (_, path) in
                path.contains("xcodeproj")
            }) {
                return false
            }
            else {
                return true
            }
        default:
            return true
        }
    }
    
    public static func parseWorkspace(at proposedPath: Path,
                                      config: WorkspaceInfo.AdditionalConfig? = nil,
                                      exclude: [String]) throws -> WorkspaceInfo
    {
        var path = proposedPath
        
        if path.extension != "xcworkspace" && path.extension != "xcodeproj" {
            if let altPath = path.glob("*.xcworkspace").first ?? path.glob("*.xcodeproj").first {
                path = altPath
            }
        }
        
        let includeRootPackage = try shouldIncludeRootPackage(at: path)
        var (packageWorkspaceInfo, packages) = try parsePackages(in: path, includeRootPackage: includeRootPackage, exclude: exclude)

        var resultDependencies = packageWorkspaceInfo.dependencyStructure
        var files = packageWorkspaceInfo.files
        var folders = packageWorkspaceInfo.folders
        var candidateTestPlans = packageWorkspaceInfo.candidateTestPlans

        let allProjects: [(XcodeProj, Path)]
        var workspaceDefinitionPath: Path? = nil
        
        if path.extension == "xcworkspace" {
            let workspace = try XCWorkspace(path: path)

            workspaceDefinitionPath = path + "contents.xcworkspacedata"
            allProjects = try workspace.allProjects(basePath: path.parent())
        } else if path.extension == "xcodeproj" {
            allProjects = try [(XcodeProj(path: path), path)]
        } else {
            allProjects = []
        }

        try allProjects.forEach { project, projectPath in
            let newDependencies = try parseProject(from: project,
                                                   path: projectPath,
                                                   packages: &packages,
                                                   allProjects: allProjects)
            resultDependencies = resultDependencies.merging(with: newDependencies.dependencyStructure)

            let projectDefinitionPath = projectPath + project.projectFormat.fileName

            var newFiles = [TargetIdentity: Set<Path>]()

            // Append project and workspace paths, as they might affect the project compilation
            for (target, files) in newDependencies.files {
                if let workspaceDefinitionPath {
                    newFiles[target] = files.union([workspaceDefinitionPath, projectDefinitionPath])
                } else {
                    newFiles[target] = files.union([projectDefinitionPath])
                }
            }

            files = files.merging(with: newFiles)
            folders = folders.merging(with: newDependencies.folders)
            candidateTestPlans.append(contentsOf: newDependencies.candidateTestPlans)
        }

        let workspaceInfo = WorkspaceInfo(files: files,
                                          folders: folders,
                                          dependencyStructure: resultDependencies,
                                          candidateTestPlans: candidateTestPlans)
        let finalWorkspaceInfo: WorkspaceInfo
        if let config {
            let additionalBasePath: Path
            if path.extension == "xcworkspace" || path.extension == "xcodeproj" {
                additionalBasePath = path.parent()
            } else {
                additionalBasePath = path
            }
            // Process additional config
            finalWorkspaceInfo = processAdditional(config: config,
                                                   workspaceInfo: workspaceInfo,
                                                   basePath: additionalBasePath)
        } else {
            finalWorkspaceInfo = workspaceInfo
        }

        return finalWorkspaceInfo.pruningDisconnectedTargets()
    }

    static func processAdditional(config: WorkspaceInfo.AdditionalConfig,
                                  workspaceInfo: WorkspaceInfo,
                                  basePath: Path) -> WorkspaceInfo
    {
        var files = workspaceInfo.files
        var folders = workspaceInfo.folders
        var resultDependencies = workspaceInfo.dependencyStructure
        let allTargets = Array(resultDependencies.allTargets()).toDictionary(path: \.configIdentity)

        for (targetName, dependOnTargets) in config.dependencies {
            guard let target = allTargets[targetName] else {
                logger.error("Config: Cannot resolve \(targetName) to any known target")
                continue
            }
            for dependOnTargetName in dependOnTargets {
                guard let targetDependOn = allTargets[dependOnTargetName] else {
                    logger.error("Config: Cannot resolve \(dependOnTargetName) to any known target")
                    continue
                }

                let newDependency = DependencyGraph(dependsOn: [target: Set([targetDependOn])])

                resultDependencies = resultDependencies.merging(with: newDependency)
            }
        }

        for (targetName, filesToAdd) in config.targetsFiles {
            guard let target = allTargets[targetName] else {
                logger.error("Config: Cannot resolve \(targetName) to any known target")
                continue
            }

            for filePath in filesToAdd {
                let path = (basePath + filePath).absolute()

                guard path.exists else {
                    logger.error("Config: Path \(path) does not exist")
                    continue
                }

                if path.isDirectory {
                    folders[path] = target
                } else {
                    var filesForTarget = files[target] ?? Set<Path>()
                    filesForTarget.insert(path)
                    files[target] = filesForTarget
                }
            }
        }

        return WorkspaceInfo(files: files,
                             folders: folders,
                             dependencyStructure: resultDependencies,
                             candidateTestPlan: workspaceInfo.candidateTestPlan)
    }

    static func findPackages(in path: Path,
                             includeRootPackage: Bool,
                             exclude: [String]) throws -> [PackageTargetMetadata]
    {
        var allPackages = try Git(path: path).find(pattern: "/Package.swift")
        if includeRootPackage {
            allPackages.insert(path + "Package.swift")
        }

        allPackages = allPackages.filter { packagePath in
            exclude.first { oneExclude in
                packagePath.string.contains(oneExclude)
            } == nil
        }

        // SwiftPM6 locks build directory up when parsing multiple packages concurrently
        let isSwiftVersion6Plus = try isSwiftVersion6Plus()

        return Array(allPackages).concurrentMap { path in
            try? PackageTargetMetadata.parse(
                at: path.parent(),
                addingIgnoreLockOption: isSwiftVersion6Plus
            )
        }.compactMap { $0 }.reduce([PackageTargetMetadata]()) { partialResult, new in
            var result = partialResult
            result.append(contentsOf: new)
            return result
        }
    }

    static func parsePackages(in proposedPath: Path,
                              includeRootPackage: Bool,
                              exclude: [String]) throws -> (WorkspaceInfo, [PackageTargetMetadata])
    {
        var path = proposedPath
        if path.extension == "xcworkspace" || path.extension == "xcodeproj" {
            path = proposedPath.parent()
        }
        
        var dependsOn: [TargetIdentity: Set<TargetIdentity>] = [:]
        var folders: [Path: TargetIdentity] = [:]
        var files: [TargetIdentity: Set<Path>] = [:]
        let packages = try findPackages(in: path, includeRootPackage: includeRootPackage, exclude: exclude)

        for metadata in packages {
            for dependency in metadata.dependsOn {
                dependsOn.insert(metadata.targetIdentity(), dependOn: dependency)
            }

            for affectedByPath in metadata.affectedBy {
                guard affectedByPath.exists else {
                    logger.warning("Path \(affectedByPath) is mentioned from package at \(metadata.path) but does not exist")
                    continue
                }

                if affectedByPath.isDirectory {
                    folders[affectedByPath] = metadata.targetIdentity()
                } else {
                    var filesForTarget = files[metadata.targetIdentity()] ?? Set()
                    filesForTarget.insert(affectedByPath)
                    files[metadata.targetIdentity()] = filesForTarget
                }
            }
        }

        return (WorkspaceInfo(files: files,
                              folders: folders,
                              dependencyStructure: DependencyGraph(dependsOn: dependsOn),
                              candidateTestPlan: nil), packages)
    }

    static func parseProject(from project: XcodeProj,
                             path: Path,
                             packages: inout [PackageTargetMetadata],
                             allProjects: [(XcodeProj, Path)]) throws -> WorkspaceInfo
    {
        var dependsOn: [TargetIdentity: Set<TargetIdentity>] = [:]
        var files: [TargetIdentity: Set<Path>] = [:]
        var folders: [Path: TargetIdentity] = [:]
        var candidateTestPlans: [Path] = []

        var packagesByName: [String: PackageTargetMetadata] = packages.toDictionary(path: \.name)
        let targetsByName = project.pbxproj.nativeTargets.toDictionary(path: \.name)

        project.pbxproj.rootObject?.localPackages.forEach { localPackage in
            let absolutePath = path.parent() + localPackage.relativePath

            guard let newPackages = try? PackageTargetMetadata.parse(at: absolutePath) else {
                logger.warning("Cannot find local package at \(absolutePath)")
                return
            }
            for package in newPackages {
                packagesByName[package.name] = package
                packages.append(package)
            }
        }

        try project.pbxproj.nativeTargets.forEach { target in
            let targetIdentity = TargetIdentity.project(path: path, target: target)
            // Target dependencies
            for dependency in target.dependencies {
                guard let name = dependency.target?.name else {
                    logger.warning("Target without name: \(dependency)")
                    continue
                }

                if let dependencyTarget = targetsByName[name] {
                    dependsOn.insert(targetIdentity,
                                     dependOn: TargetIdentity.project(path: path, target: dependencyTarget))
                } else {
                    logger.warning("Unknown target: \(name)")
                    dependsOn.insert(targetIdentity,
                                     dependOn: TargetIdentity.project(path: path, targetName: name, testTarget: false))
                }
            }

            // Package dependencies
            for packageDependency in (target.packageProductDependencies ?? []) {
                let package = packageDependency.productName
                guard let packageMetadata = packagesByName[package] else {
                    logger.warning("Package \(package) not found")
                    continue
                }
                dependsOn.insert(targetIdentity,
                                 dependOn: packageMetadata.targetIdentity())
            }

            // Source Files
            var filesPaths = try Set(target.sourcesBuildPhase()?.files?.flatMap { file in
                file.paths(projectFolder: path.parent())
            } ?? [])

            // Resources
            filesPaths = try filesPaths.union(Set(target.resourcesBuildPhase()?.files?.flatMap { file in
                file.paths(projectFolder: path.parent())
            } ?? []))

            // Synchronized Groups Files
            filesPaths = filesPaths.union(
                Set(fileSystemSynchronizedGroupsFiles(target: target, projectFolder: path.parent()))
            )

            // Establish dependencies based on linked frameworks build phase
            try target.frameworksBuildPhase()?.files?.forEach { file in
                guard let path = file.file?.path else {
                    return
                }
                // Binaries may be referenced by absolute path (e.g. from a binary cache)
                let productName = Path(path).lastComponent

                for (proj, projPath) in allProjects {
                    for someTarget in proj.pbxproj.nativeTargets {
                        if someTarget.canProduce(productName) {
                            dependsOn.insert(targetIdentity,
                                             dependOn: TargetIdentity.project(path: projPath, target: someTarget))
                        }
                    }
                }
            }

            for path in filesPaths {
                if path.isDirectory {
                    folders[path] = targetIdentity
                }
            }
            files[targetIdentity] = filesPaths
        }

        // Find existing test plans
        project.sharedData?.schemes.forEach { scheme in
            scheme.testAction?.testPlans?.forEach { plan in
                let testPlanPath = path.parent() + plan.reference.replacingOccurrences(of: "container:", with: "")
                if !candidateTestPlans.contains(testPlanPath) {
                    candidateTestPlans.append(testPlanPath)
                }
            }
        }

        return WorkspaceInfo(files: files,
                             folders: folders,
                             dependencyStructure: DependencyGraph(dependsOn: dependsOn),
                             candidateTestPlans: candidateTestPlans.map { $0.string })
    }

    private static func isSwiftVersion6Plus() throws -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"Apple Swift version (\d+)"#) else {
            return false
        }

        // swift-driver prints its version to stderr: capture it instead of letting it leak to the terminal.
        let versionString = try Shell.execOrFail("swift --version 2>&1")
        let range = NSRange(versionString.startIndex..<versionString.endIndex, in: versionString)
        if let match = regex.firstMatch(in: versionString, options: [], range: range),
           let majorVersionRange = Range(match.range(at: 1), in: versionString),
           let majorVersion = Int(versionString[majorVersionRange]),
           majorVersion > 5
        {
            return true
        } else {
            return false
        }
    }

    /// Search all files specified in fileSystemSynchronizedGroups.
    /// Currently, file extensions are not considered at all, so all files in the folder are subject to the search.
    ///
    /// ref: https://github.com/tuist/XcodeGraph/pull/108
    /// The implementation of `XcodeGraph` only considers cases where the root is a folder.
    /// so customizations have also been added.
    private static func fileSystemSynchronizedGroupsFiles(
        target: PBXNativeTarget,
        projectFolder: Path
    ) -> [Path] {
        guard let fileSystemSynchronizedGroups = target.fileSystemSynchronizedGroups else { return [] }
        var paths: [Path] = []
        fileSystemSynchronizedGroups.forEach { group in
            let folderPath: Path?
            switch group.sourceTree {
            case .absolute, .sourceRoot, .group:
                folderPath = try? group.fullPath(sourceRoot: projectFolder)
            default:
                folderPath = group.path.map { Path($0) }
            }
            guard let folderPath else { return }

            let membershipExceptionPaths = (group.exceptions ?? [])
                .compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                .filter { $0.target.uuid == target.uuid }
                .flatMap { $0.membershipExceptions ?? [] }
                .map { folderPath + Path($0) }
            let recursiveChildrenFilePaths = ((try? folderPath.recursiveChildren()) ?? [])
                .filter { $0.isFile }

            paths.append(contentsOf: recursiveChildrenFilePaths.filter { filePath in
                !membershipExceptionPaths.contains { filePath.isDescendantOrSelf(of: $0) }
            })
        }
        return paths
    }
}

private extension Path {
    func isDescendantOrSelf(of path: Path) -> Bool {
        self == path || string.hasPrefix(path.string + Path.separator)
    }
}
