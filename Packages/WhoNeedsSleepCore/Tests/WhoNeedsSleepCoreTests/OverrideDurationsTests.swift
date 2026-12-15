import Foundation
import Testing
import WhoNeedsSleepCore

/// The menu's three Keep Awake Manually slots, each a whole number of hours
/// set in Settings (#19, D19-6, D19-9).
@Suite("Override durations")
struct OverrideDurationsTests {
    @Test("with nothing stored, the slots are 1, 2 and 4 hours")
    func defaultsWhenUnset() throws {
        #expect(try OverrideDurations.stored(in: InMemorySettingsStore()) == [1, 2, 4])
        #expect(OverrideDurations.defaults == [1, 2, 4])
    }

    @Test("stored slots are read, as JSON hours under overrideDurations")
    func storedSlotsAreRead() throws {
        let store = InMemorySettingsStore()
        store.set(Data("[3,8,24]".utf8), forKey: "overrideDurations")

        #expect(try OverrideDurations.stored(in: store) == [3, 8, 24])
    }

    @Test("slots of 1 and 24 hours are read; 0 and 25 are unreadable")
    func bounds() throws {
        let store = InMemorySettingsStore()
        store.set(Data("[1,1,24]".utf8), forKey: OverrideDurations.key)
        #expect(try OverrideDurations.stored(in: store) == [1, 1, 24])
        #expect(OverrideDurations.hourRange == 1...24)

        for json in ["[0,2,4]", "[1,2,25]"] {
            store.set(Data(json.utf8), forKey: OverrideDurations.key)
            #expect(throws: OverrideDurations.Unreadable.self) { try OverrideDurations.stored(in: store) }
        }
    }

    @Test("anything but three whole hours is unreadable, not the defaults", arguments: [
        "not json", "[1,2]", "[1,2,4,8]", "[]", "[1.5,2,4]", #"["1h",2,4]"#,
    ])
    func malformedIsUnreadable(json: String) {
        let store = InMemorySettingsStore()
        store.set(Data(json.utf8), forKey: OverrideDurations.key)

        #expect(throws: OverrideDurations.Unreadable.self) { try OverrideDurations.stored(in: store) }
    }

    @Test("a stored value that isn't data is unreadable")
    func nonDataIsUnreadable() {
        let store = InMemorySettingsStore()
        store.set([1, 2, 4], forKey: OverrideDurations.key)

        #expect(throws: OverrideDurations.Unreadable.self) { try OverrideDurations.stored(in: store) }
    }

    @Test("storing slots writes them for the next read")
    func storeRoundTrips() throws {
        let store = InMemorySettingsStore()

        try OverrideDurations.store([6, 2, 12], in: store)

        #expect(try OverrideDurations.stored(in: store) == [6, 2, 12])
    }

    @Test("storing slots out of bounds, or not three, is refused and writes nothing", arguments: [
        [0, 2, 4], [1, 2, 25], [1, 2],
    ])
    func storingOutOfBoundsIsRefused(hours: [Int]) {
        let store = InMemorySettingsStore()

        #expect(throws: OverrideDurations.OutOfBounds.self) { try OverrideDurations.store(hours, in: store) }
        #expect(store.object(forKey: OverrideDurations.key) == nil)
    }

    @Test("the menu shows the slots sorted, without duplicates")
    func menuHoursAreSortedAndUnique() {
        #expect(OverrideDurations.menuHours([4, 1, 4]) == [1, 4])
        #expect(OverrideDurations.menuHours([24, 2, 1]) == [1, 2, 24])
    }

    @Test("the menu offers no timed slot when the stored slots can't be read")
    func menuWhenUnreadable() {
        let store = InMemorySettingsStore()
        store.set(Data("[0,2,4]".utf8), forKey: OverrideDurations.key)

        #expect(OverrideDurations.menu(in: store) == .unreadable)
        #expect(OverrideDurations.menu(in: InMemorySettingsStore()) == .hours([1, 2, 4]))
    }
}
