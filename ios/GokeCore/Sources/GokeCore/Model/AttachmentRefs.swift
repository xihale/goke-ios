import Foundation
import GokeCoreModel

/// Reference counting and orphan detection across both `Course` and `GokeTask` records.
/// Matches Android `AttachmentRefs.kt` so local/remote cleanup never deletes files still
/// referenced by another course slot or task.
public enum AttachmentRefs {
    /// Counts how many records across `snapshot.courses` and `snapshot.tasks` reference each safe attachment filename.
    public static func referenceCounts(
        in snapshot: AppSnapshot,
        includeDeleted: Bool = false
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for course in snapshot.courses {
            if !includeDeleted && course.deletedAt != nil { continue }
            for attachment in course.attachments where attachment.hasSafeFileName {
                counts[attachment.file, default: 0] += 1
            }
        }
        for task in snapshot.tasks {
            if !includeDeleted && task.deletedAt != nil { continue }
            for attachment in task.attachments where attachment.hasSafeFileName {
                counts[attachment.file, default: 0] += 1
            }
        }
        return counts
    }

    /// Returns all safe attachment filenames referenced by courses or tasks in `snapshot`.
    public static func referencedFileNames(
        in snapshot: AppSnapshot,
        includeDeleted: Bool = false
    ) -> Set<String> {
        Set(referenceCounts(in: snapshot, includeDeleted: includeDeleted).keys)
    }

    /// Computes safe filenames in `storedFiles` that have zero references in `snapshot` and are not in `extraKeep`.
    public static func orphanFileNames(
        storedFiles: Set<String>,
        snapshot: AppSnapshot,
        extraKeep: Set<String> = [],
        includeDeleted: Bool = false
    ) -> Set<String> {
        let referenced = referencedFileNames(in: snapshot, includeDeleted: includeDeleted)
        var orphans = Set<String>()
        for fileName in storedFiles where Attachment.isSafeFileName(fileName) {
            if !referenced.contains(fileName) && !extraKeep.contains(fileName) {
                orphans.insert(fileName)
            }
        }
        return orphans
    }
}
