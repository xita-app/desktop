import Foundation

// 포트폴리오(앱 현황 자동 수집·분석)와 모델 연결 관리 — xitad `/v1/portfolio/*`, `/v1/providers`.
// 계약은 core `docs/PORTFOLIO.md`. 데몬이 모으고 계산하고, 화면은 보여 주고 결정만 보낸다.
// 필드는 모두 선택값으로 받는다: 데몬이 아직 모르는 값(연결 안 됨·저장소 없음)은 빠지거나 null 이다.

/// 포트폴리오 문서 (운영 문서·기획서). `body` 는 문서 하나를 읽을 때만 온다
public struct PortfolioDoc: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var kind: String
    public var product: String?
    public var updatedAt: String?
    public var body: String?
}

/// 기획에 골라 쓰는 가이드·에셋 한 항목 (`/v1/portfolio/guides`·`/v1/portfolio/assets`). 가이드는 `chars`, 에셋은 `mime`·`image`·`size` 가 있다
public struct LibraryEntry: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var kind: String
    public var updatedAt: String?
    public var chars: Int?
    public var mime: String?
    public var image: Bool?
    public var size: Int?
    public var file: String?
}

// ---- 마케팅 (`/v1/marketing/{product}`) ------------------------------------------

/// 홍보 채널 하나 (고정 목록, 데몬이 준다)
public struct MarketingChannel: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var hint: String
}

/// 콘텐츠 본문의 `## ` 구역 하나 — 화면은 구역마다 복사 단추를 단다
public struct MarketingSection: Decodable, Sendable, Equatable {
    public var title: String
    public var text: String
}

/// 콘텐츠에 붙은 파일 (이미지·영상·자막). `url` 은 데몬 경로
public struct MarketingFile: Decodable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var bytes: Int
    public var mime: String
    public var url: String
}

public struct MarketingItem: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var channel: String
    public var channelLabel: String
    /// DRAFT · USED · ARCHIVED
    public var status: String
    public var title: String
    public var angle: String?
    public var batch: String?
    public var createdAt: String?
    public var updatedAt: String?
    public var usedAt: String?
    public var body: String
    public var sections: [MarketingSection]
    public var files: [MarketingFile]
}

/// 만들기 한 번 (데몬 메모리, 재시작하면 사라진다)
public struct MarketingRun: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var channels: [String]
    public var count: Int
    public var note: String
    public var session: String?
    /// 쓴 모델 `provider/model` (빈 값 = xita 기본). 옛 데몬은 없다
    public var model: String?
    /// 쓴 추론 (빈 값 = 기본). 옛 데몬은 없다
    public var effort: String?
    /// running · done · failed · stopped
    public var state: String
    public var startedAt: String?
    public var finishedAt: String?
    public var report: String
}

/// 만들기 모델 선택기의 기본값 — 설정 › 섹션별 모델의 '마케팅 콘텐츠' (빈 값 = xita 기본)과 고를 수 있는 추론
public struct MarketingModel: Decodable, Sendable, Equatable {
    public var section: String
    public var value: String
    public var effort: String
    public var efforts: [String]
}

public struct MarketingBrief: Decodable, Sendable, Equatable {
    public var body: String
    public var updatedAt: String?
}

public struct MarketingView: Decodable, Sendable, Equatable {
    public var product: String
    public var name: String
    public var hasRepo: Bool
    public var channels: [MarketingChannel]
    /// 옛 데몬은 없다
    public var model: MarketingModel?
    public var brief: MarketingBrief?
    public var items: [MarketingItem]
    public var runs: [MarketingRun]
}

public struct PortfolioOverview: Decodable, Sendable, Equatable {
    public var collectedAt: String?
    public var refreshing: Bool?
    public var connections: Connections?
    public var totals: Totals?
    public var products: [ProductMetrics]

    public struct Connections: Decodable, Sendable, Equatable {
        public var play: Bool?
        public var admob: Bool?
        public var admobClient: Bool?
    }

    public struct Totals: Decodable, Sendable, Equatable {
        public var products: Int?
        public var live: Int?
        public var revenue7d: Double?
        public var revenuePrev7d: Double?
        /// 통화별 7일 판매 (Play 판매 보고서·직접 적은 판매)
        public var sales7d: [SalesWeek]?
        public var unreleased: Int?
        public var inProgress: Int?
        public var needsYou: Int?

        // convertFromSnakeCase 는 `revenue_7d` 를 `revenue7D` 로 바꾼다
        enum CodingKeys: String, CodingKey {
            case products, live, unreleased, inProgress, needsYou
            case revenue7d = "revenue7D"
            case revenuePrev7d = "revenuePrev7D"
            case sales7d = "sales7D"
        }
    }

    public struct SalesWeek: Decodable, Sendable, Equatable {
        public var currency: String
        public var d7: Double?
        public var prev7: Double?
    }

    public init(products: [ProductMetrics] = []) {
        self.products = products
    }

    public func product(_ id: String) -> ProductMetrics? {
        products.first { $0.id == id }
    }
}

public struct ProductMetrics: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var archived: Bool?
    public var status: String?
    public var monetization: String?
    public var appType: String?
    public var appTypeSource: String?
    public var package: String?
    public var bundleId: String?
    public var admobAppId: String?
    public var webUrl: String?
    public var repoPath: String?
    public var repoExists: Bool?
    public var local: LocalBuild?
    public var store: StoreInfo?
    public var unreleased: Unreleased?
    public var revenue: RevenueBrief?
    /// 판매 30일 요약 (가장 큰 통화)
    public var sales: SalesBrief?
    public var vitals: Vitals?
    public var reviews: Reviews?
    public var work: WorkCounts?
    public var milestone: MilestoneBrief?
    public var githubRepo: String?
    /// 제품을 이루는 앱들 (모노레포면 여럿, 첫 번째가 대표)
    public var components: [Component]?
    public var github: GitHub?
    public var linear: Linear?

    public struct Component: Decodable, Sendable, Equatable, Identifiable {
        public var name: String
        public var rel: String
        public var path: String?
        public var appType: String?
        public var package: String?
        public var bundleId: String?
        public var admobAppId: String?
        public var local: LocalBuild?
        public var store: StoreInfo?
        public var unreleased: Unreleased?
        public var vitals: Vitals?
        public var reviews: Reviews?
        public var id: String { rel }
    }

    /// 구성이 둘 이상인 제품 (모노레포·여러 저장소)
    public var isMulti: Bool { (components?.count ?? 0) > 1 }

    /// 화면에서 구성 하나를 제품처럼 다룰 때 (버전 줄 등)
    public init(id: String, name: String, local: LocalBuild? = nil, store: StoreInfo? = nil) {
        self.id = id
        self.name = name
        self.local = local
        self.store = store
    }

    public struct GitHub: Decodable, Sendable, Equatable {
        public struct Release: Decodable, Sendable, Equatable {
            public var tag: String?
            public var name: String?
            public var date: String?
            public var url: String?
        }

        public struct CI: Decodable, Sendable, Equatable {
            public var name: String?
            public var status: String?
            public var conclusion: String?
            public var url: String?
            public var date: String?
        }

        public var repo: String?
        public var url: String?
        public var `private`: Bool?
        public var openIssues: Int?
        public var openPrs: Int?
        public var release: Release?
        public var ci: CI?
        public var checkedAt: String?
        public var error: String?
    }

    public struct Linear: Decodable, Sendable, Equatable {
        public var project: String?
        public var projectId: String?
        public var open: Int?
        public var inProgress: Int?
        public var checkedAt: String?
        public var error: String?
    }

    public struct Commit: Decodable, Sendable, Equatable, Hashable {
        public var hash: String?
        public var date: String?
        public var title: String?
    }

    public struct LocalBuild: Decodable, Sendable, Equatable {
        public var versionName: String?
        public var versionCode: Int?
        public var branch: String?
        public var dirty: Int?
        public var lastCommit: Commit?
    }

    public struct StoreInfo: Decodable, Sendable, Equatable {
        public var source: String?
        public var tracks: [String: Int]?
        public var version: String?
        public var rating: Double?
        public var ratings: Int?
        public var checkedAt: String?
        public var error: String?

        public var production: Int? { tracks?["production"] }
    }

    public struct ReadyChange: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String?
        public var status: String?
    }

    public struct Unreleased: Decodable, Sendable, Equatable {
        public var buildsAhead: Int?
        public var basis: String?
        public var since: String?
        public var commits: [Commit]?
        public var count: Int?
        public var readyChanges: [ReadyChange]?

        /// 내보내지 않은 것이 있나 (커밋이든 출시 대기 할 일이든)
        public var pending: Bool { (count ?? 0) > 0 || (buildsAhead ?? 0) > 0 || !(readyChanges ?? []).isEmpty }
    }

    public struct SalesBrief: Decodable, Sendable, Equatable {
        public var currency: String
        public var d7: Double?
        public var prev7: Double?
        public var d30: Double?
        public var orders30: Int?
        public var daily: [Double]?
    }

    public struct RevenueBrief: Decodable, Sendable, Equatable {
        public var d7: Double?
        public var prev7: Double?
        public var d30: Double?
        public var impressions7: Int?
        public var daily: [Double]?
    }

    public struct Issue: Decodable, Sendable, Equatable, Hashable {
        public var cause: String?
        public var location: String?
        public var reports: Int?
        public var users: Int?
    }

    public struct Vitals: Decodable, Sendable, Equatable {
        public var crashRate: Double?
        public var anrRate: Double?
        public var users: Int?
        public var issues: [Issue]?
        public var checkedAt: String?
        public var error: String?
        /// 값이 없을 때 이유 (사용자가 적어 집계 없음 등)
        public var note: String?
    }

    public struct Review: Decodable, Sendable, Equatable, Hashable {
        public var stars: Int?
        public var text: String?
        public var date: String?
        public var lang: String?
    }

    public struct Reviews: Decodable, Sendable, Equatable {
        public var recent: [Review]?
        public var avgRecent: Double?
        public var checkedAt: String?
        public var error: String?
    }

    public struct WorkCounts: Decodable, Sendable, Equatable {
        public var idea: Int?
        public var plan: Int?
        public var build: Int?
        public var review: Int?
        public var shipReady: Int?
        public var paused: Int?
        public var doing: [String]?

        public var inProgress: Int { (build ?? 0) + (review ?? 0) + (shipReady ?? 0) }
    }

    public struct MilestoneBrief: Decodable, Sendable, Equatable {
        public var id: String?
        public var name: String?
        public var targetDate: String?
        public var progress: Int?
        public var overdue: Bool?
    }
}

public struct RevenueReport: Decodable, Sendable, Equatable {
    public var days: Int?
    public var until: String?
    public var currency: String?
    public var updatedAt: String?
    public var total: Total?
    public var daily: [Day]?
    public var apps: [App]?

    public struct Total: Decodable, Sendable, Equatable {
        public var earnings: Double?
        public var impressions: Int?
    }

    public struct Day: Decodable, Sendable, Equatable, Identifiable {
        public var date: String
        public var earnings: Double?
        public var impressions: Int?
        public var recorded: Bool?
        public var id: String { date }
    }

    public struct App: Decodable, Sendable, Equatable, Identifiable {
        public var appId: String
        public var product: String?
        public var label: String?
        public var earnings: Double?
        public var impressions: Int?
        public var daily: [Double]?
        public var id: String { appId }
    }
}

public struct AdviceReport: Decodable, Sendable, Equatable {
    public var at: String?
    public var source: String?
    public var signals: [Signal]?
    public var advice: [Advice]?
    public var errors: [String]?

    public struct Signal: Decodable, Sendable, Equatable, Identifiable {
        public var key: String
        public var product: String?
        public var severity: String?
        public var title: String?
        public var detail: String?
        public var id: String { key }
    }

    public struct Advice: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var product: String?
        public var kind: String?
        public var impact: String?
        public var title: String?
        public var why: String?
        public var action: String?
    }
}

/// 판매 수익 (Play 판매 보고서 + 직접 적은 판매). 금액은 통화별
public struct SalesReport: Decodable, Sendable, Equatable {
    public var days: Int?
    public var until: String?
    public var dates: [String]?
    public var updatedAt: String?
    public var connected: Bool?
    public var errors: [String]?
    public var currencies: [CurrencyTotal]?
    public var products: [ProductSales]?
    public var entries: [Entry]?

    public struct CurrencyTotal: Decodable, Sendable, Equatable, Identifiable {
        public var currency: String
        public var total: Double?
        public var orders: Int?
        public var prevTotal: Double?
        public var daily: [Double]?
        public var id: String { currency }
    }

    public struct ProductSales: Decodable, Sendable, Equatable, Identifiable {
        public var product: String
        public var label: String?
        public var known: Bool?
        public var currency: String?
        public var total: Double?
        public var orders: Int?
        public var daily: [Double]?
        public var id: String { product + "/" + (currency ?? "") }
    }

    public struct Entry: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var date: String?
        public var product: String?
        public var label: String?
        public var amount: Double?
        public var currency: String?
        public var source: String?
        public var note: String?
    }
}

/// 외부 서비스 연결 상태
public struct IntegrationStatus: Sendable, Equatable {
    public var configured = false
    public var source: String?
    public var account: String?
    public var error: String?

    public init(configured: Bool = false, source: String? = nil, account: String? = nil, error: String? = nil) {
        self.configured = configured
        self.source = source
        self.account = account
        self.error = error
    }
}

/// GitHub·Linear 이슈 한 건
public struct ExternalIssue: Decodable, Sendable, Equatable, Identifiable, Hashable {
    public var key: String?
    public var title: String?
    public var url: String?
    public var labels: [String]?
    public var createdAt: String?
    public var state: String?
    public var body: String?
    public var imported: Bool?
    /// 이미 가져온 이슈면 그 할 일 id
    public var change: String?
    public var id: String { url ?? key ?? title ?? "" }
}

/// GitHub 저장소의 PR·Actions 실행 상황 (요청 때 바로 읽는다)
public struct GitHubStatus: Decodable, Sendable, Equatable {
    public struct Pull: Decodable, Sendable, Equatable, Identifiable {
        public struct Checks: Decodable, Sendable, Equatable {
            /// success · failure · pending · error
            public var state: String?
            public var count: Int?
        }

        public var key: String?
        public var title: String?
        public var url: String?
        public var author: String?
        public var branch: String?
        public var draft: Bool?
        public var updatedAt: String?
        public var checks: Checks?
        public var id: String { key ?? url ?? title ?? "" }
    }

    public struct Run: Decodable, Sendable, Equatable, Identifiable {
        public var key: String?
        public var name: String?
        public var status: String?
        public var conclusion: String?
        public var branch: String?
        public var sha: String?
        public var url: String?
        public var date: String?
        public var actor: String?
        /// GitHub 실행 id (없으면 뒤져 만든다)
        public var id: String { key ?? "\(url ?? "")-\(date ?? "")-\(name ?? "")" }
    }

    public var target: String?
    public var prs: [Pull]?
    public var runs: [Run]?
}

public struct PortfolioSettings: Decodable, Sendable, Equatable {
    public var playKey: String?
    public var playSalesBucket: String?
    public var admobClient: String?
    public var admobToken: String?
    public var adviceProvider: String?
    public var adviceModel: String?

    public init() {}
}

/// 자가 관리 섹션별 모델과 웹 조사용 Aside (`/v1/portfolio/models`)
public struct SectionModels: Decodable, Sendable, Equatable {
    /// 섹션에 안 정하면 쓰는 분석 모델 (`provider/model`, 없으면 기본 선택)
    public var base: String?
    /* 자동 조사 값 이름 (변경)
     * 변경 전 정책: `auto_research` 로 선언했는데 응답 디코더가 convertFromSnakeCase 라 키가 `autoResearch` 로 바뀌어 늘 nil(켬)이었다.
     * 변경 후 정책: `autoResearch` 로 받아 데몬 값(`auto_research`)을 그대로 보인다.
     * 변경 이유: 끄면 데몬에는 저장되는데 화면은 계속 켬이었다 (소유자 2026-11-04 "자동 조사 안 꺼짐").
     * 영향 범위: 설정 → 섹션별 모델의 자동 조사 스위치·섹션 흐림 표시. */
    /// 자동 조사(자가 관리 섹션) 전체. 옛 데몬은 nil (켬으로 본다)
    public var autoResearch: Bool?
    public var sections: [Section]
    public var aside: Aside?

    public struct Section: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String
        public var hint: String?
        /// `provider/model`, 비면 분석 모델 따름
        public var value: String?
        /// 연결된 모델 중 이 섹션에 맞는 추천 (`provider/model`, 맞는 모델이 없으면 nil)
        public var recommended: String?
        /// 추천 이유
        public var why: String?
        /// 끄고 켤 수 있는 섹션인가 (기획 위저드는 직접 여는 것이라 아님)
        public var toggle: Bool?
        /// 이 섹션을 돌리나 (nil = 켬)
        public var enabled: Bool?
        /// 생각 깊이. 비면 섹션 기본값
        public var effort: String?
        /// 안 정했을 때 쓰는 섹션 기본 생각 깊이 (옛 데몬은 nil)
        public var defaultEffort: String?
        /// 모델을 안 골랐을 때의 말. 있으면 자동 조사와 상관없이 도는 섹션이다 (검수)
        public var follow: String?
    }

    /// 섹션에 고를 수 있는 생각 깊이 (옛 데몬은 nil — 칸을 숨긴다)
    public var efforts: [String]?

    public struct Aside: Decodable, Sendable, Equatable {
        public var installed: Bool?
        public var enabled: Bool?
        public var model: String?
        public var effort: String?
        public var efforts: [String]?
        /// 고를 수 있는 Aside 모델 (`aside/<id>`)
        public var models: [String]?
        public var recommended: String?
        /// 직접 입력 안내·예시 (데몬 `model_hint`, 옛 데몬은 nil)
        public var modelHint: String?
    }

    public init() { sections = [] }
}

public struct ProviderList: Decodable, Sendable, Equatable {
    public var `default`: Choice?
    public var providers: [Provider]
    public var presets: [Preset]?
    /// 모델 대체 순서 (`/fallback` 과 같은 값). 옛 데몬은 없다
    public var fallback: Fallback?

    public struct Fallback: Decodable, Sendable, Equatable {
        /// `provider/model`, 앞에서부터
        public var chain: [String]?
        /// settings.toml 에 직접 정했는가 (아니면 config.toml 값)
        public var custom: Bool?
    }

    public struct Choice: Decodable, Sendable, Equatable {
        public var provider: String?
        public var model: String?
    }

    public struct Provider: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var api: String?
        public var preset: String?
        public var baseUrl: String?
        public var models: [String]?
        /// set · missing · none
        public var key: String?
        public var editable: Bool?
    }

    public struct Preset: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String?
        /// required · optional · none
        public var key: String?
        public var baseUrl: String?
        public var api: String?
    }

    public init() {
        providers = []
    }
}

/* 사용량 추이 (`GET /v1/usage/trend`) (새, 2026-12-06)
 * 변경 전 정책: 없음 — provider 가 주는 건 지금 남은 % 스냅샷 한 장이라 추이를 볼 방법이 없었다.
 * 변경 후 정책: 데몬이 5분 간격으로 쌓은 창별 샘플을 받는다. 점은 [Unix 초, 사용률 0~100] 쌍이고,
 *   샘플이 아직 안 쌓였으면 providers·points 는 비어 있다. 필드가 빠져도 보고 전체가 깨지지 않게 선택값으로 받는다.
 * 변경 이유: 사용량 화면에서 창별 추이 그래프를 보여 주게 (소유자 2026-12-06).
 * 영향 범위: 읽기 전용 모델. 응답에 키·토큰은 없다. */
public struct UsageTrend: Decodable, Sendable, Equatable {
    public struct Provider: Decodable, Sendable, Equatable {
        public struct Window: Decodable, Sendable, Equatable {
            public var label: String
            /// [Unix 초, 사용률 0~100] 쌍
            public var points: [[Double]]

            enum CodingKeys: String, CodingKey { case label, points }

            public init(label: String = "", points: [[Double]] = []) {
                self.label = label
                self.points = points
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
                points = (try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? []
            }
        }

        public var id: String
        public var windows: [Window]

        enum CodingKeys: String, CodingKey { case id, windows }

        public init(id: String = "", windows: [Window] = []) {
            self.id = id
            self.windows = windows
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
            windows = (try? c.decodeIfPresent([Window].self, forKey: .windows)) ?? []
        }

        /// 이 제공자의 창 하나 샘플 — 없으면 빈 목록
        public func points(label: String) -> [[Double]] {
            windows.first { $0.label == label }?.points ?? []
        }
    }

    public var providers: [Provider]

    enum CodingKeys: String, CodingKey { case providers }

    public init(providers: [Provider] = []) {
        self.providers = providers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = (try? c.decodeIfPresent([Provider].self, forKey: .providers)) ?? []
    }

    public func points(provider: String, label: String) -> [[Double]] {
        providers.first { $0.id == provider }?.points(label: label) ?? []
    }
}

/* AI 사용량 보고 (`GET /v1/usage`) (새)
 * 변경 전 정책: 연결된 모델 제공자의 사용량을 주는 데몬 응답을 앱이 받을 모델이 없었다.
 * 변경 후 정책: 계약 그대로 받는다 — 제공자마다 창(5시간·주간·월간·잔액)의 사용률·초기화 시각·소진 예상.
 *   쓸 수 있는 값(used·total·resets_at·window_minutes·pace)은 없거나 null 일 수 있어 선택값이다. 필드 하나가
 *   빠지거나 모양이 달라도 보고 전체가 깨지지 않게 글·목록은 비우고 숫자는 nil 로 받는다 (보고함 Analysis 와 같은 방식).
 *   숫자는 소수점이 올 수 있어 모두 Double, 시각은 Unix 초.
 * 변경 이유: 앱에서 연결된 제공자의 5시간·주간 사용량과 소진 예상 시간을 보여 주게 (소유자 2026-11-26).
 * 영향 범위: 읽기 전용 모델. 응답에 키·토큰은 없고 앱도 받지 않는다. */
public struct UsageReport: Decodable, Sendable, Equatable {
    /// 데몬이 이 보고를 만든 시각 (Unix 초)
    public var fetchedAt: Double?
    public var providers: [UsageProvider]

    enum CodingKeys: String, CodingKey { case fetchedAt, providers }

    public init(fetchedAt: Double? = nil, providers: [UsageProvider] = []) {
        self.fetchedAt = fetchedAt
        self.providers = providers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fetchedAt = try? c.decodeIfPresent(Double.self, forKey: .fetchedAt)
        providers = (try? c.decodeIfPresent([UsageProvider].self, forKey: .providers)) ?? []
    }
}

/// 연결된 모델 제공자 하나의 사용량
public struct UsageProvider: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// `zai` · `alibaba` · `claude` · `unsupported`
    public var kind: String
    /// `ok` · `error` · `unsupported` · `login_required`
    public var state: String
    /// 데몬이 남긴 오류 원문 — 화면에는 그대로 보이지 않는다
    public var error: String?
    /// 이 제공자의 사용량을 마지막으로 받은 시각 (Unix 초)
    public var updatedAt: Double?
    public var windows: [UsageWindow]

    enum CodingKeys: String, CodingKey { case id, name, kind, state, error, updatedAt, windows }

    public init(
        id: String = "", name: String = "", kind: String = "", state: String = "error", error: String? = nil,
        updatedAt: Double? = nil, windows: [UsageWindow] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.state = state
        self.error = error
        self.updatedAt = updatedAt
        self.windows = windows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        // 상태를 모르면 정상으로 보이지 않게 오류 취급
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "error"
        error = try? c.decodeIfPresent(String.self, forKey: .error)
        updatedAt = try? c.decodeIfPresent(Double.self, forKey: .updatedAt)
        windows = (try? c.decodeIfPresent([UsageWindow].self, forKey: .windows)) ?? []
    }
}

/// 사용량 창 하나 (5시간·주간·월간·잔액)
public struct UsageWindow: Decodable, Sendable, Equatable {
    /// `session` · `weekly` · `monthly` · `balance`
    public var kind: String
    /// 화면에 보이는 이름 ("5시간" · "주간" …)
    public var label: String
    /// 사용률 0~100
    public var usedPercent: Double?
    public var used: Double?
    public var total: Double?
    /// 이 창이 초기화되는 시각 (Unix 초)
    public var resetsAt: Double?
    public var windowMinutes: Double?
    public var pace: UsagePace?

    enum CodingKeys: String, CodingKey {
        case kind, label, usedPercent, used, total, resetsAt, windowMinutes, pace
    }

    public init(
        kind: String = "", label: String = "", usedPercent: Double? = nil, used: Double? = nil, total: Double? = nil,
        resetsAt: Double? = nil, windowMinutes: Double? = nil, pace: UsagePace? = nil
    ) {
        self.kind = kind
        self.label = label
        self.usedPercent = usedPercent
        self.used = used
        self.total = total
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.pace = pace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        usedPercent = try? c.decodeIfPresent(Double.self, forKey: .usedPercent)
        used = try? c.decodeIfPresent(Double.self, forKey: .used)
        total = try? c.decodeIfPresent(Double.self, forKey: .total)
        resetsAt = try? c.decodeIfPresent(Double.self, forKey: .resetsAt)
        windowMinutes = try? c.decodeIfPresent(Double.self, forKey: .windowMinutes)
        pace = try? c.decodeIfPresent(UsagePace.self, forKey: .pace)
    }
}

/// 지금 페이스로 썼을 때의 전망
public struct UsagePace: Decodable, Sendable, Equatable {
    /// 지금 시각까지 썼을 것으로 보는 기준 사용률 (0~100)
    public var expectedPercent: Double?
    /// 지금 페이스면 소진되는 시각 (Unix 초)
    public var etaAt: Double?
    /// 지금 페이스면 초기화 전에 소진되지 않는가
    public var lastsToReset: Bool?
    /// 기준선과의 거리 (`on_track` 등). 기준선보다 크게 뒤인 경우를 가린다
    public var stage: String?

    enum CodingKeys: String, CodingKey { case expectedPercent, etaAt, lastsToReset, stage }

    public init(expectedPercent: Double? = nil, etaAt: Double? = nil, lastsToReset: Bool? = nil, stage: String? = nil) {
        self.expectedPercent = expectedPercent
        self.etaAt = etaAt
        self.lastsToReset = lastsToReset
        self.stage = stage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expectedPercent = try? c.decodeIfPresent(Double.self, forKey: .expectedPercent)
        etaAt = try? c.decodeIfPresent(Double.self, forKey: .etaAt)
        lastsToReset = try? c.decodeIfPresent(Bool.self, forKey: .lastsToReset)
        stage = try? c.decodeIfPresent(String.self, forKey: .stage)
    }
}

/// 자가 관리 기록 한 줄 (`/v1/portfolio/autopilot`)
public struct AutopilotEntry: Decodable, Sendable, Equatable, Identifiable {
    public var at: String?
    public var kind: String
    public var product: String?
    public var target: String?
    public var name: String?
    public var from: String?
    public var to: String?
    public var reason: String?
    public var opId: String?
    public var id: String { (opId ?? "") + (at ?? "") + kind + (target ?? "") }
}

public struct AutopilotLog: Decodable, Sendable, Equatable {
    public var enabled: Bool?
    /// 지금 한 바퀴 도는 중
    public var running: Bool?
    public var last: String?
    public var recent: [AutopilotEntry]?

    public init() {}
}

/// 아직 합치지 않은 분리 폴더 (`/v1/worktrees`)
public struct Worktree: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String?
    public var product: String?
    public var branch: String
    /// 합칠 원래 브랜치
    public var into: String
    public var commits: Int?
    /// 커밋하지 않은 파일 수
    public var dirty: Int?
    /// 마지막 합치기가 멈춘 이유
    public var error: String?
    public var merging: Bool?
    public var working: Bool?

    public var name: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? id }
    public var busy: Bool { merging == true || working == true }
    public var empty: Bool { (commits ?? 0) == 0 && (dirty ?? 0) == 0 }
    /// 지금 상태 글자 (xita 웹과 같은 말)
    public var stateLabel: String {
        if merging == true { return "검증하고 합치는 중…" }
        if working == true { return "작업 중 · 끝나면 합칠 수 있습니다" }
        if empty { return "바뀐 것 없음" }
        return [(commits ?? 0) > 0 ? "커밋 \(commits ?? 0)개" : nil, (dirty ?? 0) > 0 ? "커밋 전 파일 \(dirty ?? 0)개" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// 데몬이 PTY 로 띄운 할 일 작업 실행 (`/v1/runs`)
public struct WorkRun: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var change: String
    public var product: String?
    public var cwd: String?
    public var provider: String?
    public var model: String?
    public var effort: String?
    public var agent: String?
    public var startedMs: Int64?
    public var exited: Bool?
    /// 데몬이 다시 떠서 이어 띄운 실행
    public var resumed: Bool?
    /// 실행 상태: running · completed · failed (옛 데몬은 주지 않는다)
    public var state: String?
    /// 정상 종료 코드. 신호로 죽었으면 nil
    public var exitCode: Int?
    /// 받은 신호. 정상 종료면 nil
    public var exitSignal: Int?
    /// 다른 작업이 폴더를 쓰고 있어 분리 폴더에서 하는 실행 (옛 데몬은 주지 않는다)
    public var split: Bool?

    public var running: Bool { exited != true }

    /* 실패를 완료와 구분 (변경, 2026-11-18)
     * 변경 전 정책: 끝난 실행은 정상 완료든 실패든 "끝남" 하나에 체크 표시로 보였다.
     * 변경 후 정책: 데몬이 종료 코드로 가려 준 `state` 로 실패를 가리고, 실패면 "실패 (코드 N)"·"실패 (신호 N)" 로 보인다.
     * 변경 이유: 실패한 작업 실행이 완료처럼 보여 소유자가 실패를 알아챌 수 없었다 (소유자 요청 2026-11-18).
     * 영향 범위: 표시 글자·아이콘뿐. `state` 가 없는 옛 데몬에서는 failed 가 false 라 지금과 똑같이 보인다. */
    /// 실패로 끝났나
    public var failed: Bool { state == "failed" }

    /* 사람이 멈춘 것은 실패와 갈라 보인다 (변경, 2026-11-18, C2 결정 ⑤)
     * 변경 전 정책: 신호로 죽으면 모두 실패로 보였다 — 사람이 끝내거나 데몬이 종료된 경우도.
     * 변경 후 정책: 데몬이 interrupted 로 가려 준 멈춤은 "중단됨 (신호 N)" 으로 보이고 빨강을 쓰지 않는다.
     * 변경 이유: 실패 집계·자동 재시도에 사람의 멈춤이 섞이면 오탐이 난다 (소유자 승인 2026-11-18).
     * 영향 범위: 표시 글자·색뿐. 크래시 신호는 데몬이 failed 로 주므로 지금처럼 빨강. */
    /// 사람이 멈춰 끝났나 (데몬 종료·끝내기·kill)
    public var interrupted: Bool { state == "interrupted" }

    /// 끝난 실행의 상태 글자 — 실패·중단이면 그 이유를 붙인다
    public var endLabel: String {
        if failed {
            if let exitCode { return "실패 (코드 \(exitCode))" }
            if let exitSignal { return "실패 (신호 \(exitSignal))" }
            return "실패"
        }
        if interrupted {
            if let exitSignal { return "중단됨 (신호 \(exitSignal))" }
            return "중단됨"
        }
        return "끝남"
    }
}

/* 보고함 응답 (새)
 * 변경 전 정책: 제안은 `/v1/portfolio/advice` 의 목록뿐이라 할 일로 만들기·숨기기만 할 수 있었다.
 * 변경 후 정책: 데몬 `/v1/desk` 를 그대로 받는다 — 결정할 것(decide)·처리 중(working)·확인할 보고(reports)·지난 것(past)과
 *   마지막 분석(analysis). reports 에는 제안 처리 보고(card)와 확인 안 한 자동 정리 기록(record)이 섞여 온다.
 * 변경 이유: 보고함 화면 — AI 가 올린 제안·보고를 소유자가 받고 결정한다 (소유자 2026-11-13, 웹과 같은 계약).
 * 영향 범위: 읽기 전용 타입. 모르는 키는 무시하고, 모르는 type 은 제안 카드로 본다. */
/// 보고함 (`GET /v1/desk`, `POST /v1/desk/ack` 응답)
public struct DeskOverview: Decodable, Sendable, Equatable {
    public var counts: Counts
    public var decide: [DeskItem]
    public var working: [DeskItem]
    public var reports: [DeskItem]
    public var past: [DeskItem]
    public var analysis: Analysis?
    /// 결정할 것에 아직 올리지 않은 제안 (매출 효과순)
    public var backlog: [DeskItem]?
    /// 정리 담당이 앱마다 취합한 최종 보고
    public var apps: [DeskApp]?
    /// 자동으로 처리한 기록. 확인을 요구하지 않고 숫자에도 세지 않는다
    public var log: [DeskItem]?
    /// 나간 제안의 앞뒤 수치
    public var outcomes: [DeskOutcome]?
    /// 자동 조사가 꺼져 있다 (새 제안이 오지 않는다)
    public var paused: Bool?

    public struct Counts: Decodable, Sendable, Equatable {
        public var decide: Int
        public var working: Int
        public var reports: Int

        public init(decide: Int = 0, working: Int = 0, reports: Int = 0) {
            self.decide = decide
            self.working = working
            self.reports = reports
        }
    }

    /// 마지막 분석: 시각·출처(rule 또는 모델)·실패한 것
    public struct Analysis: Decodable, Sendable, Equatable {
        public var at: String?
        public var source: String?
        public var errors: [String]

        enum CodingKeys: String, CodingKey { case at, source, errors }

        public init(at: String? = nil, source: String? = nil, errors: [String] = []) {
            self.at = at
            self.source = source
            self.errors = errors
        }

        /// 오류는 글 목록이 아니면 비운다 (옛 보고서 모양이 달라도 보고함 전체가 깨지지 않게)
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            at = try? c.decodeIfPresent(String.self, forKey: .at)
            source = try? c.decodeIfPresent(String.self, forKey: .source)
            errors = (try? c.decodeIfPresent([String].self, forKey: .errors)) ?? []
        }
    }

    public init(counts: Counts = Counts(), decide: [DeskItem] = [], working: [DeskItem] = [], reports: [DeskItem] = [],
                past: [DeskItem] = [], analysis: Analysis? = nil) {
        self.counts = counts
        self.decide = decide
        self.working = working
        self.reports = reports
        self.past = past
        self.analysis = analysis
    }

    /// 네 칸의 제안 카드 전부 (자동 정리 기록 제외)
    public var allCards: [DeskCard] { (decide + (backlog ?? []) + working + reports + past).compactMap(\.card) }
}

/// 앱 하나의 최종 보고: 결론·설명·효과순 항목과 정리 담당이 뺀 것. 결론이 없으면 묶기만 한 것이다
public struct DeskApp: Decodable, Sendable, Equatable, Identifiable {
    public var product: String
    public var headline: String?
    public var summary: String?
    public var at: String?
    public var items: [Item]
    public var dropped: [Dropped]?
    public var id: String { product }

    public struct Item: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var note: String?
        /// 같은 일이라 합친 제안. 함께 승인하고 함께 미룬다
        public var also: [String]?

        public init(id: String, note: String? = nil, also: [String]? = nil) {
            self.id = id
            self.note = note
            self.also = also
        }
    }

    public struct Dropped: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String?
        public var reason: String?
    }

    public init(product: String, items: [Item], headline: String? = nil, summary: String? = nil) {
        self.product = product
        self.items = items
        self.headline = headline
        self.summary = summary
    }

    /// 체크를 뺀 항목(off)을 가른다: (승인할 제안, 뺀 제안). 합친 제안도 따라간다
    public func split(off: Set<String>) -> (ids: [String], skipped: [String]) {
        func flat(_ list: [Item]) -> [String] { list.flatMap { [$0.id] + ($0.also ?? []) } }
        return (flat(items.filter { !off.contains($0.id) }), flat(items.filter { off.contains($0.id) }))
    }
}

/// 제안 성적표 한 줄: 나간 날 앞뒤 같은 기간의 수치. verdict: better · worse · same · unclear · measuring
public struct DeskOutcome: Decodable, Sendable, Equatable, Identifiable {
    public var change: String
    public var product: String?
    public var title: String?
    public var kind: String?
    public var shipped: String?
    public var days: Int?
    /// 견준 지표: visitors · acquisitions · orders · ad_usd
    public var measure: String?
    public var verdict: String?
    public var before: Values?
    public var after: Values?
    public var id: String { change }

    public struct Values: Decodable, Sendable, Equatable {
        public var adUsd: Double?
        public var orders: Double?
        public var visitors: Double?
        public var acquisitions: Double?

        public subscript(_ measure: String?) -> Double {
            switch measure {
            case "visitors": return visitors ?? 0
            case "orders": return orders ?? 0
            case "ad_usd": return adUsd ?? 0
            default: return acquisitions ?? 0
            }
        }
    }
}

/// 보고함 한 줄: 제안 카드 또는 자동 정리 기록
public enum DeskItem: Decodable, Sendable, Equatable, Identifiable {
    case advice(DeskCard)
    case record(DeskRecord)

    private enum Key: String, CodingKey { case type }

    public init(from decoder: Decoder) throws {
        let type = try? decoder.container(keyedBy: Key.self).decodeIfPresent(String.self, forKey: .type)
        if type == "record" {
            self = .record(try DeskRecord(from: decoder))
        } else {
            self = .advice(try DeskCard(from: decoder))
        }
    }

    public var id: String {
        switch self {
        case let .advice(c): return "advice:" + c.id
        case let .record(r): return "record:" + r.key
        }
    }

    public var card: DeskCard? {
        if case let .advice(c) = self { return c }
        return nil
    }

    public var record: DeskRecord? {
        if case let .record(r) = self { return r }
        return nil
    }
}

/// 제안 카드. status: new · discussing · queued · processing · reported · done · todo · later · deleted
public struct DeskCard: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var product: String?
    public var kind: String?
    public var impact: String?
    public var title: String?
    public var why: String?
    public var action: String?
    /// 기대 효과와 볼 지표 (성장 제안)
    public var expected: String?
    public var metric: String?
    /// 새 제품 제안의 상세 내용 전문 (markdown). 없거나 옛 데몬이면 nil
    public var detail: String?
    public var status: String
    /// 논의·처리 세션 id
    public var session: String?
    /// 삭제 이유: unneeded · already · wrong
    public var reason: String?
    public var note: String?
    /// '나중에' 기한 (YYYY-MM-DD)
    public var until: String?
    /// 만든 할 일(제품 있음) 또는 메모(제품 없음) id
    public var change: String?
    public var report: Report?
    public var updated: String?
    /// 처리는 끝났지만 아직 푸시·배포하지 않았다
    public var pending: Bool?
    /// 푸시·스토어 반영·배포까지 승인한 처리
    public var ship: Bool?
    /// 함께 처리하는 같은 제품의 제안
    public var with: [Member]?

    public struct Member: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String?
        public var why: String?
        public var action: String?
        /// 전에 따로 받은 보고
        public var report: String?
    }

    public struct Report: Decodable, Sendable, Equatable {
        public var at: String?
        /// 마지막 답 전문 (markdown)
        public var text: String
        public var ok: Bool
        public var session: String?
    }

    public init(id: String, product: String? = nil, kind: String? = nil, impact: String? = nil, title: String? = nil,
                why: String? = nil, action: String? = nil, status: String = "new", session: String? = nil) {
        self.id = id
        self.product = product
        self.kind = kind
        self.impact = impact
        self.title = title
        self.why = why
        self.action = action
        self.status = status
        self.session = session
    }

    /// 처리 줄에 있다 (차례 기다림·처리 중)
    public var working: Bool { status == "queued" || status == "processing" }

    /// 대화를 이어 볼 세션 (보고의 세션이 먼저)
    public var anySession: String? { report?.session ?? session }

    /// 보고 결과 한 줄: '## 결과' 머리 다음 줄, 없으면 첫 줄 (머리 표시는 뗀다)
    public static func resultLine(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let strip = { (s: String) -> String in
            var t = s
            while t.hasPrefix("#") { t.removeFirst() }
            if t.hasPrefix("- ") || t.hasPrefix("* ") { t.removeFirst(2) }
            return t.trimmingCharacters(in: .whitespaces)
        }
        if let h = lines.firstIndex(where: { $0.hasPrefix("#") && strip($0).hasPrefix("결과") }) {
            // 머리 줄에 바로 적은 결과 (`## 결과: 고쳤다`)
            let inline = strip(lines[h]).dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: " :：—-"))
            if !inline.isEmpty, !inline.hasPrefix("(") { return inline }
            if let next = lines[(h + 1)...].first(where: { !$0.isEmpty }), !next.hasPrefix("#") { return strip(next) }
        }
        return lines.first(where: { !$0.isEmpty }).map(strip) ?? ""
    }
}

/// 자동 정리 기록 한 줄 (확인 안 한 것)
public struct DeskRecord: Decodable, Sendable, Equatable, Identifiable {
    /// 확인(ack)에 쓰는 열쇠
    public var key: String
    public var at: String?
    /// move · new · release · version · research · review · idea · triage · issues · judge …
    public var kind: String?
    public var product: String?
    /// 그 할 일 id
    public var target: String?
    public var name: String?
    public var from: String?
    public var to: String?
    public var reason: String?
    public var by: String?
    public var opId: String?
    public var id: String { key }
}

/// 제안 동작 결과 (`POST /v1/desk/advice/{id}`)
public struct DeskActResult: Decodable, Sendable, Equatable {
    public var card: DeskCard?
    /// 논의·처리 세션 id
    public var session: String?
    /// 만든 할 일 또는 메모 id
    public var change: String?
}

public extension XitaBridge {
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    /// 응답 JSON 에서 `key`(없으면 전체)를 타입으로 푼다
    private func fetch<T: Decodable>(
        _ type: T.Type, _ method: String, _ path: String, key: String? = nil,
        query: [URLQueryItem] = [], body: Any? = nil, timeout: TimeInterval = 15
    ) throws -> T {
        let obj = try call(method, path, query: query, body: body, timeout: timeout)
        let part: Any = key.map { obj[$0] ?? NSNull() } ?? obj
        let data = try JSONSerialization.data(withJSONObject: part, options: [.fragmentsAllowed])
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw XitaBridgeError.daemon("응답 형식이 다릅니다 (\(path)): \(error)")
        }
    }

    /// 수집해 둔 현황 (외부 호출 없음)
    func portfolio() throws -> PortfolioOverview {
        try fetch(PortfolioOverview.self, "GET", "/v1/portfolio")
    }

    /// 지금 스토어·수익·바이탈을 모은다 (오래 걸릴 수 있다)
    func refreshPortfolio() throws -> PortfolioOverview {
        try fetch(PortfolioOverview.self, "POST", "/v1/portfolio/refresh", timeout: 300)
    }

    func revenue(days: Int, product: String? = nil) throws -> RevenueReport {
        var q = [URLQueryItem(name: "days", value: String(days))]
        if let product { q.append(URLQueryItem(name: "product", value: product)) }
        return try fetch(RevenueReport.self, "GET", "/v1/portfolio/revenue", query: q)
    }

    func advice() throws -> AdviceReport? {
        try fetch(AdviceReport?.self, "GET", "/v1/portfolio/advice", key: "report")
    }

    /// AI 분석. product 가 있으면 그 제품만 깊게
    func analyze(product: String?, provider: String?, model: String?) throws -> AdviceReport? {
        var body: [String: Any] = [:]
        if let product { body["product"] = product }
        if let provider, !provider.isEmpty { body["provider"] = provider }
        if let model, !model.isEmpty { body["model"] = model }
        return try fetch(AdviceReport?.self, "POST", "/v1/portfolio/analyze", key: "report", body: body, timeout: 600)
    }

    /// 연결 설정과 각 파일이 있는지
    func portfolioSettings() throws -> (PortfolioSettings, [String: Bool]) {
        let obj = try call("GET", "/v1/portfolio/settings")
        let data = try JSONSerialization.data(withJSONObject: obj["settings"] ?? [:])
        let s = (try? Self.decoder.decode(PortfolioSettings.self, from: data)) ?? PortfolioSettings()
        return (s, obj["present"] as? [String: Bool] ?? [:])
    }

    /// 보낸 키만 바꾼다 (snake_case 키: play_key, admob_client, admob_token, advice_provider, advice_model)
    func savePortfolioSettings(_ changes: [String: String]) throws {
        try call("PUT", "/v1/portfolio/settings", body: changes)
    }

    func sales(days: Int, product: String? = nil) throws -> SalesReport {
        var q = [URLQueryItem(name: "days", value: String(days))]
        if let product { q.append(URLQueryItem(name: "product", value: product)) }
        return try fetch(SalesReport.self, "GET", "/v1/portfolio/sales", query: q)
    }

    /// 판매 한 건 적기 (Play 밖에서 판 것)
    func addSale(date: String, product: String, amount: Double, currency: String, source: String, note: String) throws {
        try call("POST", "/v1/portfolio/sales", body: [
            "date": date, "product": product, "amount": amount, "currency": currency, "source": source, "note": note,
        ])
    }

    func removeSale(_ id: String) throws {
        try call("DELETE", "/v1/portfolio/sales/\(Self.escapePath(id))")
    }

    // ---- 외부 서비스 (GitHub · Linear) --------------------------------------------

    func integrations() throws -> [String: IntegrationStatus] {
        let obj = try call("GET", "/v1/integrations", timeout: 30)
        var out: [String: IntegrationStatus] = [:]
        for s in ["github", "linear"] {
            let v = obj[s] as? [String: Any] ?? [:]
            out[s] = IntegrationStatus(
                configured: v["configured"] as? Bool ?? false, source: v["source"] as? String,
                account: v["account"] as? String, error: v["error"] as? String
            )
        }
        return out
    }

    /// 토큰을 확인하고 저장한다. 연결된 계정 이름을 돌려준다
    @discardableResult
    func saveIntegration(_ service: String, token: String) throws -> String {
        try call("PUT", "/v1/integrations/\(Self.escapePath(service))", body: ["token": token], timeout: 30)["account"] as? String ?? ""
    }

    /// 저장한 토큰을 지운다. 그래도 연결되는 출처(env · gh)가 남으면 돌려준다
    @discardableResult
    func removeIntegration(_ service: String) throws -> String? {
        try call("DELETE", "/v1/integrations/\(Self.escapePath(service))")["still"] as? String
    }

    /// 제품에 연결된 저장소·프로젝트의 열린 이슈 (target = owner/repo 또는 Linear 프로젝트 이름)
    func externalIssues(_ service: String, product: String) throws -> (target: String, issues: [ExternalIssue]) {
        let path = "/v1/integrations/\(Self.escapePath(service))/issues"
        let obj = try call("GET", path, query: [URLQueryItem(name: "product", value: product)], timeout: 30)
        let data = try JSONSerialization.data(withJSONObject: obj["issues"] ?? [])
        return (obj["target"] as? String ?? "", (try? Self.decoder.decode([ExternalIssue].self, from: data)) ?? [])
    }

    /// 제품 GitHub 저장소의 열린 PR(검사 상태 포함)·Actions 실행 (요청 때 바로 읽는다)
    func githubStatus(product: String) throws -> GitHubStatus {
        try fetch(GitHubStatus.self, "GET", "/v1/integrations/github/status",
                  query: [URLQueryItem(name: "product", value: product)], timeout: 60)
    }

    /// AdMob 동의 화면 주소
    func admobAuthURL() throws -> URL? {
        (try call("GET", "/v1/portfolio/admob/auth")["url"] as? String).flatMap(URL.init(string:))
    }

    // ---- 모델 연결 (provider) ------------------------------------------------

    func providers() throws -> ProviderList {
        try fetch(ProviderList.self, "GET", "/v1/providers")
    }

    /// 키는 데몬이 auth.toml 에만 쓴다. 빈 키는 보내지 않는다 (이미 저장된 키나 키 없음으로 연결)
    func connectProvider(preset: String, id: String, api: String, baseURL: String, key: String?) throws {
        var body: [String: Any] = ["preset": preset, "id": id, "api": api, "base_url": baseURL]
        if let key, !key.isEmpty { body["key"] = key }
        try call("POST", "/v1/providers", body: body, timeout: 120)
    }

    func disconnectProvider(_ id: String) throws {
        try call("DELETE", "/v1/providers/\(Self.escapePath(id))")
    }

    @discardableResult
    func refreshModels(_ id: String) throws -> [String] {
        try call("POST", "/v1/providers/\(Self.escapePath(id))/models", timeout: 120)["models"] as? [String] ?? []
    }

    func setDefaultModel(provider: String, model: String) throws {
        try call("PUT", "/v1/providers/default", body: ["provider": provider, "model": model])
    }

    /// AI 사용량 보고 — 연결된 모델 제공자마다 5시간·주간·월간·잔액 창의 사용률과 소진 예상 (`GET /v1/usage`).
    /// refresh 면 데몬이 지금 각 제공자에 다시 묻는다(느릴 수 있다), 아니면 모아 둔 보고를 준다.
    func usage(refresh: Bool = false) throws -> UsageReport {
        let query = refresh ? [URLQueryItem(name: "refresh", value: "1")] : []
        return try fetch(UsageReport.self, "GET", "/v1/usage", query: query, timeout: refresh ? 60 : 15)
    }

    /// 사용량 추이 — 데몬이 5분 간격으로 쌓은 창별 샘플 (`GET /v1/usage/trend`).
    func usageTrend(hours: Int = 24) throws -> UsageTrend {
        let query = [URLQueryItem(name: "hours", value: String(hours))]
        return try fetch(UsageTrend.self, "GET", "/v1/usage/trend", query: query, timeout: 10)
    }

    func autopilot() throws -> AutopilotLog {
        try fetch(AutopilotLog.self, "GET", "/v1/portfolio/autopilot")
    }

    /// 자동 정리 한 바퀴를 뒤에서 시작한다 (끝났는지는 `autopilot().running`)
    func runAutopilot() throws -> AutopilotLog {
        try fetch(AutopilotLog.self, "POST", "/v1/portfolio/autopilot")
    }

    /* 할 일 자동정리 (새, 2026-11-19)
     * 변경 전 정책: 할 일 판정은 자가 관리 한 바퀴 안에서만 정해진 섹션 모델로 돌았다.
     * 변경 후 정책: 할 일 정리만 따로 시작한다. 빈 값은 xita 기본값(모델·effort), product 가 비면 전체 제품.
     * 변경 이유: 자동정리 클릭 시 모델·effort 선택과 추가 지시 (사용자 처리메모 1, 2026-11-19).
     * 영향 범위: 새 호출 하나. 끝났는지는 runAutopilot 과 같은 `autopilot().running` 으로 본다.
     *
     * (변경, 2026-12-09) 빈 본문으로 부른다
     * 변경 전 정책: 모델·effort·추가 지시·제품을 본문에 실었다(자동정리 시트에서 고른 값).
     * 변경 후 정책: 본문 없이 부른다 — 데몬이 xita 기본값으로, 모든 제품을 정리한다. 데몬은 먼저 에이전트가 마친 할 일을 규칙으로 닫는다.
     * 변경 이유: 자동정리는 묻지 않고 바로 돈다 (사용자 결정 2026-12-09). 웹과 같은 호출.
     * 영향 범위: 앱의 자동정리 버튼(할 일·보고함). 데몬 라우트는 본문을 여전히 받는다(다른 호출자용). */
    func tidyTasks() throws -> AutopilotLog {
        try fetch(AutopilotLog.self, "POST", "/v1/portfolio/tidy")
    }

    func undoAutopilot(_ opId: String) throws {
        try call("POST", "/v1/portfolio/autopilot/undo", body: ["op_id": opId])
    }

    /// 데몬이 띄운 작업 실행 목록 (최근 것부터)
    func workRuns() throws -> [WorkRun] {
        try fetch([WorkRun].self, "GET", "/v1/runs", key: "runs")
    }

    /// 할 일 작업을 데몬 PTY 에서 시작한다. 살아 있는 실행이 있으면 그것을 돌려준다.
    /// `command` 가 비면 데몬이 `xita chat [-p -m -e] "/work <change> <instruction>"` 을 띄운다
    func startRun(change: String, product: String, cwd: String, provider: String, model: String,
                  effort: String, command: String, instruction: String = "") throws -> WorkRun {
        try fetch(WorkRun.self, "POST", "/v1/runs", key: "run", body: [
            "change": change, "product": product, "cwd": cwd, "provider": provider,
            "model": model, "effort": effort, "command": command, "instruction": instruction,
        ])
    }

    func closeRun(_ id: String) throws {
        try call("POST", "/v1/runs/\(id)/close", body: [String: String]())
    }

    /// 합치지 않은 분리 폴더 목록
    func worktrees() throws -> [Worktree] {
        try fetch([Worktree].self, "GET", "/v1/worktrees", key: "worktrees")
    }

    /// 합치기를 시작한다. 데몬이 뒤에서 커밋·검증하고, 끝나면 목록에서 사라지거나 `error` 가 남는다
    func mergeWorktree(_ id: String) throws {
        try call("POST", "/v1/worktrees/\(id)/merge", body: [String: String]())
    }

    func discardWorktree(_ id: String) throws {
        try call("POST", "/v1/worktrees/\(id)/discard", body: [String: String]())
    }

    /// 모델 대체 순서 저장. `nil` 은 config.toml 값으로 되돌리기, 빈 목록은 끄기
    func sectionModels() throws -> SectionModels {
        try fetch(SectionModels.self, "GET", "/v1/portfolio/models")
    }

    /// 빈 값은 분석 모델 따름
    func setSectionModel(_ section: String, _ value: String) throws {
        try call("PUT", "/v1/portfolio/models", body: ["section": section, "value": value])
    }

    /// 섹션 생각 깊이. 빈 값은 섹션 기본값
    func setSectionEffort(_ section: String, _ effort: String) throws {
        try call("PUT", "/v1/portfolio/models", body: ["section": section, "effort": effort])
    }

    /// enabled(Bool) · model · effort 중 보낸 것만
    func setAside(_ changes: [String: Any]) throws {
        try call("PUT", "/v1/portfolio/models", body: ["aside": changes])
    }

    func setFallback(_ chain: [String]?) throws {
        try call("PUT", "/v1/providers/fallback", body: ["chain": chain.map { $0 as Any } ?? NSNull()])
    }

    /// xita 웹(데몬 `/app`·사이드바 터미널 API)을 열어 두는가. 옛 데몬은 이 경로가 없어 켬으로 본다
    func webEnabled() throws -> Bool {
        try call("GET", "/v1/web")["enabled"] as? Bool ?? true
    }

    /// 다른 기기(Tailscale)에서 열 xita 웹 주소. 토큰을 주소 조각으로 붙인다 (없으면 nil)
    func remoteWebURL() throws -> URL? {
        guard let raw = try call("GET", "/v1/web")["remote"] as? String, var comps = URLComponents(string: raw) else { return nil }
        if let t = Self.token { comps.fragment = "token=\(t)" }
        return comps.url
    }

    func setWebEnabled(_ on: Bool) throws {
        try call("PUT", "/v1/web", body: ["enabled": on])
    }

    /// 업데이트 채널 (`beta`·`stable`)과 깔린 릴리스. 옛 데몬은 경로가 없어 nil
    func updateChannel() throws -> (channel: String, saved: Bool, installed: String?)? {
        let r = try call("GET", "/v1/update")
        guard let ch = r["channel"] as? String else { return nil }
        return (ch, r["saved"] as? Bool ?? false, r["installed"] as? String)
    }

    /// 자가 관리 섹션 하나 켜기·끄기
    func setSectionEnabled(_ section: String, _ on: Bool) throws {
        try call("PUT", "/v1/portfolio/models", body: ["section": section, "enabled": on])
    }

    /// 자동 조사 전체 켜기·끄기 (끄면 스토어 기준 출시·버전 맞추기만)
    func setAutoResearch(_ on: Bool) throws {
        try call("PUT", "/v1/portfolio/models", body: ["auto_research": on])
    }

    func setUpdateChannel(_ channel: String) throws {
        try call("PUT", "/v1/update", body: ["channel": channel])
    }

    /// xita 웹 주소 (토큰은 주소 조각으로 넘겨 페이지가 바로 지운다)
    static func webConsoleURL(route: String? = nil) -> URL? {
        var comps = URLComponents(url: base.appendingPathComponent("app/"), resolvingAgainstBaseURL: false)
        // 페이지가 token 을 떼고 남은 `&/…` 를 화면 주소로 쓴다
        let r = route.map { "&" + $0 } ?? ""
        if let token { comps?.fragment = "token=\(token)\(r)" } else if let route { comps?.fragment = route }
        return comps?.url
    }

    /// 아이디어로 기획 위저드를 시작한다 (xitad `/v1/plans`). 기획 id.
    /// provider·model·effort 는 시작 때 고른 값(비면 데몬의 자동 선택). 기획 내내 이 선택을 쓴다.
    /// guides·assets 는 기획 내내 따를 가이드·참고 에셋의 id, workdir 는 확정 때 제품의 저장소 폴더로 등록할 작업 폴더(비면 없음).
    func startPlan(
        idea: String, provider: String = "", model: String = "", effort: String = "",
        guides: [String] = [], assets: [String] = [], workdir: String = ""
    ) throws -> String {
        var body: [String: Any] = ["idea": idea]
        if !provider.isEmpty { body["provider"] = provider }
        if !model.isEmpty { body["model"] = model }
        if !effort.isEmpty { body["effort"] = effort }
        if !guides.isEmpty { body["guides"] = guides }
        if !assets.isEmpty { body["assets"] = assets }
        if !workdir.isEmpty { body["workdir"] = workdir }
        let out = try call("POST", "/v1/plans", body: body, timeout: 180)
        guard let id = (out["plan"] as? [String: Any])?["id"] as? String else {
            throw XitaBridgeError.daemon(out["message"] as? String ?? "기획을 시작하지 못했습니다")
        }
        return id
    }

    /* 기획 위저드 읽기·명령 (새, 2026-11-13) — 웹의 '기획' 메뉴를 앱에도 넣는 데 쓴다.
     * 목록·한 건 읽기와 turn(답하기)·stage(단계 이동)·confirm(확정)·abandon(중단) 을 그대로 데몬에 넘긴다. */
    /// 기획 목록. 데몬 오류는 그대로 던진다 — 삼키면 화면이 '기획 없음'으로 잘못 보였다 (2026-11-13 검토)
    func planList() throws -> [[String: Any]] {
        try call("GET", "/v1/plans")["plans"] as? [[String: Any]] ?? []
    }

    /// 기획 하나. 데몬 오류는 그대로 던진다 — 삼키면 화면이 끝없이 읽는 중으로 남았다 (2026-11-13 검토)
    func planGet(_ id: String) throws -> [String: Any] {
        try call("GET", "/v1/plans/\(Self.escapePath(id))")
    }

    func planCommand(_ id: String, _ path: String, _ body: [String: Any] = [:]) throws {
        _ = try call("POST", "/v1/plans/\(Self.escapePath(id))/\(path)", body: body, timeout: 180)
    }

    func portfolioDocs() throws -> [PortfolioDoc] {
        try fetch([PortfolioDoc].self, "GET", "/v1/portfolio/docs", key: "docs")
    }

    func portfolioDoc(_ id: String) throws -> PortfolioDoc {
        try fetch(PortfolioDoc.self, "GET", "/v1/portfolio/docs/\(Self.escapePath(id))", key: "doc")
    }

    // ---- 가이드·에셋 보관소 (`/v1/portfolio/guides`·`/v1/portfolio/assets`) -------------------

    /* 기획에 골라 쓰는 가이드·에셋 (새, 2026-12-21)
     * 변경 전 정책: 문서 화면은 읽기만 했고 기획 시작·진행에는 가이드·에셋·작업 폴더를 보낼 길이 없었다.
     * 변경 후 정책: 가이드 올리기·에셋 올리기·목록·삭제를 데몬에 넘기고, 기획 중 설정(`/v1/plans/{id}/setup`)으로
     *   가이드·에셋·작업 폴더를 바꾼다. 가이드는 기획의 모든 단계 AI 호출에, 에셋 그림도 매 단계에 실려 간다.
     * 변경 이유: 올려 둔 가이드를 기획마다 다시 첨부하지 않게 (소유자 2026-12-21).
     * 영향 범위: 새 메서드와 `startPlan` 의 인자(기본값이라 기존 호출은 그대로). 응답은 데몬 그대로. */
    func portfolioGuides() throws -> [LibraryEntry] {
        try fetch([LibraryEntry].self, "GET", "/v1/portfolio/guides", key: "guides")
    }

    func portfolioAssets() throws -> [LibraryEntry] {
        try fetch([LibraryEntry].self, "GET", "/v1/portfolio/assets", key: "assets")
    }

    /// 가이드 올리기 — 이름과 본문(마크다운)
    func uploadGuide(name: String, body: String) throws -> LibraryEntry {
        try fetch(LibraryEntry.self, "POST", "/v1/portfolio/guides", key: "guide", body: ["name": name, "body": body])
    }

    /// 가이드 수정 (새, 2026-12-23) — 같은 가이드 문서의 이름·본문을 바꾼다 (id 는 그대로라 기획이 고른 가이드가 이어진다)
    func updateGuide(id: String, name: String, body: String) throws -> LibraryEntry {
        try fetch(
            LibraryEntry.self, "POST", "/v1/portfolio/guides/\(Self.escapePath(id))", key: "guide",
            body: ["name": name, "body": body])
    }

    /// 에셋 올리기 — 파일 이름과 `data:<종류>;base64,…`
    func uploadAsset(name: String, dataURL: String) throws -> LibraryEntry {
        try fetch(LibraryEntry.self, "POST", "/v1/portfolio/assets", key: "asset", body: ["name": name, "data_url": dataURL], timeout: 60)
    }

    /// 에셋 삭제 — 문서와 파일을 함께 지운다
    func deleteAsset(_ id: String) throws {
        _ = try call("POST", "/v1/portfolio/assets/\(Self.escapePath(id))/delete")
    }

    /// 에셋 원본 (그림 미리보기). 웹의 `<img>` 와 달리 토큰 헤더를 직접 붙여 받는다
    func assetData(_ id: String) throws -> Data {
        guard var comps = URLComponents(url: Self.base.appendingPathComponent(""), resolvingAgainstBaseURL: true) else {
            throw XitaBridgeError.invalidResponse
        }
        comps.percentEncodedPath = "/v1/portfolio/assets/\(Self.escapePath(id))/file"
        guard let url = comps.url else { throw XitaBridgeError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: 30)
        if let token = Self.token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?)
        URLSession.shared.dataTask(with: req) { d, r, e in
            result = (d, r, e)
            done.signal()
        }.resume()
        done.wait()
        if let e = result.2 { throw XitaBridgeError.daemon(e.localizedDescription) }
        let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw XitaBridgeError.daemon("HTTP \(code)") }
        return result.0 ?? Data()
    }

    /// 작성 중인 기획의 가이드·에셋·작업 폴더를 바꾼다 — 빈 배열·빈 글은 보내지 않는다(그 항목은 그대로). 다음 AI 턴부터 적용된다
    func planSetup(_ id: String, guides: [String] = [], assets: [String] = [], workdir: String = "") throws {
        var body: [String: Any] = [:]
        if !guides.isEmpty { body["guides"] = guides }
        if !assets.isEmpty { body["assets"] = assets }
        if !workdir.isEmpty { body["workdir"] = workdir }
        guard !body.isEmpty else { return }
        _ = try call("POST", "/v1/plans/\(Self.escapePath(id))/setup", body: body)
    }

    // ---- 보고함 (`/v1/desk`) -------------------------------------------------------

    /// 보고함 전체 (파일만 읽는다)
    func desk() throws -> DeskOverview {
        try fetch(DeskOverview.self, "GET", "/v1/desk")
    }

    /* 제안 하나에 결정 보내기 (새)
     * 변경 전 정책: 제안에 할 수 있는 건 숨기기(`/v1/portfolio/advice/{id}/dismiss`)뿐이었다.
     * 변경 후 정책: `POST /v1/desk/advice/{id}` 로 action 을 보낸다 — discuss(대화로 묻기)·process(즉시 처리)·cancel(멈추기)·
     *   todo(할 일로)·later(나중에, until)·delete(삭제, reason·note)·done(보고 확인)·reopen(다시 꺼내기). 빈 값은 싣지 않는다.
     *   실패(`ok:false`)는 데몬 코드·문구를 그대로 던진다 (DESK_REASON·DESK_STATE 등).
     * 변경 이유: 보고함 동작 (소유자 2026-11-13).
     * 영향 범위: 데몬의 보고함 기록·세션·할 일. 세션을 여는 동작이 있어 기다림을 넉넉히(60초) 둔다. */
    ///   `ship` 은 process 때만: 스토어 문구 반영·프로덕션 배포까지 승인한다
    func deskAct(_ id: String, action: String, reason: String? = nil, note: String? = nil, until: String? = nil, message: String? = nil, ship: Bool = false) throws -> DeskActResult {
        var body: [String: Any] = ["action": action]
        if ship { body["ship"] = true }
        if let reason, !reason.isEmpty { body["reason"] = reason }
        if let note, !note.isEmpty { body["note"] = note }
        if let until, !until.isEmpty { body["until"] = until }
        if let message, !message.isEmpty { body["message"] = message }
        return try fetch(DeskActResult.self, "POST", "/v1/desk/advice/\(Self.escapePath(id))", body: body, timeout: 60)
    }

    /// 여러 제안을 한 번에 승인한다 (같은 제품이면 처리·배포·보고도 한 번). 돌려준 값은 맡긴 뒤의 보고함
    ///   `later` 는 미룰 제안(30일 뒤 다시), `drop` 은 체크를 뺀 제안(폐기), `ship` 이 거짓이면 작업만 하고 내보내지 않는다
    func deskApprove(ids: [String], later: [String] = [], drop: [String] = [], ship: Bool = true) throws -> DeskOverview {
        try fetch(DeskOverview.self, "POST", "/v1/desk/approve", body: ["ids": ids, "later": later, "drop": drop, "ship": ship])
    }

    /// 자동 정리 기록 확인. 돌려준 값은 확인 뒤의 보고함
    func deskAck(keys: [String]) throws -> DeskOverview {
        try fetch(DeskOverview.self, "POST", "/v1/desk/ack", body: ["keys": keys])
    }

    /// 보이는 자동 정리 기록과 처리 보고를 모두 확인
    func deskAckAll() throws -> DeskOverview {
        try fetch(DeskOverview.self, "POST", "/v1/desk/ack", body: ["all": true])
    }

    /* 자동 정리 기록 삭제 (새, 2026-11-20)
     * 변경 전 정책: 기록은 확인(숨김)만 됐다 — 감시 로그에는 그대로 남았고, 기록 자체를 지울 길이 없었다.
     * 변경 후 정책: 감시 로그에서 그 기록을 실제로 지운다(영구). 확인은 숨김, 삭제는 기록 제거. 되돌리기 저널은 그대로라 작업 되돌리기는 계속 된다.
     * 변경 이유: 보고함 기록 우클릭 삭제 (사용자 처리메모 4, 2026-11-20). 앱·웹 같은 API.
     * 영향 범위: 그 기록 하나. 돌려준 값은 삭제 뒤의 보고함. */
    func deskDeleteRecord(key: String) throws -> DeskOverview {
        try fetch(DeskOverview.self, "POST", "/v1/desk/record/delete", body: ["key": key])
    }

    // ---- 마케팅 (`/v1/marketing/{product}`) --------------------------------------

    /* 제품 마케팅 (새, 2026-12-24)
     * 변경 전 정책: 없음.
     * 변경 후 정책: 제품의 마케팅 화면이 쓰는 데몬 API — 목록(브리프·콘텐츠·만들기 진행), 만들기·멈추기, 브리프 저장,
     *   콘텐츠 고치기·상태·삭제, 첨부 원본. 응답 모양은 xita 웹과 같다 (docs/PORTFOLIO.md › 마케팅).
     * 변경 이유: 채널을 고르면 콘텐츠가 만들어지고 제품 안에서 관리되게 (소유자 요청 2026-12-24).
     * 영향 범위: 새 메서드만. 만들기는 데몬이 무인 세션을 여는 일이라 기다림을 넉넉히(60초) 둔다. */
    func marketing(_ product: String) throws -> MarketingView {
        try fetch(MarketingView.self, "GET", "/v1/marketing/\(Self.escapePath(product))")
    }

    /// 콘텐츠 만들기 시작 — 채널 id 들, 채널마다 개수(1~3), 요청 글(선택), 모델 `provider/model`·추론(빈 값 = 섹션 설정 → 기본)
    func generateMarketing(_ product: String, channels: [String], count: Int, note: String, model: String = "", effort: String = "") throws -> MarketingRun {
        try fetch(
            MarketingRun.self, "POST", "/v1/marketing/\(Self.escapePath(product))/generate", key: "run",
            body: ["channels": channels, "count": count, "note": note, "model": model, "effort": effort], timeout: 60)
    }

    func cancelMarketingRun(_ product: String, run: String) throws {
        _ = try call("POST", "/v1/marketing/\(Self.escapePath(product))/runs/\(Self.escapePath(run))/cancel")
    }

    func saveMarketingBrief(_ product: String, body: String) throws -> MarketingView {
        try fetch(MarketingView.self, "PUT", "/v1/marketing/\(Self.escapePath(product))/brief", body: ["body": body])
    }

    /// 콘텐츠 고치기 — 준 칸만 바꾼다 (status: DRAFT · USED · ARCHIVED)
    func editMarketingItem(_ product: String, id: String, title: String? = nil, body: String? = nil, status: String? = nil) throws -> MarketingItem {
        var b: [String: Any] = [:]
        if let title { b["title"] = title }
        if let body { b["body"] = body }
        if let status { b["status"] = status }
        return try fetch(
            MarketingItem.self, "PUT", "/v1/marketing/\(Self.escapePath(product))/items/\(Self.escapePath(id))", key: "item", body: b)
    }

    /// 콘텐츠 삭제 — 첨부 파일도 함께 지운다
    func deleteMarketingItem(_ product: String, id: String) throws {
        _ = try call("POST", "/v1/marketing/\(Self.escapePath(product))/items/\(Self.escapePath(id))/delete")
    }

    /// 첨부 원본 — 응답의 `url`(데몬 경로)을 토큰을 붙여 받는다
    func marketingFileData(_ path: String) throws -> Data {
        guard var comps = URLComponents(url: Self.base.appendingPathComponent(""), resolvingAgainstBaseURL: true) else {
            throw XitaBridgeError.invalidResponse
        }
        comps.percentEncodedPath = path.split(separator: "/", omittingEmptySubsequences: false)
            .map { Self.escapePath(String($0)) }.joined(separator: "/")
        guard let url = comps.url else { throw XitaBridgeError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: 120)
        if let token = Self.token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?)
        URLSession.shared.dataTask(with: req) { d, r, e in
            result = (d, r, e)
            done.signal()
        }.resume()
        done.wait()
        if let e = result.2 { throw XitaBridgeError.daemon(e.localizedDescription) }
        let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw XitaBridgeError.daemon("HTTP \(code)") }
        return result.0 ?? Data()
    }

    private static func escapePath(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
