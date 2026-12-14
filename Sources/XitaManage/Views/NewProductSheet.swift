import SwiftUI
import AppKit
import XitaCoreBridge

/* 새 제품 시트
 * 변경 전 정책: 이름 + "무엇을 성취하나(goal)/세상은 어떻게 달라지나(direction)" + 출시 기준 템플릿(MOBILE_SAAS/WEB_SAAS
 *   영문 코드) 세그먼트. 종류·저장소는 만든 뒤에도 화면에서 넣을 곳이 없었다.
 * 변경 후 정책: 이름 · 종류(Android·iOS·macOS·웹…) · 저장소 폴더(선택, 고르면 종류·패키지명을 데몬이 추정) ·
 *   목표 한 줄(선택) · "출시 준비 체크 목록 만들기"(종류가 앱이면 모바일, 웹·서버면 웹 템플릿을 자동으로 고른다).
 * 변경 이유: 프로젝트 유형 관리와 스토어·수익 자동 수집의 시작점 (사용자 요청). 영문 템플릿 코드를 화면에서 뺀다.
 * 영향 범위: 새 product 문서의 app_type·repo_path·current_goal 필드, 체크 목록(readiness) 생성 여부. */
struct NewProductSheet: View {
    @EnvironmentObject private var model: AppModel
    @Binding var prefill: String
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var appType = ""
    @State private var repo = ""
    @State private var goal = ""
    @State private var checklist = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("새 제품").font(.title3.weight(.semibold))
                .padding(.horizontal, 24).padding(.top, 20)
            Form {
                TextField("이름", text: $name)
                    .onAppear { name = prefill; prefill = "" }
                Picker("종류", selection: $appType) {
                    Text("저장소에서 추정").tag("")
                    ForEach(XUI.appTypes, id: \.self) { t in
                        Label(XUI.appTypeLabel(t), systemImage: XUI.appTypeIcon(t)).tag(t)
                    }
                }
                HStack {
                    TextField("저장소 폴더", text: $repo, prompt: Text("선택 — 버전·미배포 변경을 여기서 읽습니다"))
                    Button("고르기…", action: pickFolder)
                }
                TextField("목표", text: $goal, prompt: Text("선택 — 이 제품으로 무엇을 이루나"))
                Toggle("출시 준비 체크 목록 만들기", isOn: $checklist)
            }
            .formStyle(.grouped)
            HStack {
                if let err = model.lastError { Text(err).font(.caption).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("만들기", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).count < 2)
            }
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(width: 480)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url {
            repo = url.path
            if name.trimmingCharacters(in: .whitespaces).isEmpty { name = url.lastPathComponent }
        }
    }

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard n.count >= 2 else { return }
        let template = !checklist ? nil : (["WEB", "SERVER"].contains(appType) ? "WEB_SAAS" : "MOBILE_SAAS")
        do {
            try model.createProduct(name: n, productType: template)
            let extra: [AppModel.KV] = [
                AppModel.KV("app_type", appType),
                AppModel.KV("repo_path", repo.trimmingCharacters(in: .whitespaces)),
                AppModel.KV("current_goal", goal.trimmingCharacters(in: .whitespaces)),
            ].filter { !$0.value.isEmpty }
            if !extra.isEmpty { try model.updateProduct(id: slug(n), fields: extra) }
            model.loadPortfolio()
            dismiss()
        } catch {
            model.lastError = "제품을 만들지 못했습니다 — 같은 이름의 제품이 이미 있을 수 있습니다"
        }
    }
}
