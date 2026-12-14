import XCTest
@testable import XitaManage
import XitaCoreBridge

@MainActor
final class AppModelTests: DaemonCase {

    func testBootstrapAndRefresh() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        XCTAssertTrue(model.items.contains { $0.type == "products" && $0.name == "Novel" })
        XCTAssertTrue(model.items.contains { $0.type == "changes" && $0.id == "ai-recommendation" })
        XCTAssertGreaterThan(model.workspaceRevision, 0)
    }

    func testStageTransitionValid() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        try model.setStage(itemId: change.id, targetType: "changes", status: "BUILD")
        let updated = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        XCTAssertEqual(updated.status, "BUILD")
    }

    func testInvalidTransitionIsRejected() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        XCTAssertEqual(change.status, "IDEA")
        XCTAssertFalse(model.validTransitions(from: "IDEA").contains("SHIPPED"))
        try model.setStage(itemId: change.id, targetType: "changes", status: "SHIPPED")
        let after = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        XCTAssertEqual(after.status, "IDEA", "잘못된 전이는 거부되어야 함")
        XCTAssertNotNil(model.lastError)
    }

    func testChangeLinksSelectedProduct_notHardcoded() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createProduct(name: "CarBook", version: "v2.3.1", description: "차량 예약")
        try model.createChange(productId: "carbook", title: "Reservation Renewal", intent: "예약 갱신", goal: "갱신 플로우")
        let c = try XCTUnwrap(model.items.first { $0.id == "reservation-renewal" })
        XCTAssertEqual(c.product, "carbook", "novel 고정이면 실패")
        XCTAssertEqual(model.changes(for: "carbook").count, 1)
        XCTAssertEqual(model.changes(for: "novel").count, 1)
    }

    /// 회귀(2026-09 감사 Critical 3): 제품이 달라도 같은 제목이면 id 충돌로 덮어써/충돌나던 결함.
    /// 이제 unique-suffix 로 두 제품에 같은 제목의 할 일이 공존한다.
    func testSameTitleAcrossProductsGetsUniqueIds() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createProduct(name: "CarBook")
        let id1 = try model.createChange(productId: "novel", title: "Payment Migration")
        let id2 = try model.createChange(productId: "carbook", title: "Payment Migration")
        XCTAssertNotEqual(id1, id2, "같은 제목이라도 제품이 다르면 id 가 겹치면 안 된다")
        XCTAssertEqual(model.changes(for: "novel").filter { $0.name == "Payment Migration" }.count, 1)
        XCTAssertEqual(model.changes(for: "carbook").filter { $0.name == "Payment Migration" }.count, 1)
    }

    /// 회귀(2026-09 감사 Critical 1): capabilities(for:) 가 active 만 돌려
    /// 준비/실험/중단 레인이 영원히 비고, 탭 사이클 시 항목이 사라지던 결함.
    func testCapabilitiesReturnsAllStatusesForLanes() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addCapability(productId: "novel", name: "Billing")
        let id = "novel-billing"
        XCTAssertEqual(model.capabilities(for: "novel").count, 1)
        // active → shipped 로 사이클해도 목록에서 사라지지 않아야 한다
        try model.cycleCapability(productId: "novel", name: "Billing")
        XCTAssertEqual(model.capabilities(for: "novel").count, 1, "상태 변경 후에도 되는 것 목록에 남는다")
        XCTAssertEqual(model.item("capabilities", id)?.status, "shipped")
    }

    func testProductEditAndDelete() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.updateProduct(id: "novel", fields: [.init("version", "v1.5.0"), .init("direction", "구독 강화")])
        let doc = try XCTUnwrap(model.doc(type: "product", id: "novel"))
        XCTAssertEqual(doc.fields["version"], "v1.5.0")
        XCTAssertEqual(doc.fields["direction"], "구독 강화")
        try model.deleteProduct(id: "novel")
        XCTAssertNil(model.item("products", "novel"))
    }

    func testAgentLineUsesWorkCommandForXita() {
        XCTAssertEqual(AppModel.agentLine(cmd: "xita", changeId: "fix-login", instruction: ""), "xita chat '/work fix-login'")
        XCTAssertEqual(AppModel.agentLine(cmd: "xita", changeId: "fix-login", instruction: "이슈 #12 먼저"),
                       "xita chat '/work fix-login 이슈 #12 먼저'", "추가 지침은 /work 뒤에 붙는다")
        XCTAssertEqual(AppModel.agentLine(cmd: "xita", changeId: "a", instruction: "  여러   칸  "),
                       "xita chat '/work a 여러 칸'", "지침의 줄바꿈·연속 칸은 한 칸으로")
        XCTAssertEqual(AppModel.agentLine(cmd: "/opt/homebrew/bin/xita --mode ask", changeId: "a", instruction: ""),
                       "/opt/homebrew/bin/xita --mode ask chat '/work a'")
        XCTAssertEqual(AppModel.agentLine(cmd: "xita --mode ask", changeId: "a", instruction: "",
                                          choice: .init(provider: "zai", model: "glm-5.3", effort: "high")),
                       "xita --mode ask chat -p 'zai' -m 'glm-5.3' -e 'high' '/work a'")
        let other = AppModel.agentLine(cmd: "claude", changeId: "a", instruction: "it's urgent")
        XCTAssertTrue(other.hasPrefix("claude '"))
        XCTAssertTrue(other.contains(".xita/a-handoff.md"))
        XCTAssertTrue(other.contains("it'\\''s urgent"), "작은따옴표는 셸에서 안전하게")
    }

    func testNavHistoryBackAndForward() {
        var h = NavHistory()
        h.moved(from: .home, to: .tasks)
        h.moved(from: .tasks, to: .revenue)
        XCTAssertTrue(h.canGoBack)
        XCTAssertEqual(h.back(from: .revenue), .tasks)
        h.moved(from: .revenue, to: .tasks) // 뒤로 간 결과의 선택 변화는 기록하지 않는다
        XCTAssertEqual(h.back(from: .tasks), .home)
        h.moved(from: .tasks, to: .home)
        XCTAssertFalse(h.canGoBack)
        XCTAssertEqual(h.forward(from: .home), .tasks)
        h.moved(from: .home, to: .tasks)
        h.moved(from: .tasks, to: .settings)
        XCTAssertFalse(h.canGoForward, "새로 이동하면 앞으로 기록은 지운다")
    }

    func testCompleteDeleteRemovesDocsAndGuardsFolders() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createProduct(name: "Other", productType: "MOBILE_SAAS")
        try model.createMilestone(productId: "novel", name: "Beta", targetDate: nil)
        try model.createRelease(productId: "novel", name: "1.0")
        XCTAssertGreaterThan(model.items.filter { $0.product == "novel" && $0.type != "products" }.count, 2)

        // 저장소 없음 · 폴더 없음 · 홈 폴더 · 다른 제품과 겹침
        XCTAssertEqual(model.repoRemoval(for: "novel"), .none)
        try model.updateProduct(id: "novel", fields: [.init("repo_path", "/nonexistent/xita/repo")])
        XCTAssertEqual(model.repoRemoval(for: "novel"), .missing("/nonexistent/xita/repo"))
        try model.updateProduct(id: "novel", fields: [.init("repo_path", "~")])
        guard case .refused = model.repoRemoval(for: "novel") else { return XCTFail("홈 폴더는 지우면 안 된다") }
        let shared = URL(fileURLWithPath: dir).appendingPathComponent("repos/app").path
        try FileManager.default.createDirectory(atPath: shared + "/sub", withIntermediateDirectories: true)
        try model.updateProduct(id: "novel", fields: [.init("repo_path", shared)])
        try model.updateProduct(id: "other", fields: [.init("repo_path", shared + "/sub")])
        guard case .refused = model.repoRemoval(for: "novel") else { return XCTFail("다른 제품 저장소를 품은 폴더는 지우면 안 된다") }

        // 폴더가 없어도 문서는 지운다
        try model.updateProduct(id: "novel", fields: [.init("repo_path", "/nonexistent/xita/repo")])
        XCTAssertNil(try model.deleteProductCompletely(id: "novel"))
        XCTAssertNil(model.item("products", "novel"))
        XCTAssertTrue(model.items.filter { $0.product == "novel" }.isEmpty, "제품 문서가 남으면 안 된다")
        XCTAssertNotNil(model.item("products", "other"), "다른 제품은 그대로")
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared))
    }

    func testBodyEditingPersists() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.saveBody(type: "change", id: "ai-recommendation", body: "# 목표\n cold start 해결")
        let doc = try XCTUnwrap(model.doc(type: "change", id: "ai-recommendation"))
        XCTAssertTrue(doc.body.contains("cold start"))
    }

    func testWorkbenchPromoteToChange() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.capture(title: "갱신 UX 리서치", content: "마찰 조사")
        let w = try XCTUnwrap(model.items.first { $0.type == "workbench" })
        try model.promoteWorkbench(id: w.id, toProductChange: "novel", title: "Renewal UX")
        let c = try XCTUnwrap(model.items.first { $0.id == "renewal-ux" })
        XCTAssertEqual(c.product, "novel")
        let promoted = try XCTUnwrap(model.items.first { $0.id == w.id })
        XCTAssertEqual(promoted.status, "promoted")
    }

    func testHandoffAndGit() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        let md = try model.handoff(product: change.product, change: change.id)
        XCTAssertTrue(md.contains("# Agent Handoff"))
        XCTAssertTrue(md.contains("Novel"))
        // 이 저장소 자체 (Tests/XitaManageTests/AppModelTests.swift → 저장소 루트)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = model.gitInfo(dir: repo.path)
        XCTAssertEqual(info?.isRepo, true)
        XCTAssertFalse(info?.branch?.isEmpty ?? true, "브랜치 이름")
    }

    func testCapabilitiesAndReadinessFlow() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addCapability(productId: "novel", name: "Payment Recovery")
        XCTAssertEqual(model.capabilities(for: "novel").map(\.name), ["Payment Recovery"])

        let created = try model.applyShipTemplate(productId: "novel", type: "MOBILE_SAAS")
        XCTAssertEqual(created, 7)
        XCTAssertEqual(try model.applyShipTemplate(productId: "novel", type: "MOBILE_SAAS"), 0, "멱등")
        var sum = try XCTUnwrap(model.readinessSummary(productId: "novel"))
        XCTAssertEqual(sum.overall, 0)
        // cycle PENDING → IN_PROGRESS
        try model.cycleReadinessItem(productId: "novel", kind: "TECH", item: "Backup")
        sum = try XCTUnwrap(model.readinessSummary(productId: "novel"))
        XCTAssertGreaterThan(sum.overall, 0, "IN_PROGRESS 30/32 ≈ 1%")
        // cycle → DONE (30 → 100)
        try model.cycleReadinessItem(productId: "novel", kind: "TECH", item: "Backup")
        sum = try XCTUnwrap(model.readinessSummary(productId: "novel"))
        XCTAssertGreaterThanOrEqual(sum.overall, 3, "DONE 100/32 ≈ 3%")
    }

    func testProposalResolveViaCore() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        _ = try model.applyMulti(
            target: "proposal", targetId: "ai-recommendation-db-change", baseRevision: 0, kind: "create",
            fields: [.init("product", "novel"), .init("name", "테이블 추가 제안"), .init("status", "pending"), .init("kind", "ARCHITECTURE"), .init("severity", "HIGH"), .init("proposal", "payment_recovery_attempts 테이블 추가"), .init("reason", "idempotency 추적")]
        )
        XCTAssertEqual(model.pendingProposals.count, 1)
        try model.resolveProposal(id: "ai-recommendation-db-change", status: "approved")
        XCTAssertEqual(model.pendingProposals.count, 0)
    }

    func testDispatchWritesHandoffFile() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        let dest = dir + "/worktree"
        try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
        let file = try model.dispatchChange(change: change, destPath: dest, instruction: "스펙 먼저 읽어라", branch: nil, startAgent: false)
        let content = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(content.contains("# Agent Handoff"))
        XCTAssertTrue(content.contains("## Instruction"))
        XCTAssertTrue(content.contains("스펙 먼저 읽어라"))
    }

    /// 승인은 REVIEW·SHIP_READY 에서만 된다 (xita-core approve gate, a73569e)
    private func moveToReview(_ model: AppModel, _ id: String) throws {
        for st in ["PLAN", "BUILD", "REVIEW"] {
            try model.setStage(itemId: id, targetType: "changes", status: st)
        }
        XCTAssertEqual(model.items.first { $0.id == id }?.status, "REVIEW")
    }

    func testMacApproveEndToEnd() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addCapability(productId: "novel", name: "Billing")
        try model.attachCapability(changeId: "ai-recommendation", capabilityId: "novel-billing", action: "DEPRECATE")
        // review 생성 (서버 importAgentResult 와 동일 필자세)
        _ = try model.applyMulti(
            target: "review", targetId: "ai-recommendation-r1", baseRevision: 0, kind: "create",
            fields: [
                .init("change", "ai-recommendation"), .init("name", "구현 리뷰"),
                .init("status", "ready_for_review"),
                .init("delivered", "[\"API\",\"UI\"]"),
                .init("not_delivered", "[\"Cold Start\"]"),
                .init("tests", "[\"43/43\"]"),
            ]
        )
        try moveToReview(model, "ai-recommendation")
        try model.approveChange(id: "ai-recommendation")
        let cap = try XCTUnwrap(model.items.first { $0.id == "novel-billing" })
        XCTAssertEqual(cap.status, "deprecated", "§51: DEPRECATE 적용")
        let ch = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        XCTAssertEqual(ch.status, "SHIPPED")
        let rv = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation-r1" })
        XCTAssertEqual(rv.status, "approved")
    }

    func testReleaseLifecycleAndVersionSync() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createRelease(productId: "novel", name: "v1.5", notes: "추천+구독")
        let rel = try XCTUnwrap(model.releases(for: "novel").first)
        XCTAssertEqual(rel.status, "PLANNED")
        try model.addChangeToRelease(releaseId: rel.id, changeId: "ai-recommendation")
        XCTAssertEqual(model.releaseChangeIds(rel.id), ["ai-recommendation"])
        var rr = model.releaseReadiness(rel.id, productId: "novel")
        XCTAssertEqual(rr.total, 1)
        XCTAssertEqual(rr.shipped, 0)
        XCTAssertFalse(rr.ready)
        // §51 승인 후
        try moveToReview(model, "ai-recommendation")
        try model.approveChange(id: "ai-recommendation")
        rr = model.releaseReadiness(rel.id, productId: "novel")
        XCTAssertEqual(rr.shipped, 1)
        XCTAssertTrue(rr.ready, "차단 없음 시 출시 가능")
        // RELEASED → 버전 동기 (§9)
        try model.setReleaseStatus(id: rel.id, status: "RELEASED")
        XCTAssertEqual(model.profile("novel")["version"], "v1.5")
        XCTAssertEqual(model.profile("novel")["current_release_id"], rel.id)
        XCTAssertEqual(model.nextRelease("novel"), nil, "미출시 릴리즈 없음")
    }

    func testNextReleaseTracksPlanAndClosest() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createRelease(productId: "novel", name: "v1.5")
        XCTAssertEqual(model.nextRelease("novel")?.name, "v1.5")
        XCTAssertEqual(model.health("novel").nextRelease, "v1.5")
        try model.setReleaseStatus(id: "novel-v1-5", status: "RELEASED")
        XCTAssertNil(model.nextRelease("novel"))
        // Closest to Ship 소스 데이터 확인
        try model.setStage(itemId: "ai-recommendation", targetType: "changes", status: "BUILD")
        XCTAssertTrue(model.items.contains { $0.type == "changes" && ["SHIP_READY", "REVIEW", "BUILD"].contains($0.status) })
    }

    func testProfileOperationsAndHealth() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.updateProfile(id: "novel", fields: [
            .init("production_status", "PRODUCTION"),
            .init("platforms", "iOS;Android;Web"),
            .init("deployments", "prod|web|https://novel.app;prod|ios|AppStore"),
            .init("repo", "https://github.com/x/novel"),
        ])
        let h = model.health("novel")
        XCTAssertEqual(h.productionStatus, "PRODUCTION")
        XCTAssertEqual(h.operations, "healthy", "배포처 기록 → 운영 healthy")
        XCTAssertEqual(h.distribution, "warning", "PRODUCTION 인데 릴리즈 없음 → 주의")
    }

    func testRoadmapPriorityOrdering() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createChange(productId: "novel", title: "Low prio", intent: nil, goal: nil)
        try model.createChange(productId: "novel", title: "Critical prio")
        try model.setPriority(changeId: "critical-prio", priority: "critical")
        let plan = model.roadmap("novel")
        XCTAssertEqual(plan.first?.id, "critical-prio", "critical 이 먼저")
    }

    func testDecisionSupersedeChain() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addDecision(productId: "novel", title: "Paddle 사용", decision: "Paddle", reason: "수수료")
        try model.addDecision(productId: "novel", title: "Stripe로 전환", decision: "Stripe", reason: "국내 카드")
        let oldD = try XCTUnwrap(model.decisions(for: "novel").first { $0.id == "novel-d-paddle" })
        let newD = try XCTUnwrap(model.decisions(for: "novel").first { $0.id == "novel-d-stripe" })
        try model.supersedeDecision(oldId: oldD.id, newId: newD.id)
        XCTAssertEqual(model.decisions(for: "novel").first { $0.id == oldD.id }?.status, "SUPERSEDED")
        XCTAssertEqual(model.docFields(type: "decision", id: newD.id)["supersedes"], oldD.id)
    }

    func testDispatchRecordsAndDrift() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        let dest = dir + "/wt2"
        try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
        _ = try model.dispatchChange(change: change, destPath: dest, instruction: "read spec", branch: nil, startAgent: false)
        XCTAssertEqual(model.items.filter { $0.type == "dispatches" }.count, 1, "§67 Dispatches 이력")
        // drift: dispatched 1 < current 2
        _ = try model.applyMulti(
            target: "artifact", targetId: "spec-a", baseRevision: 0, kind: "create",
            fields: [.init("product", "novel"), .init("name", "스펙"), .init("current_revision", "2"), .init("last_dispatched_revision", "1")]
        )
        let rows = model.drifts()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.severity, "MEDIUM")
    }

    func testSettingsRoundTripAndAgentCmd() throws {
        let model = AppModel(workspaceDir: dir)
        try model.ensureWorkspace()
        model.saveSettings(.init(agentCmd: "echo hi", defaultDest: "/tmp/x"))
        let loaded = model.loadSettings()
        XCTAssertEqual(loaded.agentCmd, "echo hi")
        XCTAssertEqual(loaded.defaultDest, "/tmp/x")
        // env 우선: 이 테스트 프로세스에 XITA_AGENT_CMD 가 없으면 settings 값이 effective
        if ProcessInfo.processInfo.environment["XITA_AGENT_CMD"] == nil {
            XCTAssertEqual(model.effectiveAgentCmd(), "echo hi")
        }
    }

    func testCreateProductWithTemplateAppliesDoS() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createProduct(name: "CarBook", productType: "WEB_SAAS")
        // 템플릿 자동 적용 → readiness 그룹 5개 + overall 0
        let sum = try XCTUnwrap(model.readinessSummary(productId: "carbook"))
        XCTAssertEqual(sum.overall, 0)
        let groups = model.items.filter { $0.type == "readiness" && $0.product == "carbook" }
        XCTAssertEqual(groups.count, 5)
    }

    func testShipTemplatePreviewFromCore() {
        let mobile = XitaBridge.shipTemplatePreview(type: "MOBILE_SAAS")
        let web = XitaBridge.shipTemplatePreview(type: "WEB_SAAS")
        XCTAssertEqual(mobile.count, 7)
        XCTAssertEqual(web.count, 5)
        XCTAssertTrue(mobile.contains { $0.kind == "STORE" && $0.items.contains("Play Store") })
    }

    func testMilestonesWeightedProgressAndFocus() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createMilestone(productId: "novel", name: "Beta 1", targetDate: "2030-01-01")
        var ms = model.milestones(for: "novel")
        XCTAssertEqual(ms.count, 1)
        XCTAssertTrue(ms[0].isFocus, "미완료 첫 마일스톤 = focus")
        XCTAssertFalse(ms[0].isOverdue)
        XCTAssertEqual(ms[0].progress, 0)

        // ai-recommendation(BUILD 0.5) 할당 → 50%
        try model.setStage(itemId: "ai-recommendation", targetType: "changes", status: "BUILD")
        try model.setMilestone(changeId: "ai-recommendation", milestoneId: ms[0].milestoneId)
        ms = model.milestones(for: "novel")
        XCTAssertEqual(ms[0].progress, 50, "가중 진행률")
        XCTAssertEqual(ms[0].changes.count, 1)

        // 새 IDEA change(0.1) 추가 → (0.5+0.1)/2 = 30%
        try model.createChange(productId: "novel", title: "Second Thing")
        try model.setMilestone(changeId: "second-thing", milestoneId: ms[0].milestoneId)
        ms = model.milestones(for: "novel")
        XCTAssertEqual(ms[0].progress, 30)
        XCTAssertEqual(model.unassignedChanges("novel").count, 0)

        // done → focus 해제 + 상태 침
        try model.setMilestoneStatus(id: ms[0].milestoneId, status: "done")
        ms = model.milestones(for: "novel")
        XCTAssertFalse(ms[0].isFocus)
        XCTAssertEqual(ms[0].status, "done")
    }

    func testOverdueMilestone() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createMilestone(productId: "novel", name: "Past due", targetDate: "2020-01-01")
        let ms = model.milestones(for: "novel")
        XCTAssertTrue(ms[0].isOverdue)
    }

    func testLocalAskAndSummary() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addDecision(productId: "novel", title: "Paddle 채택", decision: "Paddle", reason: "글로벌 세금")
        let r1 = model.askLocal("왜 Paddle을 사용하고 있지?")
        XCTAssertEqual(r1.intent, "decision")
        XCTAssertTrue(r1.answer.contains("Paddle"), r1.answer)
        XCTAssertTrue(r1.sources.contains { $0.kind == "decision" }, "§87 근거")
        let r2 = model.askLocal("현재 운영중인 제품 버전은?")
        XCTAssertEqual(r2.intent, "version")
        XCTAssertTrue(r2.answer.contains("Novel"), r2.answer)
        XCTAssertTrue(model.summaryText().contains("최근"))
    }

    func testConflictRecordedAndResolved() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        // stale(base 0, canonical 1) + status(semantic) → CONFLICT
        _ = try model.applyMulti(target: "change", targetId: "ai-recommendation", baseRevision: 0, kind: "update_status", fields: [.init("status", "SHIPPED")])
        XCTAssertEqual(model.conflicts.count, 1)
        let c = try XCTUnwrap(model.conflicts.first)
        XCTAssertEqual(c.targetId, "ai-recommendation")
        // keep canonical → 기록 정리
        try model.resolveConflictKeepCanonical(targetId: c.targetId)
        XCTAssertEqual(model.conflicts.count, 0)
        // status 는 CONFLICT 로 미변경 (canonical IDEA-1step 후 REVIEW? bootstrap 후 BUILD? — 어쨌든 SHIPPED 아님)
        let after = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        XCTAssertNotEqual(after.status, "SHIPPED")
    }

    // ---- 용어 계층 QA (2026-08-30 감사: "옵션 값이 원시값으로 노출") ----

    func testTerminologyCoversAllUserVisibleEnums() {
        // 화면에 나갈 수 있는 원시 enum 전수 — termStatus/termKind가 같은 값을 반환하면 노출 사고
        let statusSamples = ["IDEA","PLAN","BUILD","REVIEW","SHIP_READY","SHIPPED","PAUSED","CANCELLED",
                             "DISPATCHED","WORKING","AWAITING_INPUT","RESULT_READY","MERGED","FAILED",
                             "PLANNED","PREPARING","READY","SUBMITTED","RELEASED","ROLLED_BACK",
                             "CAPTURED","PROMOTED","ARCHIVED","PENDING","APPROVED","REJECTED",
                             "OPEN","VALIDATED","OUTDATED","PRODUCTION","BETA","ACTIVE","DONE"]
        for s2 in statusSamples {
            XCTAssertNotEqual(XUI.termStatus(s2), s2, "termStatus 매핑 안 됨: \(s2)")
        }
        let kindSamples = ["OBSERVATION","INTERVIEW","SECONDARY","DERIVED","RETRO","OPPORTUNITY","ASSUMPTION",
                           "DIRECTION","SHIP_BLOCKER","AGENT_WAITING","SYNC_CONFLICT","CONTEXT_DRIFT"]
        for k in kindSamples {
            XCTAssertNotEqual(XUI.termKind(k), k, "termKind 매핑 안 됨: \(k)")
        }
    }

    func testMilestoneDescShownInPlanLane() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createMilestone(productId: "novel", name: "베타 게이트", targetDate: "2026-12-01", desc: "첫 외부 사용자에게 열기")
        let m = model.milestones(for: "novel").first(where: { $0.name == "베타 게이트" })
        XCTAssertNotNil(m)
        XCTAssertEqual(m?.desc, "첫 외부 사용자에게 열기", "마일스톤의 정체가 설명으로 담겨야 한다")
    }

    func testUserVisibleStringsHaveNoDevJargon() throws {
        // 제도화(2026-08-30 오너 감사): 화면 라벨에 사양번호 § 와 파일경로 .xita 노출 금지(주석은 허용)
        // 2026-09: ContentView 분해 후 — 화면 소스 전체(Sources/XitaApp/**.swift)를 스캔 대상으로
        let srcRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/XitaManage")
        let files = try FileManager.default.subpathsOfDirectory(atPath: srcRoot.path).filter { $0.hasSuffix(".swift") }
        var sources: [String] = []
        for f in files {
            sources.append(try String(contentsOfFile: srcRoot.appendingPathComponent(f).path, encoding: .utf8))
        }
        let src = sources.joined(separator: "\n")
        let markers = ["XCard(", "Text(", "Label(", "Section("]
        var checked = 0
        for raw in src.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.hasPrefix("*") { continue }
            guard markers.contains(where: { line.hasPrefix($0) || line.contains(" " + $0) }),
                  let open = line.range(of: "(" + String.fromCharCode(34)),
                  let close = line.range(of: String.fromCharCode(34) + ")", range: open.upperBound..<line.endIndex)
            else { continue }
            let label = String(line[open.upperBound..<close.lowerBound])
            checked += 1
            XCTAssertFalse(label.contains("§"), "라벨에 사양번호: \(line.prefix(80))")
            XCTAssertFalse(label.contains(".xita"), "라벨에 파일경로: \(line.prefix(80))")
        }
        XCTAssertGreaterThan(checked, 30, "스캔 대상 이상함 \(checked)")
    }

    // ---- Research wave1/2 반영: insight / scorecard / dispatch 런 루프 ----

    func testInsightCreateAndCycle() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.addInsight(productId: "novel", title: "3일차 이탈 집중", kind: "observation", content: "온보딩 미완성 62% 이탈")
        let ins = model.insights(for: "novel")
        XCTAssertEqual(ins.count, 1)
        XCTAssertEqual(ins[0].status, "OPEN")
        XCTAssertEqual(model.docFields(type: "insight", id: ins[0].id)["kind"], "OBSERVATION")
        try model.cycleInsightStatus(id: ins[0].id)
        XCTAssertEqual(model.docFields(type: "insight", id: ins[0].id)["status"], "VALIDATED")
    }

    func testValueScoreDrivesRoadmapOrder() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.createChange(productId: "novel", title: "low prio but scored")
        try model.createChange(productId: "novel", title: "critical unscored")
        let scored = try XCTUnwrap(model.items.first { $0.name == "low prio but scored" })
        try model.setPriority(changeId: scored.id, priority: "low")
        let unscored = try XCTUnwrap(model.items.first { $0.name == "critical unscored" })
        try model.setPriority(changeId: unscored.id, priority: "critical")
        // 채점 전: critical 우선
        XCTAssertEqual(model.roadmap("novel").first?.id, unscored.id)
        // Aha 공식: (8+9+7-4)×(8/10) = 16.0 → critical priority 역전
        try model.scoreChange(changeId: scored.id, pop: 8, need: 9, strat: 7, effort: 4, conf: 8)
        XCTAssertEqual(try XCTUnwrap(model.valueScore(scored.id)), 16.0, accuracy: 0.01)
        XCTAssertEqual(model.roadmap("novel").first?.id, scored.id)
    }

    func testDispatchAwaitingPromotesToNeedsYou() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let before = model.needsYouCount
        let change = try XCTUnwrap(model.items.first { $0.id == "ai-recommendation" })
        try model.dispatchChange(change: change, destPath: dir, instruction: "", branch: nil, startAgent: false)
        let d = try XCTUnwrap(model.dispatchItems.first)
        XCTAssertEqual(d.status, "DISPATCHED")
        XCTAssertEqual(model.needsYouCount, before, "DISPATCHED 는 대기 아님")
        try model.setDispatchStatus(id: d.id, status: "AWAITING_INPUT")
        XCTAssertEqual(model.waitingDispatches.count, 1)
        XCTAssertEqual(model.needsYouCount, before + 1)
    }

    /// 에이전트가 마친(작업 결과가 있는) 리뷰·출시 직전은 origin 과 상관없이 에이전트 기록으로 숨고 숫자에서 빠진다 (사용자 결정 2026-12-09)
    func testFinishedByAgentIsHiddenLikeAgentRecords() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        let before = model.needsYouCount
        for (id, name) in [("novel-c-done", "마친 일"), ("novel-c-wait", "검토 대기")] {
            try model.applyMulti(target: "change", targetId: id, baseRevision: 0, kind: "create", fields: [
                .init("name", name), .init("product", "novel"), .init("status", "REVIEW"),
                .init("origin", "owner"), .init("intent", "확인용"),
            ])
        }
        XCTAssertEqual(model.needsYouCount, before + 2, "작업 결과가 없으면 둘 다 사람 몫")
        try model.applyMulti(target: "review", targetId: "novel-c-done-r1", baseRevision: 0, kind: "create", fields: [
            .init("name", "마친 일 — 작업 결과"), .init("change", "novel-c-done"), .init("status", "ready_for_review"),
        ])
        let done = try XCTUnwrap(model.item("changes", "novel-c-done"))
        let wait = try XCTUnwrap(model.item("changes", "novel-c-wait"))
        XCTAssertTrue(model.reviewedChangeIds.contains("novel-c-done"), "목록의 작업 결과 문서로 안다")
        XCTAssertTrue(model.isAgentRecord(done), "작업 결과가 있는 소유자 REVIEW 는 에이전트 기록 토글 뒤로")
        XCTAssertFalse(model.isAgentRecord(wait))
        XCTAssertEqual(model.needsYouCount, before + 1, "마친 일은 '내가 결정할 일' 숫자에서 빠진다")
        // 필드가 없어도 id `{할 일}-r{n}` 으로 안다. 숫자가 아닌 접미사는 아니다
        let item = { (id: String) in AppModel.Item(id: id, type: "reviews", revision: 0, name: id, status: "", product: "", kind: "", updatedAt: nil) }
        XCTAssertEqual(AppModel.reviewedChanges([item("a-b-r3"), item("color-review"), item("-r1")]), ["a-b"])
    }
}

extension String {
    static func fromCharCode(_ c: UInt8) -> String { String(UnicodeScalar(c)) }
}
