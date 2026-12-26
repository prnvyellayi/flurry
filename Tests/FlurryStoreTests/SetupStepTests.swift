import XCTest
@testable import FlurryStore

final class SetupStepTests: XCTestCase {
    func testTheSetupStepIsKeptAndForgotten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-setup-step-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(url: folder.appendingPathComponent("flurry.sqlite"))
        XCTAssertNil(try store.setupStep())
        try store.setSetupStep(3)
        XCTAssertEqual(try store.setupStep(), 3)
        try store.setSetupStep(4)
        XCTAssertEqual(try store.setupStep(), 4)
        try store.setSetupStep(nil)
        XCTAssertNil(try store.setupStep())
        try store.setSetupStep(nil)
        XCTAssertNil(try store.setupStep(), "forgetting twice is fine")
    }
}
