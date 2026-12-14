import SwiftUI
import AppKit
import XitaCoreBridge

// 옛 macOS 앱의 장면 조각. 앱 진입점(@main)은 Xita 타깃이 갖는다.

/* 메뉴바 콘텐츠 — 보고함 요약 + 3초 캡처 + 앱 열기
 * 변경 전 정책: '내가 결정할 일 N건'(needsYouCount)과 위임 대기·제안·충돌을 각 3개까지 보였다.
 * 변경 후 정책: '보고함' — 결정할 것·확인할 보고 숫자(사이드바 '보고함' 배지와 같은 수)와 결정할 제안을
 *   각 3개까지 보인다. 승인·검토 줄은 뺐다(플래너 인박스, 2026-11-20). 보고함은 30초마다 다시 읽는 현황 읽기에 함께 실린다.
 * 변경 이유: '내가 결정할 일'이 보고함으로 옮겨 가 숫자를 맞춘다 (소유자 2026-11-13).
 * 영향 범위: 메뉴바 창 표시만. 메모 담기·앱 열기는 그대로. */
public struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: AppModel
    @State private var memo = ""
    @State private var saved = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let cards = (model.desk?.decide ?? []).compactMap(\.card)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("보고함").font(.headline)
                Spacer()
                Text("결정 \(model.deskDecideCount) · 보고 \(model.desk?.counts.reports ?? 0)")
                    .font(.callout.monospaced().bold())
                    .foregroundStyle(model.deskBadge > 0 ? Color.orange : Color.secondary)
            }
            if cards.isEmpty {
                Text("결정할 것 없음 — 괜찮습니다").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(cards.prefix(3)) { c in
                Label(c.title ?? "", systemImage: XUI.adviceIcon(c.kind))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Divider()
            TextField("메모 한 줄 — Enter 로 담기", text: $memo)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let t = memo.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    do {
                        try model.capture(title: t, content: "")
                        memo = ""
                        saved = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { saved = false }
                    } catch {
                        model.lastError = "메모를 담지 못했습니다 — \(error)"
                    }
                }
            if saved { Text("메모함에 담았습니다").font(.caption2).foregroundStyle(.green) }
            if let err = model.lastError {
                Text(err).font(.caption2).foregroundStyle(.red).lineLimit(2)
            }

            Divider()
            Button("XITA 열기") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
        }
        .padding(12)
        .frame(width: 280)
        .onAppear {
            try? model.refresh()
            model.loadDesk()
        }
    }
}
