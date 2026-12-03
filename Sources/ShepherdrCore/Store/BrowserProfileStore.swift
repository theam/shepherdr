import Foundation
import Observation

/// A set of cookies, sign-ins and website data for Shepherdr's browsers, such as Work or Personal.
/// Each machine's sessions use one, and a session can use another.
public struct BrowserProfile: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The profile the browsers used before there were profiles, with the sign-ins made then.
    public static let defaultID = "default"
    public static let standard = BrowserProfile(id: defaultID, name: "Default")

    public var isDefault: Bool { id == Self.defaultID }

    /// The identifier of its own WebKit data store; none for the default profile, which keeps
    /// WebKit's default store.
    public var storeID: UUID? { isDefault ? nil : UUID(uuidString: id) }
}

/// The browser profiles, each machine's default, and the one Compass chose. Device-local preferences,
/// like priorities.
/// A session's own choice is kept with its tabs, in `SessionStateStore`.
@MainActor @Observable
public final class BrowserProfileStore {
    /// The default profile first, then the others in the order they were added.
    public private(set) var profiles: [BrowserProfile]
    /// Each machine's default profile, by machine ID. Machines not listed use the first profile.
    public private(set) var machines: [String: String]
    /// The profile Compass's browser uses instead of this Mac's default, if you chose one from its browser.
    public private(set) var compass: String?
    /// Called after every change, to move browsers to the profiles they should use now.
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    static let storageKey = "browserProfiles.v1"
    private static let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private struct Record: Codable {
        var profiles: [BrowserProfile]
        var machines: [String: String]
        var compass: String?
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let record = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        var ids = Set<String>()
        // Only ids WebKit can use: the default's, or a UUID other than all zeros, which it refuses.
        let saved = (record?.profiles ?? []).filter { profile in
            (profile.isDefault || profile.storeID.map { $0 != Self.zero } == true) && ids.insert(profile.id).inserted
        }
        let standard = saved.first(where: \.isDefault) ?? .standard
        let profiles = [standard] + saved.filter { !$0.isDefault }
        self.profiles = profiles
        let known = Set(profiles.map(\.id))
        machines = (record?.machines ?? [:]).filter { known.contains($0.value) && $0.value != BrowserProfile.defaultID }
        compass = record?.compass.flatMap { known.contains($0) ? $0 : nil }
    }

    /// The default profile, under the name you gave it.
    public var standard: BrowserProfile { profiles[0] }

    /// Whether there is more than one profile to choose from.
    public var hasChoice: Bool { profiles.count > 1 }

    /// The profile with that id, if it still exists.
    public func profile(_ id: String?) -> BrowserProfile? {
        id.flatMap { id in profiles.first { $0.id == id } }
    }

    /// A machine's default: the profile its sessions use unless one chose another.
    public func profile(forMachine machineID: String) -> BrowserProfile {
        profile(machines[machineID]) ?? standard
    }

    /// The profile a browser uses: the one chosen for it, if it still exists, else its machine's default.
    public func resolve(choice: String?, machineID: String) -> BrowserProfile {
        profile(choice) ?? profile(forMachine: machineID)
    }

    /// The profile Compass's browser uses: the one chosen for it, else this Mac's.
    public var compassProfile: BrowserProfile { resolve(choice: compass, machineID: Machine.local.id) }

    /// Adds a profile with a name of its own, such as Profile 2, and returns it.
    @discardableResult
    public func add(named name: String? = nil) -> BrowserProfile {
        let base = name.map(Self.clean).flatMap { $0.isEmpty ? nil : $0 } ?? "Profile \(profiles.count + 1)"
        let profile = BrowserProfile(id: UUID().uuidString, name: unique(base))
        profiles.append(profile)
        changed()
        return profile
    }

    /// Renames a profile. An empty name, or one another profile has, leaves it as it was.
    @discardableResult
    public func rename(_ id: String, to name: String) -> Bool {
        let name = Self.clean(name)
        guard let index = profiles.firstIndex(where: { $0.id == id }), !name.isEmpty,
              !profiles.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) else { return false }
        guard profiles[index].name != name else { return true }
        profiles[index].name = name
        changed()
        return true
    }

    /// Removes a profile other than the default. Machines and Compass that used it go back to the default
    /// and this Mac's, and sessions that chose it to their machine's.
    @discardableResult
    public func remove(_ id: String) -> BrowserProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == id }), !profiles[index].isDefault else { return nil }
        let removed = profiles.remove(at: index)
        machines = machines.filter { $0.value != id }
        if compass == id { compass = nil }
        changed()
        return removed
    }

    /// Sets a machine's default profile; nil or the first profile's id means the first profile.
    public func setProfile(_ id: String?, forMachine machineID: String) {
        let value = profile(id).flatMap { $0.isDefault ? nil : $0.id }
        guard machines[machineID] != value else { return }
        machines[machineID] = value
        changed()
    }

    /// Sets the profile Compass's browser uses; nil means this Mac's.
    public func setCompassProfile(_ id: String?) {
        let value = profile(id)?.id
        guard compass != value else { return }
        compass = value
        changed()
    }

    /// WebKit data stores that belong to no profile any more, such as one whose profile was removed
    /// while a page still held it.
    public func orphans(among identifiers: [UUID]) -> [UUID] {
        let used = Set(profiles.compactMap(\.storeID))
        return identifiers.filter { !used.contains($0) }
    }

    private func unique(_ base: String) -> String {
        let taken = Set(profiles.map { $0.name.lowercased() })
        var name = base
        var number = 2
        while taken.contains(name.lowercased()) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    /// One line of text without surrounding spaces.
    static func clean(_ name: String) -> String {
        String(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
            .trimmingCharacters(in: .whitespaces)
    }

    private func changed() {
        let record = Record(profiles: profiles, machines: machines, compass: compass)
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.storageKey) }
        onChange?()
    }
}
