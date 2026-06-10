import XCTest
@testable import ScreenSage

final class OCREngineTests: XCTestCase {
    func testRecognizeTextWithNoImage() async throws {
        do {
            _ = try await OCREngine.recognize(filePath: "/nonexistent/path.png")
            XCTFail("Expected error for nonexistent file")
        } catch {
            // Expected
        }
    }

    func testEmptyResultForBlankImage() async throws {
        let size = CGSize(width: 1, height: 1)
        let image = NSImage(size: size)
        do {
            _ = try await OCREngine.recognize(nsImage: image)
            XCTFail("Expected error for image without CGImage")
        } catch {
            XCTAssertTrue(error is OCRError)
        }
    }
}
