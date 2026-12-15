import XCTest
@testable import StorageCleaner

final class DockerSizeTests: XCTestCase {
    func testParsesDockerHumanSizes() {
        XCTAssertEqual(DockerCLI.bytes("0B"), 0)
        XCTAssertEqual(DockerCLI.bytes("512kB"), 512_000)
        XCTAssertEqual(DockerCLI.bytes("1.5GB"), 1_500_000_000)
        XCTAssertEqual(DockerCLI.bytes("2.3GB (45%)"), 2_300_000_000)
        XCTAssertEqual(DockerCLI.bytes("12.3kB (virtual 1.2GB)"), 12_300)
        XCTAssertEqual(DockerCLI.bytes("1MiB"), 1_048_576)
        XCTAssertEqual(DockerCLI.bytes(NSNumber(value: 42)), 42)
        XCTAssertNil(DockerCLI.bytes("N/A"))
        XCTAssertNil(DockerCLI.bytes(""))
    }

    func testParsesJSONLines() {
        let rows = DockerCLI.jsonLines("{\"Type\":\"Images\",\"Size\":\"1GB\"}\n\n{\"Type\":\"Build Cache\"}\nnot json\n")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(DockerCLI.string(rows[1]["Type"]), "Build Cache")
    }
}

final class CatalogTests: XCTestCase {
    private func describe(_ name: String, _ kind: CategoryKind) -> ItemInfo {
        Catalog.describe(URL(fileURLWithPath: "/tmp/\(name)"), kind: kind)
    }

    func testDerivedDataStripsHash() {
        XCTAssertEqual(describe("MyApp-abcdefghijklmnopqrstuvwxyzab", .derivedData).name, "MyApp")
        XCTAssertEqual(describe("My-App-abcdefghijklmnopqrstuvwxyzab", .derivedData).name, "My-App")
        XCTAssertEqual(describe("ModuleCache.noindex", .derivedData).name, "ModuleCache.noindex")
    }

    func testKnownDeveloperCaches() {
        XCTAssertEqual(describe("ms-playwright", .caches).impact, .high)
        XCTAssertEqual(describe("Homebrew", .caches).name, "Homebrew downloads")
        XCTAssertEqual(describe("JetBrains", .caches).impact, .medium)
        XCTAssertEqual(describe("huggingface", .toolCache).impact, .medium)
        XCTAssertEqual(describe("DiagnosticReports", .logs).impact, .medium)
        XCTAssertEqual(describe("2024-05-01", .archives).impact, .high)
    }

    func testResolvesInstalledAppBundleID() {
        let info = describe("com.apple.Safari", .caches)
        XCTAssertEqual(info.name, "Safari")
        XCTAssertEqual(info.bundleID, "com.apple.Safari")
    }

    func testUnknownBundleIDIsOrphan() {
        let info = describe("com.example.gone.app", .caches)
        XCTAssertEqual(info.impact, .low)
        XCTAssertTrue(info.note.contains("isn't installed"))
    }
}
