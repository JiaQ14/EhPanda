import Foundation
import Observation
import os

// A single session across windows. Never restore private mode or a private session's
// pending writes after termination. Reducers, cache workers and logging run off-main.
@MainActor @Observable
final class BrowsingSession {
    static let shared = BrowsingSession()
    nonisolated private static let epoch = OSAllocatedUnfairLock(initialState: 0)

    // Unlike recordingID, this also distinguishes two separate private sessions.
    nonisolated static var snapshot: (generation: Int, recordingID: Int?) {
        epoch.withLock { ($0, $0.isMultiple(of: 2) ? $0 : nil) }
    }

    nonisolated static var recordingID: Int? { snapshot.recordingID }

    nonisolated static func canRecord(_ id: Int?) -> Bool {
        id != nil && id == recordingID
    }

    private init() {}

    // Observe session changes even if two toggles coalesce into one SwiftUI update.
    var generation: Int {
        _ = isPrivate
        return Self.snapshot.generation
    }

    var isPrivate = false {
        didSet {
            guard isPrivate != oldValue else { return }
            if isPrivate { ReadingStatistics.shared.pause() }
            Self.epoch.withLock { $0 &+= 1 }
        }
    }
}
