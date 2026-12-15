import Foundation
import Testing
import WhoNeedsSleepCore

/// The Settings window's saves re-read the stored value first (#19, D19-10):
/// one that has turned unreadable, or that changed in any way since the
/// window read it, isn't written over. The window reloads and shows what's
/// stored now, so only a confirmed Reset to Defaults… replaces an unreadable
/// value, and a hand edit made while the window was open survives.
@Suite("Settings saves")
struct SettingsSaveTests {
    private static let junk = Data("not json".utf8)

    private func storeHolding(_ data: Data?, forKey key: String) -> InMemorySettingsStore {
        let store = InMemorySettingsStore()
        store.set(data, forKey: key)
        return store
    }

    // MARK: Safety settings

    @Test("a safety save over an unreadable stored value is refused and writes nothing")
    func safetySaveRefusedOverUnreadable() {
        let store = storeHolding(Self.junk, forKey: SafetySettings.key)
        let loaded = StoredSettingVersion.read(SafetySettings.key, in: store)

        #expect(throws: StoredSettingUnreadable.self) { try SafetySettings.save(.defaults, in: store, over: loaded) }
        #expect(store.object(forKey: SafetySettings.key) as? Data == Self.junk)
    }

    @Test("a safety save over nothing stored, or a readable value, writes it when nothing changed since loading")
    func safetySaveWrites() throws {
        var settings = SafetySettings.defaults
        settings.batteryFloor = 30
        let store = InMemorySettingsStore()

        try SafetySettings.save(settings, in: store, over: StoredSettingVersion.read(SafetySettings.key, in: store))
        #expect(try SafetySettings.stored(in: store) == settings)

        settings.batteryFloor = 40
        try SafetySettings.save(settings, in: store, over: StoredSettingVersion.read(SafetySettings.key, in: store))
        #expect(try SafetySettings.stored(in: store) == settings)
    }

    @Test("a safety save is refused, writing nothing, when the stored value changed since the window loaded it")
    func safetySaveRefusedWhenChanged() throws {
        let store = InMemorySettingsStore()
        let loaded = StoredSettingVersion.read(SafetySettings.key, in: store)
        var handEdit = SafetySettings.defaults
        handEdit.batteryCap = 3600
        try SafetySettings.store(handEdit, in: store)

        var fromWindow = SafetySettings.defaults
        fromWindow.batteryFloor = 30
        #expect(throws: StoredSettingChanged.self) { try SafetySettings.save(fromWindow, in: store, over: loaded) }
        #expect(try SafetySettings.stored(in: store) == handEdit)
    }

    @Test("a safety save out of bounds over a readable value is still refused")
    func safetySaveOutOfBounds() {
        var settings = SafetySettings.defaults
        settings.batteryFloor = 0
        let store = InMemorySettingsStore()

        #expect(throws: SafetySettings.OutOfBounds.self) {
            try SafetySettings.save(settings, in: store, over: StoredSettingVersion.read(SafetySettings.key, in: store))
        }
    }

    // MARK: Override durations

    @Test("an override-durations save over an unreadable stored value is refused and writes nothing")
    func overrideSaveRefusedOverUnreadable() throws {
        let store = storeHolding(Data("[0,2,4]".utf8), forKey: OverrideDurations.key)
        let loaded = StoredSettingVersion.read(OverrideDurations.key, in: store)

        #expect(throws: StoredSettingUnreadable.self) { try OverrideDurations.save([1, 2, 4], in: store, over: loaded) }
        #expect(store.object(forKey: OverrideDurations.key) as? Data == Data("[0,2,4]".utf8))

        let empty = InMemorySettingsStore()
        try OverrideDurations.save([3, 6, 9], in: empty, over: StoredSettingVersion.read(OverrideDurations.key, in: empty))
        #expect(try OverrideDurations.stored(in: empty) == [3, 6, 9])
    }

    @Test("an override-durations save is refused, writing nothing, when the stored slots changed since loading")
    func overrideSaveRefusedWhenChanged() throws {
        let store = InMemorySettingsStore()
        try OverrideDurations.store([1, 2, 4], in: store)
        let loaded = StoredSettingVersion.read(OverrideDurations.key, in: store)
        try OverrideDurations.store([8, 12, 24], in: store)

        #expect(throws: StoredSettingChanged.self) { try OverrideDurations.save([1, 2, 6], in: store, over: loaded) }
        #expect(try OverrideDurations.stored(in: store) == [8, 12, 24])
    }

    // MARK: Watched agents

    @Test("a watched-agent save over an unreadable stored list is refused and writes nothing")
    func agentSaveRefusedOverUnreadable() throws {
        let store = storeHolding(Self.junk, forKey: WatchedAgentSettings.key)
        let loaded = StoredSettingVersion.read(WatchedAgentSettings.key, in: store)
        let rows = [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn)]

        #expect(throws: StoredSettingUnreadable.self) { try WatchedAgentSettings.save(rows: rows, in: store, over: loaded) }
        #expect(store.object(forKey: WatchedAgentSettings.key) as? Data == Self.junk)

        let empty = InMemorySettingsStore()
        try WatchedAgentSettings.save(
            rows: rows, in: empty, over: StoredSettingVersion.read(WatchedAgentSettings.key, in: empty))
        #expect(try WatchedAgentSettings.watchedAgents(in: empty) == [.codex])
    }

    @Test("a window opened over nothing stored doesn't drop a full definition added by hand meanwhile")
    func agentSaveRefusedWhenChanged() throws {
        let store = InMemorySettingsStore()
        let loaded = StoredSettingVersion.read(WatchedAgentSettings.key, in: store)
        var rows = try WatchedAgentSettings.rows(in: store)
        var handEdited = WatchedAgent.codex
        handEdited.commandSignature = .namedCommands(commands: [])
        try WatchedAgentSettings.store([handEdited], in: store)

        rows[0].holdOff = 120
        #expect(throws: StoredSettingChanged.self) { try WatchedAgentSettings.save(rows: rows, in: store, over: loaded) }
        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [handEdited])
    }

    // MARK: Version

    @Test("a version tells nothing stored, a value, and a different value apart")
    func versionsCompare() {
        let store = InMemorySettingsStore()
        let nothing = StoredSettingVersion.read("key", in: store)
        store.set(Data("[1,2,4]".utf8), forKey: "key")
        let first = StoredSettingVersion.read("key", in: store)
        store.set(Data("[1,2,5]".utf8), forKey: "key")
        let second = StoredSettingVersion.read("key", in: store)
        store.set("not data", forKey: "key")
        let notData = StoredSettingVersion.read("key", in: store)

        #expect(nothing != first)
        #expect(first != second)
        #expect(notData != nothing)
        #expect(first == StoredSettingVersion.read("key", in: storeHolding(Data("[1,2,4]".utf8), forKey: "key")))
    }
}
