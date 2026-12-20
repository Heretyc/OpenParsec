import SwiftUI
import UIKit

// The primary stream owns audio, controllers and clipboard. Each additional
// desktop owns a separate SDK client, including when placed in another scene.
final class DesktopWorkspace: ObservableObject {
    static let shared = DesktopWorkspace()
    static let newDesktop = "com.aigch.OpenParsec.desktop"
    static let splitID = "split"
    @Published var hosts: [IdentifiableHostInfo] = []
    private(set) var adaptiveSplit = false
    @Published var split: IdentifiableHostInfo?
    @Published var windows: [String: IdentifiableHostInfo] = [:]
    @Published var focus: String? {
        willSet {
            if focus == nil && newValue != nil { primaryController?.setWorkspaceFocus(false) }
        }
    }
    weak var primaryController: ParsecViewController?
    @Published var notice: String?
    @Published var arrangement = DesktopArrangement.automatic
    @Published var swapped = false
    @Published var fraction: CGFloat = 0.5
    @Published var primaryID: String?
    private var pending: [String: IdentifiableHostInfo] = [:]

    var primaryInput: Bool {
        focus == nil && ParsecBackgroundManager.shared.hasActiveConnection &&
            ParsecBackgroundManager.shared.sessionWindow?.windowScene?.activationState == .foregroundActive
    }

    func available(_ host: IdentifiableHostInfo) -> Bool {
        host.id != primaryID && host.id != split?.id &&
            !windows.values.contains { $0.id == host.id } && !pending.values.contains { $0.id == host.id }
    }

    func openSplit(_ host: IdentifiableHostInfo) {
        guard available(host) else { return }
        arrangement = .automatic
        fraction = 0.5
        swapped = false
        adaptiveSplit = AdaptiveDisplay.enabled
        split = host
        focus = Self.splitID
    }

    func closeSplit() {
        if focus == Self.splitID { focus = nil }
        split = nil
    }

    func openWindow(_ host: IdentifiableHostInfo) {
        guard available(host) else { return }
        let id = UUID().uuidString
        pending[id] = host
        let activity = NSUserActivity(activityType: Self.newDesktop)
        activity.targetContentIdentifier = id
        activity.isEligibleForHandoff = false
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = ParsecBackgroundManager.shared.sessionWindow?.windowScene
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: options) { [weak self] _ in
            DispatchQueue.main.async {
                self?.pending[id] = nil
                self?.notice = "Open the inner display for a new window, or choose Split Here."
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.pending[id] = nil
        }
    }

    func attach(_ id: String, activity: NSUserActivity?) {
        if let request = activity?.targetContentIdentifier, let host = pending.removeValue(forKey: request),
           available(host) { windows[id] = host }
        focus = id
    }

    func detach(_ id: String) {
        windows[id] = nil
        if focus == id { focus = nil }
    }

    func signOut() {
        split = nil
        windows.removeAll()
        pending.removeAll()
        hosts.removeAll()
        primaryID = nil
        focus = nil
    }
}

struct DesktopChooser: View {
    @ObservedObject private var workspace = DesktopWorkspace.shared
    @Environment(\.dismiss) private var dismiss
    var windowID: String? = nil

    var body: some View {
        NavigationView {
            List {
                let candidates = workspace.hosts.filter { workspace.available($0) }
                if candidates.isEmpty {
                    Text("No other computers available. Refresh Hosts in the main window and check that the other computer is online.")
                        .foregroundColor(.secondary)
                }
                ForEach(candidates) { host in
                    Section(header: Text(host.hostname)) {
                        if let id = windowID {
                            Button("Connect") {
                                workspace.focus = id
                                workspace.windows[id] = host
                            }
                        } else {
                            if workspace.split == nil {
                                Button { workspace.openSplit(host); dismiss() } label: {
                                    Label("Split Here", systemImage: "rectangle.split.2x1")
                                }
                            }
                            if UIApplication.shared.supportsMultipleScenes {
                                Button { workspace.openWindow(host); dismiss() } label: {
                                    Label("New Window", systemImage: "plus.rectangle.on.rectangle")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add Desktop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if windowID == nil { Button("Cancel") { dismiss() } }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct DesktopWindow: View {
    let id: String
    @ObservedObject private var workspace = DesktopWorkspace.shared

    var body: some View {
        if let host = workspace.windows[id] {
            CompanionPane(host: host, focused: workspace.focus == id,
                          onFocus: { workspace.focus = id },
                          onClose: { workspace.detach(id) })
                .id(host.id)
        } else {
            DesktopChooser(windowID: id)
        }
    }
}
