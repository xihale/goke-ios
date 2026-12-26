import Foundation
import GokeCoreModel

/// Deterministic LWW merge result between a local snapshot (+ pending purge tombstones)
/// and a remote WebDAV snapshot. Matches Android `MergeResult`.
public struct MergeResult: Sendable, Equatable {
    public let mergedSnapshot: AppSnapshot
    public let toApplyLocally: [Record]
    public let pulledCount: Int
    public let pushedCount: Int
    public let conflictCount: Int
    public let remoteNeedsUpdate: Bool
    public let discardPristineLocal: Bool

    public init(
        mergedSnapshot: AppSnapshot,
        toApplyLocally: [Record],
        pulledCount: Int,
        pushedCount: Int,
        conflictCount: Int,
        remoteNeedsUpdate: Bool,
        discardPristineLocal: Bool = false
    ) {
        self.mergedSnapshot = mergedSnapshot
        self.toApplyLocally = toApplyLocally
        self.pulledCount = pulledCount
        self.pushedCount = pushedCount
        self.conflictCount = conflictCount
        self.remoteNeedsUpdate = remoteNeedsUpdate
        self.discardPristineLocal = discardPristineLocal
    }
}

/// Per-record Last-Write-Wins (LWW) merger with soft-delete (`deletedAt`) and `purged` tombstone support.
/// Semantics match Android `SnapshotMerger.kt` 1:1.
public enum SnapshotMerger {
    public static func merge(
        local: AppSnapshot,
        remote: AppSnapshot?,
        localPurged: [Record] = []
    ) -> MergeResult {
        guard let remote else {
            let combined = combineLocalAndPurged(local: local, localPurged: localPurged)
            let merged = buildSnapshot(records: combined.values)
            return MergeResult(
                mergedSnapshot: merged,
                toApplyLocally: [],
                pulledCount: 0,
                pushedCount: combined.count,
                conflictCount: 0,
                remoteNeedsUpdate: true
            )
        }

        let remoteRecords = remote.allRecords()
        let pristineLocal =
            isPristineDefaultLocal(local: local, localPurged: localPurged)
            && remote.semesters.contains(where: { $0.deletedAt == nil })
        if pristineLocal {
            return MergeResult(
                mergedSnapshot: remote,
                toApplyLocally: remoteRecords,
                pulledCount: remoteRecords.count,
                pushedCount: 0,
                conflictCount: 0,
                remoteNeedsUpdate: false,
                discardPristineLocal: true
            )
        }

        let localMap = combineLocalAndPurged(local: local, localPurged: localPurged)
        var remoteMap: [String: Record] = [:]
        remoteMap.reserveCapacity(remoteRecords.count)
        for rec in remoteRecords {
            if let prev = remoteMap[rec.id] {
                remoteMap[rec.id] = pickWinner(local: prev, remote: rec)
            } else {
                remoteMap[rec.id] = rec
            }
        }

        var orderedIds: [String] = []
        var seenIds = Set<String>()
        for rec in local.allRecords() where seenIds.insert(rec.id).inserted {
            orderedIds.append(rec.id)
        }
        for rec in localPurged where seenIds.insert(rec.id).inserted {
            orderedIds.append(rec.id)
        }
        for rec in remoteRecords where seenIds.insert(rec.id).inserted {
            orderedIds.append(rec.id)
        }

        var mergedRecords: [Record] = []
        mergedRecords.reserveCapacity(orderedIds.count)
        var toApplyLocally: [Record] = []
        var pulled = 0
        var pushed = 0
        var conflicts = 0
        var remoteNeedsUpdate = false

        for id in orderedIds {
            let localRec = localMap[id]
            let remoteRec = remoteMap[id]
            switch (localRec, remoteRec) {
            case (let l?, nil):
                mergedRecords.append(l)
                pushed += 1
                remoteNeedsUpdate = true
            case (nil, let r?):
                mergedRecords.append(r)
                toApplyLocally.append(r)
                pulled += 1
            case (let l?, let r?):
                if l == r {
                    mergedRecords.append(l)
                } else {
                    let remoteWins = isRemoteWinner(local: l, remote: r)
                    let winner = remoteWins ? r : l
                    mergedRecords.append(winner)
                    conflicts += 1
                    if remoteWins {
                        toApplyLocally.append(r)
                        pulled += 1
                    } else {
                        pushed += 1
                        remoteNeedsUpdate = true
                    }
                }
            case (nil, nil):
                break
            }
        }

        return MergeResult(
            mergedSnapshot: buildSnapshot(records: mergedRecords),
            toApplyLocally: toApplyLocally,
            pulledCount: pulled,
            pushedCount: pushed,
            conflictCount: conflicts,
            remoteNeedsUpdate: remoteNeedsUpdate
        )
    }

    static func isRemoteWinner(local: Record, remote: Record) -> Bool {
        if remote.updatedAt > local.updatedAt {
            return true
        }
        if local.updatedAt > remote.updatedAt {
            return false
        }
        return remote.deletedAt != nil && local.deletedAt == nil
    }

    static func pickWinner(local: Record, remote: Record) -> Record {
        isRemoteWinner(local: local, remote: remote) ? remote : local
    }

    private static func combineLocalAndPurged(
        local: AppSnapshot,
        localPurged: [Record]
    ) -> [String: Record] {
        let localRecords = local.allRecords()
        var map: [String: Record] = [:]
        map.reserveCapacity(localRecords.count + localPurged.count)
        for rec in localRecords {
            map[rec.id] = rec
        }
        for purged in localPurged {
            if let existing = map[purged.id] {
                map[purged.id] = pickWinner(local: existing, remote: purged)
            } else {
                map[purged.id] = purged
            }
        }
        return map
    }

    private static func isPristineDefaultLocal(
        local: AppSnapshot,
        localPurged: [Record]
    ) -> Bool {
        localPurged.isEmpty
            && local.courses.isEmpty
            && local.exceptions.isEmpty
            && local.events.isEmpty
            && local.tasks.isEmpty
            && local.lists.isEmpty
            && local.focusSessions.isEmpty
            && local.semesters.count <= 1
    }

    private static func buildSnapshot<S: Sequence>(records: S) -> AppSnapshot where S.Element == Record {
        var semesters: [Semester] = []
        var courses: [Course] = []
        var exceptions: [CourseException] = []
        var events: [Event] = []
        var tasks: [GokeTask] = []
        var lists: [TaskList] = []
        var focusSessions: [FocusSession] = []
        for rec in records {
            switch rec {
            case .semester(let v): semesters.append(v)
            case .course(let v): courses.append(v)
            case .courseException(let v): exceptions.append(v)
            case .event(let v): events.append(v)
            case .task(let v): tasks.append(v)
            case .taskList(let v): lists.append(v)
            case .focusSession(let v): focusSessions.append(v)
            }
        }
        return AppSnapshot(
            semesters: semesters,
            courses: courses,
            exceptions: exceptions,
            events: events,
            tasks: tasks,
            lists: lists,
            focusSessions: focusSessions
        )
    }
}
