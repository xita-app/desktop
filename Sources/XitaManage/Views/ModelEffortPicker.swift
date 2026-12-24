import SwiftUI
import XitaAgent
import XitaCoreBridge

/* 공용 모델 선택기의 관리 화면 연결부 (변경, 2026-12-24)
 * 변경 전 정책: 이 파일에 마케팅 탭 전용 모델·추론 선택기가 있었다.
 * 변경 후 정책: 선택기 본체는 채팅도 같이 쓰도록 XitaAgent(`ModelPicker.swift`)로 옮겼다. 여기에는 데몬 provider 목록
 *   (`/v1/providers`, xita connect 로 연결한 것)을 선택기의 묶음으로 바꾸는 연결부만 둔다.
 * 변경 이유: 모든 모델 선택 화면이 같은 선택기를 쓰게 (소유자 요청 2026-12-24).
 * 영향 범위: 관리 화면의 모델 선택 화면들. 저장 값·API 는 그대로. */
extension ProviderList {
    /// 선택기에 넣을 묶음 (모델이 있는 provider 만, 키 없음 표시)
    var modelGroups: [ModelGroup] {
        providers.compactMap { p in
            let models = p.models ?? []
            return models.isEmpty ? nil : ModelGroup(id: p.id, models: models, missingKey: p.key == "missing")
        }
    }
}

extension ModelEffortPicker {
    /// 데몬 provider 목록으로 바로 만든다 (아직 못 읽었으면 빈 목록)
    init(
        model: Binding<String>, effort: Binding<String>, providers: ProviderList?, efforts: [String] = ModelChoices.efforts,
        modelDefault: String = "기본 모델", effortDefault: String = "기본"
    ) {
        self.init(
            model: model, effort: effort, groups: providers?.modelGroups ?? [], efforts: efforts,
            modelDefault: modelDefault, effortDefault: effortDefault)
    }
}
