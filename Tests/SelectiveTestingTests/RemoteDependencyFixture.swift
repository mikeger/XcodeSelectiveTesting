import Foundation
import PathKit
import SelectiveTestShell
import Workspace
import XcodeProj

/// A workspace laid out the way Tuist integrates remote Swift packages:
/// package sources are checked out into the git-ignored `Dependencies/.build/checkouts`,
/// every package gets a generated project in `Derived/` whose main group points into its checkout,
/// and the app project links the packages as prebuilt `.xcframework`s.
struct RemoteDependencyFixture {
    struct Pin {
        let identity: String
        let location: String
        let version: String
    }

    let root: Path

    var workspacePath: Path { root + "App.xcworkspace" }
    var packageResolvedPath: Path { root + "Dependencies/Package.resolved" }
    var checkoutsPath: Path { root + "Dependencies/.build/checkouts" }

    init() throws {
        root = Path.temporary.absolute() + "RemoteDependencyProject-\(UUID().uuidString)"
        try root.mkpath()

        try write(".build/\n", to: root + ".gitignore")
        try writePackageResolved(pins: [
            Pin(identity: "remote-lib", location: "https://example.com/org/RemoteLib.git", version: "1.0.0"),
            Pin(identity: "other-lib", location: "https://example.com/org/OtherLib.git", version: "1.0.0")
        ])

        try write("public struct RemoteLib {}\n", to: checkoutsPath + "RemoteLib/Sources/RemoteLib/RemoteLib.swift")
        try write("public struct OtherLib {}\n", to: checkoutsPath + "OtherLib/Sources/OtherLib/OtherLib.swift")

        try Self.writeProject(at: root + "Derived/RemoteLib/RemoteLib.xcodeproj",
                              mainGroupPath: "../../Dependencies/.build/checkouts/RemoteLib",
                              targets: [.init(name: "RemoteLib", productType: .framework, sources: ["Sources/RemoteLib/RemoteLib.swift"])])
        try Self.writeProject(at: root + "Derived/OtherLib/OtherLib.xcodeproj",
                              mainGroupPath: "../../Dependencies/.build/checkouts/OtherLib",
                              targets: [.init(name: "OtherLib", productType: .framework, sources: ["Sources/OtherLib/OtherLib.swift"])])

        try write("import RemoteLib\n", to: root + "App/Sources/App/App.swift")
        try write("import App\n", to: root + "App/Tests/AppTests/AppTests.swift")
        try write("import OtherLib\n", to: root + "App/Sources/Other/Other.swift")
        try write("import Other\n", to: root + "App/Tests/OtherTests/OtherTests.swift")
        try Self.writeProject(at: root + "App/App.xcodeproj",
                              mainGroupPath: nil,
                              targets: [
                                  .init(name: "App", productType: .framework, sources: ["Sources/App/App.swift"],
                                        linkedFrameworks: ["/cache/binaries/0123/RemoteLib.xcframework"]),
                                  .init(name: "AppTests", productType: .unitTestBundle, sources: ["Tests/AppTests/AppTests.swift"],
                                        dependencies: ["App"]),
                                  .init(name: "Other", productType: .framework, sources: ["Sources/Other/Other.swift"],
                                        linkedFrameworks: ["/cache/binaries/4567/OtherLib.xcframework"]),
                                  .init(name: "OtherTests", productType: .unitTestBundle, sources: ["Tests/OtherTests/OtherTests.swift"],
                                        dependencies: ["Other"])
                              ])

        let workspaceData = XCWorkspaceData(children: [
            .file(XCWorkspaceDataFileRef(location: .group("App/App.xcodeproj"))),
            .file(XCWorkspaceDataFileRef(location: .group("Derived/RemoteLib/RemoteLib.xcodeproj"))),
            .file(XCWorkspaceDataFileRef(location: .group("Derived/OtherLib/OtherLib.xcodeproj")))
        ])
        try XCWorkspace(data: workspaceData).write(path: workspacePath)

        try git("init")
        try git("config commit.gpgsign false")
        try git("checkout -b main")
        try git("add .")
        try git("commit -m \"Base\"")
        try git("checkout -b feature")
    }

    func tearDown() {
        try? root.delete()
    }

    func target(_ name: String, in project: String, testTarget: Bool = false) -> TargetIdentity {
        TargetIdentity.project(path: root + project, targetName: name, testTarget: testTarget)
    }

    func writePackageResolved(pins: [Pin]) throws {
        let pinsJSON = pins.map { pin in
            """
                {
                  "identity" : "\(pin.identity)",
                  "kind" : "remoteSourceControl",
                  "location" : "\(pin.location)",
                  "state" : {
                    "revision" : "\(String(repeating: pin.version.replacingOccurrences(of: ".", with: ""), count: 10))",
                    "version" : "\(pin.version)"
                  }
                }
            """
        }
        try write("""
        {
          "pins" : [
        \(pinsJSON.joined(separator: ",\n"))
          ],
          "version" : 2
        }

        """, to: packageResolvedPath)
    }

    func commit() throws {
        try git("add .")
        try git("commit -m \"Change\"")
    }

    private func write(_ contents: String, to path: Path) throws {
        try path.parent().mkpath()
        try path.write(contents)
    }

    private func git(_ command: String) throws {
        try Shell.execOrFail("(cd \(root.string.shellQuoted) && git \(command))")
    }
}

private extension RemoteDependencyFixture {
    struct TargetSpec {
        let name: String
        let productType: PBXProductType
        let sources: [String]
        var linkedFrameworks: [String] = []
        var dependencies: [String] = []
    }

    /// Writes a project whose files sit in a group chain with a path-less (virtual) group in the middle,
    /// as Tuist generates them: main group (`mainGroupPath`) → "Project" (no path) → "Sources" → ... → file.
    static func writeProject(at path: Path, mainGroupPath: String?, targets: [TargetSpec]) throws {
        let pbxproj = PBXProj()

        func configurationList() -> XCConfigurationList {
            let configuration = XCBuildConfiguration(name: "Debug")
            pbxproj.add(object: configuration)
            let list = XCConfigurationList(buildConfigurations: [configuration], defaultConfigurationName: "Debug")
            pbxproj.add(object: list)
            return list
        }

        let virtualGroup = PBXGroup(sourceTree: .group, name: "Project")
        pbxproj.add(object: virtualGroup)
        let mainGroup = PBXGroup(children: [virtualGroup], sourceTree: .group, path: mainGroupPath)
        pbxproj.add(object: mainGroup)

        func group(for components: [String], in parent: PBXGroup) -> PBXGroup {
            guard let first = components.first else { return parent }
            let existing = parent.children.first { ($0 as? PBXGroup)?.path == first } as? PBXGroup
            let child = existing ?? {
                let newGroup = PBXGroup(sourceTree: .group, path: first)
                pbxproj.add(object: newGroup)
                parent.children.append(newGroup)
                return newGroup
            }()
            return group(for: Array(components.dropFirst()), in: child)
        }

        var nativeTargets: [String: PBXNativeTarget] = [:]

        for spec in targets {
            let sourceFiles = spec.sources.map { source -> PBXBuildFile in
                let components = source.components(separatedBy: "/")
                let fileReference = PBXFileReference(sourceTree: .group, lastKnownFileType: "sourcecode.swift", path: components.last)
                pbxproj.add(object: fileReference)
                group(for: Array(components.dropLast()), in: virtualGroup).children.append(fileReference)
                let buildFile = PBXBuildFile(file: fileReference)
                pbxproj.add(object: buildFile)
                return buildFile
            }
            let sourcesPhase = PBXSourcesBuildPhase(files: sourceFiles)
            pbxproj.add(object: sourcesPhase)

            let frameworkFiles = spec.linkedFrameworks.map { frameworkPath -> PBXBuildFile in
                let fileReference = PBXFileReference(sourceTree: .absolute,
                                                     name: Path(frameworkPath).lastComponent,
                                                     lastKnownFileType: "wrapper.xcframework",
                                                     path: frameworkPath)
                pbxproj.add(object: fileReference)
                mainGroup.children.append(fileReference)
                let buildFile = PBXBuildFile(file: fileReference)
                pbxproj.add(object: buildFile)
                return buildFile
            }
            let frameworksPhase = PBXFrameworksBuildPhase(files: frameworkFiles)
            pbxproj.add(object: frameworksPhase)

            let nativeTarget = PBXNativeTarget(name: spec.name,
                                               buildConfigurationList: configurationList(),
                                               buildPhases: [sourcesPhase, frameworksPhase],
                                               productName: spec.name,
                                               productType: spec.productType)
            pbxproj.add(object: nativeTarget)

            for dependencyName in spec.dependencies {
                guard let dependencyTarget = nativeTargets[dependencyName] else { continue }
                let dependency = PBXTargetDependency(name: dependencyName, target: dependencyTarget)
                pbxproj.add(object: dependency)
                nativeTarget.dependencies.append(dependency)
            }

            nativeTargets[spec.name] = nativeTarget
        }

        let project = PBXProject(name: path.lastComponentWithoutExtension,
                                 buildConfigurationList: configurationList(),
                                 compatibilityVersion: "Xcode 14.0",
                                 preferredProjectObjectVersion: nil,
                                 minimizedProjectReferenceProxies: nil,
                                 mainGroup: mainGroup,
                                 targets: targets.compactMap { nativeTargets[$0.name] })
        pbxproj.add(object: project)
        pbxproj.rootObject = project

        try path.parent().mkpath()
        try XcodeProj(workspace: XCWorkspace(), pbxproj: pbxproj).write(path: path)
    }
}
