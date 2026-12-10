//
//  Created by Mike Gerasymenko <mike@gera.cx>
//

import Foundation
import PathKit
import SelectiveTestShell

public struct Git {
    let path: Path

    public init(path: Path) {
        self.path = path
    }

    public func repoRoot() throws -> Path {
        let gitPath = try Shell.execOrFail("(cd \(path.string.shellQuoted) && git rev-parse --show-toplevel)").trimmingCharacters(in: .newlines)

        return Path(gitPath).absolute()
    }

    public func find(pattern: String) throws -> Set<Path> {
        let gitRoot = try repoRoot()

        let result = try Shell.exec("(cd \(gitRoot.string.shellQuoted) && git ls-files | grep \(pattern.shellQuoted))").0.trimmingCharacters(in: .newlines)

        guard !result.isEmpty else {
            return Set()
        }

        return Set(result.components(separatedBy: .newlines).map { gitRoot + $0 })
    }

    /// Contents of the file at `path` in `revision`, or `nil` when the file does not exist there
    public func contents(of path: Path, at revision: String) throws -> String? {
        let object = "\(revision):./\(path.lastComponent)".shellQuoted
        let directory = path.parent().string.shellQuoted

        guard try Shell.exec("(cd \(directory) && git cat-file -e \(object) 2>/dev/null)").1 == 0 else {
            return nil
        }

        return try Shell.execOrFail("(cd \(directory) && git show \(object))")
    }
}
