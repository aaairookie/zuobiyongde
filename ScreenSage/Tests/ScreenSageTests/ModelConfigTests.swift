import XCTest
@testable import ScreenSage

final class ModelConfigTests: XCTestCase {
    func testProviderEncoding() throws {
        let claude = Provider.claude
        let data = try JSONEncoder().encode(claude)
        let decoded = try JSONDecoder().decode(Provider.self, from: data)
        XCTAssertEqual(decoded, .claude)
    }

    func testModelConfigCodable() throws {
        let config = ModelConfig(
            id: "test-1",
            name: "Claude Sonnet",
            provider: .claude,
            modelName: "claude-sonnet-4-6",
            baseURL: nil
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ModelConfig.self, from: data)
        XCTAssertEqual(decoded.id, "test-1")
        XCTAssertEqual(decoded.provider, .claude)
        XCTAssertEqual(decoded.modelName, "claude-sonnet-4-6")
    }

    func testPresetPromptDefaultValues() {
        let presets = PresetPrompt.defaults
        XCTAssertEqual(presets.count, 3)
        XCTAssertEqual(presets[0].name, "解答模式")
        XCTAssertTrue(presets[0].prompt.contains("解题过程"))
        XCTAssertEqual(presets[1].name, "提示模式")
        XCTAssertTrue(presets[1].prompt.contains("不要直接给答案"))
        XCTAssertEqual(presets[2].name, "答案模式")
        XCTAssertTrue(presets[2].prompt.contains("不需要解题过程"))
    }
}
