import SwiftUI

/* 공용 모델·추론 선택기 (새, 2026-12-24)
 * 변경 전 정책: 모델·추론 고르기를 화면마다 따로 만들었다. 데스크탑만 9곳(보고함 분석 모델·설정의 분석·기본·섹션별·Aside·
 *   새 기획·진행 중 기획·할 일 실행·채팅 입력창)이 각자 메뉴를 그렸고, 추론 목록도 네 군데에 따로 적혀 내용이 달랐다.
 * 변경 후 정책: 이 파일의 조각만 쓴다.
 *   - `ModelGroup`: provider 하나의 모델 묶음. 값은 `provider/model`. id 가 빈 묶음은 값이 모델 이름 그대로인 평면 목록(Aside).
 *   - `ModelMenu`: 추천 줄·기본 줄·지금 값(목록 밖이어도 보임)·provider 별 하위 메뉴(키 없음 표시)·직접 입력. 고른 항목에 체크.
 *   - `EffortMenu`: 기본 줄 + 추론 목록. 목록은 `ModelChoices.efforts` 하나(데몬이 목록을 주는 화면은 그 목록).
 *   - `ModelEffortPicker`: 두 메뉴를 '모델'·'추론' 이름과 함께 한 줄로.
 *   표시 모양(글자·아이콘)은 부르는 쪽이 label 로 정하고, 고르는 동작은 Binding 의 set 이 맡는다(저장·명령 전송 등).
 * 변경 이유: 같은 선택기를 화면마다 복사하지 않고 한 곳에서 고치게 (소유자 요청 2026-12-24).
 * 영향 범위: 모델·추론을 고르는 데스크탑 모든 화면의 메뉴 모양. 각 화면이 저장하는 값·API 는 그대로다. */

/// provider 하나의 모델 묶음
public struct ModelGroup: Identifiable, Equatable, Sendable {
    /// provider id. 빈 값이면 하위 메뉴 없이 펼치고 값은 모델 이름 그대로
    public var id: String
    public var models: [String]
    /// 키가 필요한데 없다
    public var missingKey: Bool

    public init(id: String, models: [String], missingKey: Bool = false) {
        self.id = id
        self.models = models
        self.missingKey = missingKey
    }

    /// 이 묶음에서 모델 하나를 고를 때 저장하는 값
    public func value(_ model: String) -> String { id.isEmpty ? model : "\(id)/\(model)" }

    /// 평면 `provider/model` 목록(채팅 세션이 주는 것)을 provider 별로 묶는다. 처음 나온 순서를 지킨다
    public static func grouped(_ flat: [String]) -> [ModelGroup] {
        var out: [ModelGroup] = []
        for v in flat {
            guard let slash = v.firstIndex(of: "/") else {
                if let i = out.firstIndex(where: { $0.id.isEmpty }) { out[i].models.append(v) } else { out.append(ModelGroup(id: "", models: [v])) }
                continue
            }
            let p = String(v[..<slash]), m = String(v[v.index(after: slash)...])
            if let i = out.firstIndex(where: { $0.id == p }) { out[i].models.append(m) } else { out.append(ModelGroup(id: p, models: [m])) }
        }
        return out
    }
}

public enum ModelChoices {
    /// 고를 수 있는 추론 (기본 줄은 따로 붙인다)
    public static let efforts = ["none", "low", "medium", "high", "xhigh", "max", "ultra"]
}

/// 모델 고르기 메뉴. `selection` 빈 값 = 기본
public struct ModelMenu<Content: View>: View {
    @Binding private var selection: String
    private let groups: [ModelGroup]
    private let defaultLabel: String?
    private let recommended: String?
    private let onCustom: (() -> Void)?
    private let content: (String) -> Content

    /// - defaultLabel: 기본 줄 글자. nil 이면 기본 줄이 없다 (반드시 모델 하나를 고르는 곳)
    /// - recommended: 맨 위 추천 줄의 값
    /// - onCustom: 있으면 맨 아래 '직접 입력…'
    public init(
        selection: Binding<String>, groups: [ModelGroup], defaultLabel: String? = "기본 모델", recommended: String? = nil,
        onCustom: (() -> Void)? = nil, @ViewBuilder label: @escaping (String) -> Content
    ) {
        _selection = selection
        self.groups = groups.filter { !$0.models.isEmpty }
        self.defaultLabel = defaultLabel
        self.recommended = recommended
        self.onCustom = onCustom
        self.content = label
    }

    private var known: Bool {
        groups.contains { g in g.models.contains { g.value($0) == selection } }
    }

    public var body: some View {
        Menu {
            if let recommended, !recommended.isEmpty {
                row("추천: \(recommended)", value: recommended)
                Divider()
            }
            if let defaultLabel {
                row(defaultLabel, value: "")
                Divider()
            }
            // 목록에 없는 지금 값(직접 입력한 값·연결이 끊긴 모델)도 보이게
            if !selection.isEmpty, !known, selection != recommended {
                row(selection, value: selection)
                Divider()
            }
            ForEach(groups) { g in
                if g.id.isEmpty {
                    ForEach(g.models, id: \.self) { m in row(m, value: g.value(m)) }
                } else {
                    Menu(g.missingKey ? "\(g.id) (키 없음)" : g.id) {
                        ForEach(g.models, id: \.self) { m in row(m, value: g.value(m)) }
                    }
                }
            }
            if groups.isEmpty, defaultLabel == nil {
                Text("고를 모델이 없습니다 — 설정에서 provider 를 연결하세요")
            }
            if let onCustom {
                Divider()
                Button("직접 입력…") { onCustom() }
            }
        } label: {
            content(selection)
        }
    }

    @ViewBuilder private func row(_ text: String, value: String) -> some View {
        Button { selection = value } label: {
            if selection == value { Label(text, systemImage: "checkmark") } else { Text(text) }
        }
    }
}

public extension ModelMenu where Content == Text {
    /// 글자만 보이는 기본 모양: 고른 값, 비었으면 기본 줄 글자
    init(
        selection: Binding<String>, groups: [ModelGroup], defaultLabel: String? = "기본 모델", recommended: String? = nil,
        onCustom: (() -> Void)? = nil
    ) {
        let empty = defaultLabel ?? "모델 없음"
        self.init(selection: selection, groups: groups, defaultLabel: defaultLabel, recommended: recommended, onCustom: onCustom) {
            Text($0.isEmpty ? empty : $0)
        }
    }
}

/// 추론 고르기 메뉴. `selection` 빈 값 = 기본
public struct EffortMenu<Content: View>: View {
    @Binding private var selection: String
    private let efforts: [String]
    private let defaultLabel: String?
    private let content: (String) -> Content

    /// - defaultLabel: 기본 줄 글자. nil 이면 기본 줄이 없다 (목록 안에 `default` 같은 값이 있는 곳)
    public init(
        selection: Binding<String>, efforts: [String] = ModelChoices.efforts, defaultLabel: String? = "기본",
        @ViewBuilder label: @escaping (String) -> Content
    ) {
        _selection = selection
        self.efforts = efforts
        self.defaultLabel = defaultLabel
        self.content = label
    }

    public var body: some View {
        Menu {
            if let defaultLabel {
                row(defaultLabel, value: "")
                Divider()
            }
            ForEach(efforts, id: \.self) { e in row(e, value: e) }
        } label: {
            content(selection)
        }
    }

    @ViewBuilder private func row(_ text: String, value: String) -> some View {
        Button { selection = value } label: {
            if selection == value { Label(text, systemImage: "checkmark") } else { Text(text) }
        }
    }
}

public extension EffortMenu where Content == Text {
    init(selection: Binding<String>, efforts: [String] = ModelChoices.efforts, defaultLabel: String? = "기본") {
        let empty = defaultLabel ?? ""
        self.init(selection: selection, efforts: efforts, defaultLabel: defaultLabel) { Text($0.isEmpty ? empty : $0) }
    }
}

/// '모델 ▾  추론 ▾' 한 줄 (값 두 개, 빈 값 = 기본)
public struct ModelEffortPicker: View {
    @Binding private var model: String
    @Binding private var effort: String
    private let groups: [ModelGroup]
    private let efforts: [String]
    private let modelDefault: String
    private let effortDefault: String

    public init(
        model: Binding<String>, effort: Binding<String>, groups: [ModelGroup], efforts: [String] = ModelChoices.efforts,
        modelDefault: String = "기본 모델", effortDefault: String = "기본"
    ) {
        _model = model
        _effort = effort
        self.groups = groups
        self.efforts = efforts
        self.modelDefault = modelDefault
        self.effortDefault = effortDefault
    }

    public var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Text("모델").foregroundStyle(.secondary)
                ModelMenu(selection: $model, groups: groups, defaultLabel: modelDefault) { Text($0.isEmpty ? modelDefault : $0).lineLimit(1) }
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text("추론").foregroundStyle(.secondary)
                EffortMenu(selection: $effort, efforts: efforts, defaultLabel: effortDefault)
                    .fixedSize()
            }
        }
        .font(.callout)
        // 기억해 둔 값이 목록에서 사라졌으면 기본으로 돌린다 (데몬이 거절하기 전에)
        .onChange(of: groups) { _, list in
            guard !model.isEmpty, !list.isEmpty else { return }
            if !list.contains(where: { g in g.models.contains { g.value($0) == model } }) { model = "" }
        }
        .onAppear { if !effort.isEmpty, !efforts.contains(effort) { effort = "" } }
    }
}
