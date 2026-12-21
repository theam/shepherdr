import AppKit
import SwiftUI
import WebKit
import ShepherdrCore

/// The WebKit side of browser profiles: a data store for each, with its own cookies, sign-ins and
/// website data, and the configuration every page of the profile starts from. The default profile
/// keeps WebKit's default store, where the sign-ins made before there were profiles are.
@MainActor
enum BrowserStores {
    private static var configurations: [String: WKWebViewConfiguration] = [:]

    /// Shared by every page of the profile, in every browser.
    static func configuration(for profile: BrowserProfile) -> WKWebViewConfiguration {
        if let configuration = configurations[profile.id] { return configuration }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = profile.storeID.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
        // Identify as Safari: some sign-in pages refuse browsers they do not recognize.
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        configuration.preferences.isElementFullscreenEnabled = true
        configurations[profile.id] = configuration
        return configuration
    }

    /// Deletes a removed profile's cookies and website data. WebKit refuses while a page of the
    /// profile is still around, so it tries again for a while; what is left goes at the next launch.
    static func deleteData(of profile: BrowserProfile) {
        guard let id = profile.storeID else { return }
        configurations[profile.id] = nil
        Task {
            for wait in [1, 3, 10, 30] {
                try? await Task.sleep(for: .seconds(wait))
                if (try? await WKWebsiteDataStore.remove(forIdentifier: id)) != nil { return }
            }
        }
    }

    /// Deletes what profiles removed while their pages were still around left behind.
    static func deleteOrphans(of store: BrowserProfileStore) async {
        for id in store.orphans(among: await WKWebsiteDataStore.allDataStoreIdentifiers) {
            try? await WKWebsiteDataStore.remove(forIdentifier: id)
        }
    }
}

/// What a browser's profile chip offers: its machine's default, or one of its own.
struct BrowserProfileMenu {
    /// Whose default it follows unless it has one of its own, such as "Studio's" or "This Mac's".
    let owner: String
    /// The default it follows.
    let inherited: BrowserProfile
    let profiles: [BrowserProfile]
    /// Its own profile, if it has one.
    let choice: String?
    /// Nil where it can't have one of its own, as in the overview, which follows This Mac.
    let choose: ((String?) -> Void)?
}

/// The profile a browser's pages use, at the left of its address field. Its menu chooses another.
struct BrowserProfileChip: View {
    let profile: BrowserProfile
    let menu: BrowserProfileMenu
    var compact = false
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general.rawValue

    var body: some View {
        Menu {
            BrowserProfileChoices(menu: menu, separated: true)
            Button("Browser Profiles…") {
                settingsTab = SettingsView.Tab.browser.rawValue
                openSettings()
            }
        } label: {
            Text(compact ? "◐" : "◐ \(profile.name)").font(Theme.mono(10.5, .semibold)).lineLimit(1)
                .frame(maxWidth: 120)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(Theme.cyan)
        .foregroundStyle(Theme.cyan)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.cyan.opacity(0.45), lineWidth: 1))
        .help(help)
        .accessibilityLabel("Browser profile: \(profile.name)")
    }

    private var help: String {
        let source = menu.choice == nil ? "\(menu.owner) default" : "chosen here"
        let action = menu.choose == nil ? "Each machine's default is in Settings → Browser." : "Click to choose another."
        return "Pages here use the \(profile.name) profile's cookies and sign-ins (\(source)). \(action)"
    }
}

/// The profiles a browser can use, checked where it is: its machine's default, or one of its own.
/// Nothing where it can't have its own.
struct BrowserProfileChoices: View {
    let menu: BrowserProfileMenu
    /// Ends with a separator, before what follows in the same menu.
    var separated = false

    var body: some View {
        if let choose = menu.choose {
            Toggle("\(menu.owner) default (\(menu.inherited.name))", isOn: Binding { menu.choice == nil } set: { if $0 { choose(nil) } })
            Divider()
            ForEach(menu.profiles) { profile in
                Toggle(profile.name, isOn: Binding { menu.choice == profile.id } set: { if $0 { choose(profile.id) } })
            }
            if separated { Divider() }
        }
    }
}

/// A session's browser profile, in its menu in the queue.
struct BrowserProfileSubmenu: View {
    let menu: BrowserProfileMenu

    var body: some View {
        Menu("Browser Profile") { BrowserProfileChoices(menu: menu) }
    }
}

/// Settings → Browser: the profiles, and each machine's default. Sessions and Compass choose
/// another from their own browsers.
struct BrowserSettings: View {
    @Bindable var model: AppModel
    @ViewState<BrowserProfile?> private var removing: BrowserProfile? = nil

    private var store: BrowserProfileStore { model.browserProfiles }

    var body: some View {
        Form {
            Section {
                Text("Each profile keeps its own cookies, sign-ins and website data. Give a machine a default profile for the accounts you use there, such as Personal for side projects, and its sessions' browsers sign in to GitHub, claude.ai and the rest with those accounts. The first profile, \(store.standard.name), holds the sign-ins made before there were profiles.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Profiles") {
                ForEach(store.profiles) { profile in
                    ProfileRow(profile: profile, store: store, usage: usage(of: profile)) { removing = profile }
                }
                Button { store.add() } label: { Label("Add Profile", systemImage: "plus") }
            }
            Section("Default profile of each machine") {
                ForEach(model.cluster.machines) { state in
                    Picker(selection: Binding { store.profile(forMachine: state.id).id } set: { store.setProfile($0, forMachine: state.id) }) {
                        ForEach(store.profiles) { Text($0.name).tag($0.id) }
                    } label: {
                        Label(state.machine.isLocal ? "This Mac" : state.machine.name,
                              systemImage: state.machine.isLocal ? "laptopcomputer" : "server.rack")
                    }
                }
                Text("Each session's browser starts with its machine's default. Any session can use another from ◐ at the left of its address field, or from its menu in the queue, and so can Compass, which starts with This Mac's. When a machine's default changes, the tabs of its sessions that follow it move to the new one and load again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(removing?.name ?? "profile")?",
                            isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
                            titleVisibility: .visible, presenting: removing) { profile in
            Button("Remove Profile", role: .destructive) { model.removeBrowserProfile(profile) }
        } message: { profile in
            Text("Its cookies, sign-ins and website data are deleted. Machines with it as their default go back to \(store.standard.name), and sessions that chose it to their machine's default; their tabs load again there.")
        }
    }

    /// The machines it is the default of, such as "default of This Mac".
    private func usage(of profile: BrowserProfile) -> String {
        let names = model.cluster.machines.filter { store.profile(forMachine: $0.id).id == profile.id }
            .map { $0.machine.isLocal ? "This Mac" : $0.machine.name }
        switch names.count {
        case 0: return ""
        case 1: return "default of \(names[0])"
        default: return "default of \(names.count) machines"
        }
    }
}

private struct ProfileRow: View {
    let profile: BrowserProfile
    let store: BrowserProfileStore
    let usage: String
    let remove: () -> Void
    @ViewState<String> private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $name, prompt: Text("Name"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { if !focused { commit() } }
            Text(usage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if profile.isDefault {
                Image(systemName: "lock").foregroundStyle(.secondary)
                    .help("Holds the sign-ins made before there were profiles. It can be renamed, not removed.")
            } else {
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                    .help("Remove this profile and delete its cookies, sign-ins and website data…")
            }
        }
        .onAppear { name = profile.name }
        .onChange(of: profile.name) { name = profile.name }
    }

    /// A name that is empty or another profile's goes back to the one it had.
    private func commit() {
        if !store.rename(profile.id, to: name) { name = profile.name }
    }
}
