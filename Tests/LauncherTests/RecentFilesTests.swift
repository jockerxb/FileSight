import Foundation
import SearchCore
import XCTest
@testable import QianLiYan

final class RecentFilesTests: XCTestCase {
    private func withStore(_ test: (RecentFiles, UserDefaults) -> Void) {
        let name = "RecentFilesTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        test(RecentFiles(defaults: defaults), defaults)
    }

    func testMixedRecentsAndLegacyHistory() {
        withStore { _, defaults in
            defaults.set(Data(#"[{"path":"/Work/a.pdf","used":0}]"#.utf8), forKey: "filesight.recent-files.v1")
            let store = RecentFiles(defaults: defaults)
            let app = ApplicationEntry(name: "Example", path: "/Applications/Example.app", searchableText: "", searchableAliases: [])
            store.record([app.path], generation: store.generation, application: true)
            store.record(["/Work/b.pdf"], generation: store.generation)
            store.record([app.path], generation: store.generation, application: true)
            let restored = RecentFiles(defaults: defaults)
            XCTAssertEqual(restored.entries.map(\.path), [app.path, "/Work/b.pdf", "/Work/a.pdf"])
            restored.retainAuthorized(roots: [], excluded: [])
            XCTAssertEqual(restored.entries.map(\.path), [app.path])
            restored.reconcileApplications([])
            XCTAssertEqual(RecentFiles.available(restored.entries, roots: [], excluded: [], applications: [app]), [.application(app)])
            XCTAssertTrue(RecentFiles.available(restored.entries, roots: [], excluded: []).isEmpty)
            restored.reconcileApplications([ApplicationEntry(name: "Other", path: "/Applications/Other.app", searchableText: "", searchableAliases: [])])
            XCTAssertTrue(restored.entries.isEmpty)
        }
    }

    func testMixedLimitAndLateLaunch() {
        withStore { store, _ in
            store.record((1...20).map { "/file\($0)" }, generation: store.generation)
            store.record(["/A.app"], generation: store.generation, application: true)
            XCTAssertEqual(store.entries.count, 20)
            XCTAssertEqual(store.entries.last?.path, "/file19")
            store.remove(["/A.app"])
            XCTAssertEqual(store.entries.count, 19)
            let generation = store.generation
            store.clear()
            store.record(["/A.app"], generation: generation, application: true)
            store.enabled = false
            store.record(["/A.app"], generation: store.generation, application: true)
            XCTAssertTrue(store.entries.isEmpty)
        }
    }

    func testOrderLimitAndRestart() {
        withStore { store, defaults in
            let files = (0..<24).map { "/test/\($0).png" }
            store.record(files, generation: store.generation)
            XCTAssertEqual(store.entries.map(\.path), Array(files.prefix(20)))
            let now = Date(timeIntervalSince1970: 1234)
            store.record([files[7], files[7], files[1]], generation: store.generation, at: now)
            XCTAssertEqual(store.entries.count, 20)
            XCTAssertEqual(store.entries.prefix(3).map(\.path), [files[7],files[1],files[0]])
            XCTAssertEqual(store.entries.first?.used,now)
            XCTAssertEqual(RecentFiles(defaults: defaults).entries,store.entries)
        }
    }

    func testPrivacyActionsOverrideLateEvents() {
        withStore { store, defaults in
            let old = store.generation
            store.record(["/one"], generation: old)
            store.enabled = false
            store.record(["/two"], generation: store.generation)
            XCTAssertFalse(RecentFiles(defaults: defaults).enabled)
            store.enabled = true
            store.record(["/two"], generation: old)
            XCTAssertEqual(store.entries.map(\.path), ["/one"])
            let open = store.generation
            store.remove(["/one"])
            store.record(["/one"], generation: open)
            XCTAssertTrue(store.entries.isEmpty)
            let drag = store.generation
            store.record(["/two"], generation: drag)
            store.clear()
            store.record(["/two"], generation: drag)
            XCTAssertTrue(RecentFiles(defaults: defaults).entries.isEmpty)
        }
    }

    func testRemovingRootsAndExclusions() {
        withStore { store, defaults in
            let prior = store.generation
            store.record(["/Work/A.pdf","/Work2/B.pdf","/Work/Private/C.pdf","/Work/Private2/D.pdf"],generation: prior)
            store.retainAuthorized(roots: ["/Work"], excluded: ["private"])
            store.record(["/Work2/B.pdf"],generation: prior)
            XCTAssertEqual(RecentFiles(defaults: defaults).entries.map(\.path), ["/Work/A.pdf", "/Work/Private2/D.pdf"])
            store.retainAuthorized(roots: [],excluded: [])
            XCTAssertTrue(RecentFiles(defaults: defaults).entries.isEmpty)
        }
    }

    func testOnlyFilesStillAuthorizedAndPresent() throws {
        let manager = FileManager.default
        let dir = FileIndex.canonicalRoot(manager.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        let folder = dir.appendingPathComponent("excluded-demo")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: dir) }
        let good = dir.appendingPathComponent("ok.pdf")
        let hidden = folder.appendingPathComponent("private.pdf")
        let link = dir.appendingPathComponent("shortcut.pdf")
        try Data().write(to: good)
        try Data().write(to: hidden)
        try manager.createSymbolicLink(at: link, withDestinationURL: good)
        let records = [good, folder, hidden, link].map { RecentFiles.Entry(path:$0.path, used:.now) }
        XCTAssertEqual(RecentFiles.available(records,roots:[dir.path],excluded:["excluded-demo"]).map(\.path),[good.path])
        XCTAssertTrue(RecentFiles.available(records,roots:[],excluded:[]).isEmpty)
        try manager.removeItem(at:good)
        XCTAssertTrue(RecentFiles.available(records,roots:[dir.path],excluded:["excluded-demo"]).isEmpty)
    }
}
