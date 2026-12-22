import DependencyCalculator
import PathKit
@testable import SelectiveTestingCore
import Testing
import Workspace

@Suite
struct SelectiveTestingRemoteDependencyTests {
    @Test
    func filesBehindPathlessGroupResolveFromMainGroupPath() throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }

        let workspace = try WorkspaceInfo.parseWorkspace(at: fixture.workspacePath, exclude: [])

        let remoteLib = fixture.target("RemoteLib", in: "Derived/RemoteLib/RemoteLib.xcodeproj")
        #expect(workspace.files[remoteLib]?.contains(fixture.checkoutsPath + "RemoteLib/Sources/RemoteLib/RemoteLib.swift") == true)
        let app = fixture.target("App", in: "App/App.xcodeproj")
        #expect(workspace.files[app]?.contains(fixture.root + "App/Sources/App/App.swift") == true)
    }

    @Test
    func targetLinkingPrebuiltXCFrameworkDependsOnTargetBuildingIt() async throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }

        let tool = try SelectiveTestingTool(baseBranch: nil,
                                            basePath: fixture.workspacePath.string,
                                            testPlans: [],
                                            changedFiles: [(fixture.checkoutsPath + "RemoteLib/Sources/RemoteLib/RemoteLib.swift").string],
                                            dryRun: true)

        let result = try await tool.run()

        #expect(result == Set([
            fixture.target("RemoteLib", in: "Derived/RemoteLib/RemoteLib.xcodeproj"),
            fixture.target("App", in: "App/App.xcodeproj"),
            fixture.target("AppTests", in: "App/App.xcodeproj", testTarget: true)
        ]))
    }

    @Test
    func packageBumpInPackageResolvedAffectsTargetsBuiltFromItsCheckout() async throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }
        try fixture.writePackageResolved(pins: [
            .init(identity: "remote-lib", location: "https://example.com/org/RemoteLib.git", version: "1.1.0"),
            .init(identity: "other-lib", location: "https://example.com/org/OtherLib.git", version: "1.0.0")
        ])
        try fixture.commit()

        let tool = try SelectiveTestingTool(baseBranch: "main",
                                            basePath: fixture.workspacePath.string,
                                            testPlans: [],
                                            changedFiles: [],
                                            dryRun: true)

        let result = try await tool.run()

        #expect(result == Set([
            fixture.target("RemoteLib", in: "Derived/RemoteLib/RemoteLib.xcodeproj"),
            fixture.target("App", in: "App/App.xcodeproj"),
            fixture.target("AppTests", in: "App/App.xcodeproj", testTarget: true)
        ]))
    }

    @Test
    func appLinkingXCFrameworkNamedAfterItselfDoesNotDependOnItself() async throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }
        let projectPath = fixture.root + "Vendor/Vendor.xcodeproj"
        try (fixture.root + "Vendor/Sources/App/App.swift").parent().mkpath()
        try (fixture.root + "Vendor/Sources/App/App.swift").write("struct App {}\n")
        try RemoteDependencyFixture.writeProject(at: projectPath,
                                                 mainGroupPath: nil,
                                                 targets: [
                                                     .init(name: "App", productType: .application, sources: ["Sources/App/App.swift"],
                                                           linkedFrameworks: ["/vendor/App.xcframework"]),
                                                     .init(name: "AppTests", productType: .unitTestBundle, sources: [],
                                                           dependencies: ["App"])
                                                 ])

        let tool = try SelectiveTestingTool(baseBranch: nil,
                                            basePath: projectPath.string,
                                            testPlans: [],
                                            changedFiles: [(fixture.root + "Vendor/Sources/App/App.swift").string],
                                            dryRun: true)

        let result = try await tool.run()

        #expect(result == Set([
            fixture.target("App", in: "Vendor/Vendor.xcodeproj"),
            fixture.target("AppTests", in: "Vendor/Vendor.xcodeproj", testTarget: true)
        ]))
    }

    @Test
    func packageBumpCommittedOnBranchIsNotHiddenByLocalChanges() async throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }
        try fixture.writePackageResolved(pins: [
            .init(identity: "remote-lib", location: "https://example.com/org/RemoteLib.git", version: "1.1.0"),
            .init(identity: "other-lib", location: "https://example.com/org/OtherLib.git", version: "1.0.0")
        ])
        try fixture.commit()
        try fixture.writePackageResolved(pins: [
            .init(identity: "remote-lib", location: "https://example.com/org/RemoteLib.git", version: "1.0.0"),
            .init(identity: "other-lib", location: "https://example.com/org/OtherLib.git", version: "1.0.0")
        ])

        let tool = try SelectiveTestingTool(baseBranch: "main",
                                            basePath: fixture.workspacePath.string,
                                            testPlans: [],
                                            changedFiles: [],
                                            dryRun: true)

        let result = try await tool.run()

        #expect(result == Set([
            fixture.target("RemoteLib", in: "Derived/RemoteLib/RemoteLib.xcodeproj"),
            fixture.target("App", in: "App/App.xcodeproj"),
            fixture.target("AppTests", in: "App/App.xcodeproj", testTarget: true)
        ]))
    }

    @Test
    func packageResolvedWithoutBaseRevisionAffectsTargetsOfAllCheckouts() async throws {
        let fixture = try RemoteDependencyFixture()
        defer { fixture.tearDown() }

        let tool = try SelectiveTestingTool(baseBranch: nil,
                                            basePath: fixture.workspacePath.string,
                                            testPlans: [],
                                            changedFiles: [fixture.packageResolvedPath.string],
                                            dryRun: true)

        let result = try await tool.run()

        #expect(result == Set([
            fixture.target("RemoteLib", in: "Derived/RemoteLib/RemoteLib.xcodeproj"),
            fixture.target("App", in: "App/App.xcodeproj"),
            fixture.target("AppTests", in: "App/App.xcodeproj", testTarget: true),
            fixture.target("OtherLib", in: "Derived/OtherLib/OtherLib.xcodeproj"),
            fixture.target("Other", in: "App/App.xcodeproj"),
            fixture.target("OtherTests", in: "App/App.xcodeproj", testTarget: true)
        ]))
    }
}
