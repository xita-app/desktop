// swift-tools-version: 5.9
import PackageDescription

// xita 데스크탑: xitad 에 HTTP·SSE 로만 붙는 SwiftUI 앱 (Rust 를 링크하지 않는다).
// - XitaManage: 제품 생애관리 화면 (옛 macOS 앱을 옮겨 온 것). 앱의 본체
// - XitaCoreBridge: 관리 화면이 부르던 core API 를 xitad `/v1/ws/*` 로 부르는 층
// - XitaAgent: xitad 대화 클라이언트·대화 화면 (에이전트 대화 창과 제품 화면 채팅이 같이 쓴다)
// - Xita: 앱 진입점, 데몬 연결·설치, 에이전트 대화 창
// 외부 패키지: SwiftTerm (제품 화면 오른쪽 터미널). 버전은 정확히 고정한다.
let package = Package(
    name: "Xita",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.20.0"),
    ],
    targets: [
        .target(name: "XitaCoreBridge", path: "Sources/XitaCoreBridge"),
        .target(name: "XitaAgent", path: "Sources/XitaAgent"),
        .target(
            name: "XitaManage",
            dependencies: ["XitaCoreBridge", "XitaAgent", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/XitaManage"
        ),
        // Resources/Library/LaunchAgents: 앱이 SMAppService 로 데몬을 등록할 때 쓰는 plist (번들 빌드는 bundle.sh 가 Contents/Library/LaunchAgents 에 복제한다)
        .executableTarget(
            name: "Xita",
            dependencies: ["XitaManage", "XitaCoreBridge", "XitaAgent"],
            path: "Sources/Xita",
            resources: [.copy("Resources/Library")]
        ),
        .testTarget(name: "XitaTests", dependencies: ["Xita", "XitaAgent"], path: "Tests/XitaTests"),
        .testTarget(name: "XitaManageTests", dependencies: ["XitaManage", "XitaCoreBridge"], path: "Tests/XitaManageTests"),
    ]
)
