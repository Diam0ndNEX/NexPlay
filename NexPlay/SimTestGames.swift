// NexPlay 9.7.1: test games in Simulator builds (MobAI sessions, tools/sim/build_sim.sh).
#if targetEnvironment(simulator)
import Foundation

/// build_sim.sh copies small generated games (tools/sim/make_test_games.sh) into Documents/NexPlayTestGames before
/// MobAI shares the simulator. They are imported once, at the first launch, through the normal bulk import, so the
/// test covers the import pipeline too. A hidden marker file stops a second import.
@MainActor
enum SimTestGames {
    static func importPending(into store: LibraryStore) async {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = docs.appendingPathComponent("NexPlayTestGames", isDirectory: true)
        guard fm.fileExists(atPath: folder.path) else { return }
        let marker = folder.appendingPathComponent(".imported")
        guard !fm.fileExists(atPath: marker.path) else { return }
        fm.createFile(atPath: marker.path, contents: Data())
        AppLog.log("simulator: importing the test games in Documents/NexPlayTestGames")
        await store.importFolderOfGames(folder)
    }

    /// 9.7.4: `-NexAutoPlay <game uuid>` (launch argument, tools/sim/autotest.sh) starts that game at launch. Play links
    /// opened with simctl stop at the system's "Open in NexPlay?" prompt, which nothing in the run can answer.
    static var autoPlayID: UUID? {
        UserDefaults.standard.string(forKey: "NexAutoPlay").flatMap { UUID(uuidString: $0) }
    }
}
#endif
