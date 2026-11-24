import Foundation
import Testing
@testable import WhoNeedsSleepCore

/// The ProcessTree seam (#43): parent links in one snapshot in, descendants
/// out. Pure: no process is started and no system call is made.
@Suite("Process tree")
struct ProcessTreeTests {
    private static func record(_ pid: Int32, parent: Int32) -> ProcessRecord {
        ProcessRecord(
            pid: pid, parentPID: parent, startTime: Date(timeIntervalSince1970: 0),
            executablePath: "/bin/test", arguments: [])
    }

    @Test("a tree without a cycle lists every descendant once and leaves out the root")
    func acyclicTreeListsEachDescendantOnce() {
        let tree = ProcessTree([
            Self.record(1, parent: 0), Self.record(2, parent: 1), Self.record(3, parent: 1),
            Self.record(4, parent: 2),
        ])

        #expect(Set(tree.descendants(of: 1)) == [2, 3, 4])
        #expect(tree.descendants(of: 1).count == 3)
        #expect(tree.family(of: 1).map(\.pid).sorted() == [1, 2, 3, 4])
    }

    @Test("a parent cycle makes descendants return, listing each pid at most once")
    func cyclicTreeReturnsEachPidOnce() {
        // 100 -> 101 -> 102 -> 100 is a parent cycle, with 103 as an extra
        // child of 100. A walk from 100 reaches 100 again.
        let tree = ProcessTree([
            Self.record(100, parent: 102), Self.record(101, parent: 100),
            Self.record(102, parent: 101), Self.record(103, parent: 100),
        ])

        let descendants = tree.descendants(of: 100)
        #expect(descendants.count == Set(descendants).count)
        #expect(Set(descendants) == [101, 102, 103])
        #expect(!descendants.contains(100))

        let family = tree.family(of: 100).map(\.pid)
        #expect(family.count == Set(family).count)
        #expect(Set(family) == [100, 101, 102, 103])
    }
}
