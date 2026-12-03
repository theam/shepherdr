import Foundation
import Testing
@testable import ShepherdrCore

@MainActor
struct BrowserProfileTests {
    private func defaults() -> UserDefaults {
        let name = "browser-profiles-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let studio = "remote:studio"
    private let session = Agent.ID(machineID: "remote:studio", terminalID: "term_api")

    @Test func theBrowsersStartWithTheDefaultProfileForEveryMachine() {
        let store = BrowserProfileStore(defaults: defaults())
        #expect(store.profiles == [.standard])
        #expect(!store.hasChoice)
        // The default keeps WebKit's default store, with the sign-ins made before there were profiles.
        #expect(store.standard.storeID == nil)
        #expect(store.profile(forMachine: studio) == .standard)
        #expect(store.resolve(choice: nil, machineID: Machine.local.id) == .standard)
        #expect(store.compassProfile == .standard)
    }

    @Test func eachMachineUsesItsProfileAndASessionCanChooseAnother() {
        let store = BrowserProfileStore(defaults: defaults())
        store.rename(BrowserProfile.defaultID, to: "Work")
        let personal = store.add(named: "Personal")
        store.setProfile(personal.id, forMachine: studio)

        #expect(store.profile(forMachine: studio) == personal)
        #expect(store.profile(forMachine: Machine.local.id).name == "Work")
        // A session follows its machine unless it chose another profile.
        #expect(store.resolve(choice: nil, machineID: studio) == personal)
        #expect(store.resolve(choice: BrowserProfile.defaultID, machineID: studio).name == "Work")
        #expect(store.resolve(choice: personal.id, machineID: Machine.local.id) == personal)
        // A profile that no longer exists is no choice.
        #expect(store.resolve(choice: UUID().uuidString, machineID: studio) == personal)
    }

    @Test func compassFollowsThisMacUnlessItHasItsOwn() {
        let store = BrowserProfileStore(defaults: defaults())
        let personal = store.add(named: "Personal")
        store.setProfile(personal.id, forMachine: Machine.local.id)
        #expect(store.compassProfile == personal)
        store.setCompassProfile(BrowserProfile.defaultID)
        #expect(store.compassProfile == .standard)
        store.setCompassProfile(nil)
        #expect(store.compassProfile == personal)
    }

    @Test func newProfilesGetIdentifiersOfTheirOwnAndNamesNoOtherHas() {
        let store = BrowserProfileStore(defaults: defaults())
        let first = store.add()
        let second = store.add(named: "  Personal\n")
        let third = store.add(named: "personal")
        #expect(first.name == "Profile 2")
        #expect(second.name == "Personal")
        #expect(third.name == "personal 2")
        #expect(Set([first.storeID, second.storeID, third.storeID]).count == 3)
        #expect([first, second, third].allSatisfy { $0.storeID != nil })

        // Renaming keeps names apart and never empties one.
        #expect(!store.rename(first.id, to: "PERSONAL"))
        #expect(!store.rename(first.id, to: "   "))
        #expect(store.rename(first.id, to: "Side projects"))
        #expect(store.profiles.map(\.name) == ["Default", "Side projects", "Personal", "personal 2"])
    }

    @Test func removingAProfileSendsItsMachinesAndCompassBackToTheDefault() {
        let store = BrowserProfileStore(defaults: defaults())
        let personal = store.add(named: "Personal")
        store.setProfile(personal.id, forMachine: studio)
        store.setCompassProfile(personal.id)
        var changes = 0
        store.onChange = { changes += 1 }

        #expect(store.remove(BrowserProfile.defaultID) == nil)
        #expect(store.remove(personal.id) == personal)
        #expect(changes == 1)
        #expect(store.profiles == [.standard])
        #expect(store.machines.isEmpty)
        #expect(store.compass == nil)
        #expect(store.profile(forMachine: studio) == .standard)
    }

    @Test func profilesAndTheirMachinesAreSaved() {
        let saved = defaults()
        let store = BrowserProfileStore(defaults: saved)
        store.rename(BrowserProfile.defaultID, to: "Work")
        let personal = store.add(named: "Personal")
        store.setProfile(personal.id, forMachine: studio)
        store.setProfile(BrowserProfile.defaultID, forMachine: Machine.local.id)
        store.setCompassProfile(personal.id)

        let again = BrowserProfileStore(defaults: saved)
        #expect(again.profiles == store.profiles)
        // Machines on the default aren't listed: they follow it whatever it's called.
        #expect(again.machines == [studio: personal.id])
        #expect(again.compass == personal.id)
    }

    @Test func savedProfilesWebKitCantUseAreDropped() throws {
        let saved = defaults()
        let json = """
        {"profiles":[{"id":"00000000-0000-0000-0000-000000000000","name":"Zero"},{"id":"not-a-uuid","name":"Odd"},
        {"id":"6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F","name":"Personal"},{"id":"6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F","name":"Again"}],
        "machines":{"remote:studio":"not-a-uuid","remote:box":"6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F"},"compass":"gone"}
        """
        saved.set(Data(json.utf8), forKey: BrowserProfileStore.storageKey)
        let store = BrowserProfileStore(defaults: saved)
        // The default comes back first even when the record lacks it.
        #expect(store.profiles.map(\.name) == ["Default", "Personal"])
        #expect(store.machines == ["remote:box": "6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F"])
        #expect(store.compass == nil)
    }

    @Test func dataStoresNoProfileUsesAreOrphans() {
        let store = BrowserProfileStore(defaults: defaults())
        let personal = store.add(named: "Personal")
        let removed = store.add(named: "Old")
        store.remove(removed.id)
        let stray = UUID()
        let found = [personal.storeID!, removed.storeID!, stray]
        #expect(Set(store.orphans(among: found)) == [removed.storeID!, stray])
    }

    @Test func aSessionKeepsItsProfileWithItsTabsAndAcrossHerdrRestarts() {
        let saved = defaults()
        let states = SessionStateStore(defaults: saved)
        var state = SessionStateStore.State()
        state.browserProfile = "6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F"
        // A choice alone is worth keeping.
        states.set(state, for: session)
        #expect(SessionStateStore(defaults: saved).state(for: session).browserProfile == state.browserProfile)

        let moved = Agent.ID(machineID: session.machineID, terminalID: "term_new")
        states.rebind([session: moved])
        #expect(states.state(for: moved).browserProfile == state.browserProfile)

        // Removing the profile sends the session back to its machine's.
        states.forgetBrowserProfile("6B1D2E3F-1A2B-4C3D-8E9F-0A1B2C3D4E5F")
        #expect(states.state(for: moved) == SessionStateStore.State())
        #expect(SessionStateStore(defaults: saved).state(for: moved) == SessionStateStore.State())
    }

    @Test func statesSavedBeforeProfilesStillLoad() throws {
        let saved = defaults()
        let json = """
        [{"session":{"machineID":"remote:studio","terminalID":"term_api"},
          "state":{"tabs":["https://github.com/theam/shepherdr"],"selectedTab":0,"showsBrowser":true,"showsEditor":false,"resources":[]}}]
        """
        saved.set(Data(json.utf8), forKey: SessionStateStore.storageKey)
        let state = SessionStateStore(defaults: saved).state(for: session)
        #expect(state.tabs == [URL(string: "https://github.com/theam/shepherdr")!])
        #expect(state.browserProfile == nil)
    }
}
