//
//  Created by Mike Gerasymenko <mike@gera.cx>
//

import Foundation
import PathKit
import Testing
@testable import xcode_selective_test

@Suite
struct QuietFlagTests {
    // MARK: - Argument validation

    @Test
    func quietAndVerboseAreMutuallyExclusive() {
        do {
            _ = try SelectiveTesting.parseAsRoot(["--quiet", "--verbose"])
            Issue.record("Expected --quiet --verbose to be rejected")
        } catch {
            #expect(SelectiveTesting.message(for: error) == "--verbose and --quiet cannot be used together")
        }
    }

    @Test
    func quietParses() throws {
        let command = try #require(try SelectiveTesting.parseAsRoot(["--quiet"]) as? SelectiveTesting)
        #expect(command.quiet)
        #expect(!command.verbose)
    }

    // MARK: - Output of the built tool
    // The tool configures logging once per process, so these tests run the binary.

    @Test
    func quietJSONWritesNothingToStderr() throws {
        let testTool = try IntegrationTestTool()
        defer { try? testTool.tearDown() }
        try testTool.changeFile(at: testTool.projectPath + "ExmapleTargetLibrary/ExampleTargetLibrary.swift")

        let output = try runTool(in: testTool.projectPath, arguments: ["--quiet", "--json"])

        #expect(output.status == 0)
        #expect(output.stderr == "")
        let json = try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [[String: Any]]
        let names = Set(json?.compactMap { $0["name"] as? String } ?? [])
        #expect(names.contains("ExmapleTargetLibrary"))
    }

    @Test
    func quietStillPrintsAffectedTargets() throws {
        let testTool = try IntegrationTestTool()
        defer { try? testTool.tearDown() }
        try testTool.changeFile(at: testTool.projectPath + "ExmapleTargetLibrary/ExampleTargetLibrary.swift")

        let output = try runTool(in: testTool.projectPath, arguments: ["--quiet"])

        #expect(output.status == 0)
        #expect(output.stderr.contains("ExmapleTargetLibrary"))
        #expect(!output.stderr.contains("Finding changeset"))
        #expect(!output.stderr.contains("swift-driver version"))
        #expect(output.stderr.split(separator: "\n").allSatisfy { $0.contains(" info ") })
    }

    @Test
    func defaultModeStillLogsInfo() throws {
        let testTool = try IntegrationTestTool()
        defer { try? testTool.tearDown() }
        try testTool.changeFile(at: testTool.projectPath + "ExmapleTargetLibrary/ExampleTargetLibrary.swift")

        let output = try runTool(in: testTool.projectPath, arguments: [])

        #expect(output.status == 0)
        #expect(output.stderr.contains("Finding changeset"))
        #expect(output.stderr.contains("ExmapleTargetLibrary"))
    }

    // MARK: - Helpers

    private struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func runTool(in projectPath: Path, arguments: [String]) throws -> Output {
        let process = Process()
        process.executableURL = try toolURL()
        process.arguments = [(projectPath + "ExampleProject.xcodeproj").string,
                             "--base-branch", "main",
                             "--dry-run"] + arguments
        process.currentDirectoryURL = projectPath.url

        // Files rather than pipes, so a full pipe cannot block the tool.
        let stdoutPath = Path.temporary + "stdout-\(UUID().uuidString)"
        let stderrPath = Path.temporary + "stderr-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: stdoutPath.string, contents: nil)
        FileManager.default.createFile(atPath: stderrPath.string, contents: nil)
        defer {
            try? stdoutPath.delete()
            try? stderrPath.delete()
        }
        process.standardOutput = try FileHandle(forWritingTo: stdoutPath.url)
        process.standardError = try FileHandle(forWritingTo: stderrPath.url)

        try process.run()
        process.waitUntilExit()

        return Output(status: process.terminationStatus,
                      stdout: try stdoutPath.read(),
                      stderr: try stderrPath.read())
    }

    /// The tool is built next to the test bundle, because this test target depends on it.
    private func toolURL() throws -> URL {
        let candidates = ([Bundle.module] + Bundle.allBundles).map {
            $0.bundleURL.deletingLastPathComponent().appendingPathComponent("xcode-selective-test")
        }
        return try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) },
                            "xcode-selective-test binary not found next to the test bundle")
    }
}
