import XCTest
@testable import XitaAgent

/// 공용 모델 선택기의 묶음 규칙 (채팅 평면 목록 묶기 · 저장 값 · Aside 평면 묶음 · 추론 목록 하나)
final class ModelPickerTests: XCTestCase {
    func testFlatListGroupsByProviderInOrder() {
        let g = ModelGroup.grouped(["zai/glm-5.3", "claude-sub/opus", "zai/glm-5.2", "plain"])
        XCTAssertEqual(g.map(\.id), ["zai", "claude-sub", ""], "처음 나온 순서, provider 없는 값은 평면 묶음")
        XCTAssertEqual(g[0].models, ["glm-5.3", "glm-5.2"])
        XCTAssertEqual(g[0].value("glm-5.2"), "zai/glm-5.2")
        XCTAssertEqual(g[2].value("plain"), "plain", "평면 묶음 값은 모델 이름 그대로 (Aside)")
        XCTAssertTrue(ModelGroup.grouped([]).isEmpty)
    }

    func testOneEffortListAndChatAddsDefault() {
        XCTAssertEqual(ModelChoices.efforts, ["none", "low", "medium", "high", "xhigh", "max", "ultra"])
        XCTAssertEqual(ChatSession.efforts, ModelChoices.efforts + ["default"], "채팅은 공용 목록 + default")
    }
}
