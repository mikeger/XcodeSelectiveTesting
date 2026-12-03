//
//  Created by Mike Gerasymenko <mike@gera.cx>
//

@preconcurrency import ArgumentParser
import SelectiveTestingCore
import Logging

@main
struct SelectiveTesting: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Configure test plan to run only tests relevant for the changeset")

    @Argument(help: "Project, workspace or package path", completion: .file(extensions: ["xcworkspace", "xcodeproj"]))
    var basePath: String?

    @Option(name: [.customShort("c"), .long], parsing: .upToNextOption, help: "List of changed files")
    var changedFiles: [String] = []
    
    @Option(name: .long, help: "Name of the base branch")
    var baseBranch: String?

    @Option(name: .long, parsing: .upToNextOption, help: "Test plan(s) to modify. Can be specified multiple times.")
    var testPlan: [String] = []

    @Flag(name: .long, help: "Output in JSON format")
    var JSON: Bool = false

    @Flag(help: "Render dependency graph in the browser using Mermaid")
    var dependencyGraph: Bool = false

    @Flag(help: "Output dependency graph in Dot (Graphviz) format")
    var dot: Bool = false

    @Flag(help: "Turbo mode: run directly affected tests only")
    var turbo: Bool = false
    
    @Flag(help: "Dry run: do not modify the test plans")
    var dryRun: Bool = false
    
    @Flag(help: "Produce verbose output")
    var verbose: Bool = false

    @Flag(help: "Only log errors. The result (affected targets, JSON or Dot output) is still printed")
    var quiet: Bool = false

    func validate() throws {
        if verbose && quiet {
            throw ValidationError("--verbose and --quiet cannot be used together")
        }
    }

    mutating func run() async throws {
        if quiet {
            // Must run before any logger is created: loggers are global lazy constants.
            LoggingSystem.bootstrap { label in
                var handler = StreamLogHandler.standardError(label: label)
                handler.logLevel = .error
                return handler
            }
        }

        let tool = try SelectiveTestingTool(baseBranch: baseBranch,
                                            basePath: basePath,
                                            testPlans: testPlan,
                                            changedFiles: changedFiles,
                                            printJSON: JSON,
                                            renderDependencyGraph: dependencyGraph,
                                            dot: dot,
                                            turbo: turbo,
                                            dryRun: dryRun,
                                            verbose: verbose,
                                            quiet: quiet)
        let _ = try await tool.run()
    }
}
