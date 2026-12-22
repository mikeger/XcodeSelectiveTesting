@testable import DependencyCalculator
import Testing

@Suite
struct PackageResolvedTests {
    @Test
    func changedPinsAcrossFormatVersions() throws {
        let version1 = """
        {
          "object" : {
            "pins" : [
              { "package" : "Alamofire", "repositoryURL" : "https://github.com/Alamofire/Alamofire.git",
                "state" : { "branch" : null, "revision" : "aaa", "version" : "5.9.0" } },
              { "package" : "Kingfisher", "repositoryURL" : "https://github.com/onevcat/Kingfisher",
                "state" : { "branch" : null, "revision" : "bbb", "version" : "7.0.0" } }
            ]
          },
          "version" : 1
        }
        """
        let version3 = """
        {
          "originHash" : "123",
          "pins" : [
            { "identity" : "alamofire", "kind" : "remoteSourceControl", "location" : "https://github.com/Alamofire/Alamofire.git",
              "state" : { "revision" : "ccc", "version" : "5.10.0" } },
            { "identity" : "kingfisher", "kind" : "remoteSourceControl", "location" : "https://github.com/onevcat/Kingfisher",
              "state" : { "revision" : "bbb", "version" : "7.0.0" } }
          ],
          "version" : 3
        }
        """

        let changed = try PackageResolved(contents: version3).changedPins(since: PackageResolved(contents: version1))

        #expect(changed.map(\.identity) == ["alamofire"])
        #expect(changed.map(\.checkoutName) == ["Alamofire"])
    }

    @Test
    func checkoutNameKeepsDotsOfRepositoryName() throws {
        let resolved = try PackageResolved(contents: """
        {
          "object" : {
            "pins" : [
              { "package" : "Foo", "repositoryURL" : "https://example.com/org/Foo.swift",
                "state" : { "branch" : null, "revision" : "aaa", "version" : "1.0.0" } },
              { "package" : "Bar", "repositoryURL" : "https://example.com/org/Bar.swift.git",
                "state" : { "branch" : null, "revision" : "bbb", "version" : "1.0.0" } }
            ]
          },
          "version" : 1
        }
        """)

        #expect(resolved.pins["foo.swift"]?.checkoutName == "Foo.swift")
        #expect(resolved.pins["bar.swift"]?.checkoutName == "Bar.swift")
    }
}
