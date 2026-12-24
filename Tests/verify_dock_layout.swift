import SwiftUI
import UIKit

private struct FramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func recordFrame(_ key: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: FramesKey.self, value: [key: geometry.frame(in: .global)])
        })
    }
}

private struct Scenario {
    let name: String
    let list: Bool
    let width: CGFloat
    let height: CGFloat
    var largeText = false
    var banner = false
    var actions = false
    var hideDock = false
    var dark = false
}

private final class Probe: ObservableObject {
    @Published var index = 0
    var frames: [String: CGRect] = [:]
    let scenarios: [Scenario] = [
        Scenario(name: "scroll-small", list: false, width: 320, height: 480),
        Scenario(name: "list-small", list: true, width: 320, height: 480),
        Scenario(name: "nested-file-actions", list: true, width: 375, height: 650, actions: true),
        Scenario(name: "scan-banner", list: false, width: 375, height: 650, banner: true),
        Scenario(name: "large-text", list: true, width: 320, height: 480, largeText: true),
        Scenario(name: "short-viewport", list: false, width: 375, height: 340),
        Scenario(name: "keyboard-dock-hidden", list: true, width: 375, height: 340, hideDock: true),
        Scenario(name: "dark-transparent", list: false, width: 375, height: 650, dark: true)
    ]
}

private struct Fixture: View {
    @ObservedObject var probe: Probe
    private var scenario: Scenario { probe.scenarios[probe.index] }

    var body: some View {
        AppDockLayout {
            NavigationStack {
                ScrollViewReader { proxy in
                    Group {
                        if scenario.list {
                            List { rows }
                        } else {
                            ScrollView { VStack(spacing: 12) { rows }.padding(16) }
                        }
                    }
                    .recordFrame("viewport")
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if scenario.actions {
                            Text("File actions").frame(maxWidth: .infinity).padding(16)
                                .background(.regularMaterial).recordFrame("actions")
                        }
                    }
                    .task(id: probe.index) {
                        // Let List create its scroll proxy before moving to the last row.
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        proxy.scrollTo(60, anchor: .bottom)
                    }
                }
                .navigationTitle("Layout verification")
                .navigationBarTitleDisplayMode(.inline)
            }
        } dock: {
            VStack(spacing: 8) {
                if scenario.banner {
                    Text("Scan in progress").padding(12).frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                }
                if !scenario.hideDock {
                    HStack(spacing: 4) {
                        ForEach(["Features", "Files", "Search", "Cleaner", "Wallpapers"], id: \.self) { title in
                            VStack(spacing: 4) {
                                Image(systemName: "square.grid.2x2")
                                Text(title).font(.caption2).lineLimit(2)
                            }
                            .padding(.horizontal, 4).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                    }
                    .padding(6)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .recordFrame("dock")
                }
            }
            .recordFrame("shelf")
        }
        .frame(width: scenario.width, height: scenario.height)
        .background(Color(uiColor: .systemBackground))
        .dynamicTypeSize(scenario.largeText ? .accessibility3 : .large)
        .environment(\.colorScheme, scenario.dark ? .dark : .light)
        .id(probe.index)
        .onPreferenceChange(FramesKey.self) { probe.frames = $0 }
    }

    private var rows: some View {
        ForEach(0...60, id: \.self) { index in
            Group {
                if index == 60 {
                    Text("Last row — must remain fully visible")
                        .font(.body.weight(.semibold))
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.cyan.opacity(0.2))
                        .recordFrame("last")
                } else {
                    Text("Row \(index)").frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .id(index)
        }
    }
}

@main
final class DockLayoutTestDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let probe = Probe()
    private var results: [[String: Any]] = []

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        writeProgress(stage: "launched")
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: Fixture(probe: probe))
        self.window = window
        window.makeKeyAndVisible()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.verify() }
        return true
    }

    private func writeProgress(stage: String) {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let progress: [String: Any] = [
            "stage": stage, "completedScenarios": results.count,
            "scenario": probe.scenarios[probe.index].name, "results": results
        ]
        if let data = try? JSONSerialization.data(withJSONObject: progress, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("dock-progress.json"), options: .atomic)
        }
    }

    private func verify() {
        let scenario = probe.scenarios[probe.index]
        let frames = probe.frames
        let last = frames["last"] ?? .zero
        let viewport = frames["viewport"] ?? .zero
        let shelf = frames["shelf"] ?? .zero
        let limit = frames["actions"]?.minY ?? shelf.minY
        let passed = last.height > 0 && viewport.height > 100
            && last.minY >= viewport.minY - 1
            && last.maxY <= min(viewport.maxY, limit) + 1
            && (scenario.hideDock || frames["dock"] != nil)
        results.append([
            "scenario": scenario.name, "passed": passed,
            "last": NSCoder.string(for: last), "viewport": NSCoder.string(for: viewport),
            "shelf": NSCoder.string(for: shelf), "limit": limit
        ])
        writeProgress(stage: "running")
        print("\(passed ? "PASS" : "FAIL"): \(scenario.name) last=\(last) shelf=\(shelf)")
        if probe.index + 1 < probe.scenarios.count {
            probe.frames = [:]
            probe.index += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.verify() }
        } else {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("dock-results.json")
            let data = try! JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
            try! data.write(to: url, options: .atomic)
            writeProgress(stage: "completed")
        }
    }
}
