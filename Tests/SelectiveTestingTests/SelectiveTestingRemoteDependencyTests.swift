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
}
