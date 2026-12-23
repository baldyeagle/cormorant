import Foundation

/// Merging one record changed on two devices. `base` is the copy both started from: the cloud's, as
/// this device last knew it.
enum SyncMerge {
    /// `local` with the other device's changes: field by field, a field changed here keeps this
    /// device's value and any other takes the cloud's. With no `base` (the two devices never agreed on
    /// this record: a first sync), the cloud's record stands, and an order list gains this device's own.
    static func merge(base: SyncRecord?, local: SyncRecord, remote: SyncRecord, id: SyncRecordID) -> SyncRecord {
        if id.kind == .order {
            var merged = remote
            merged.fields[SyncRecord.idsField] = .array(
                list(base: base?.ids ?? [], local: local.ids, remote: remote.ids).map { .string($0.uuidString) })
            return merged
        }
        guard let base else { return remote }
        var merged = remote
        for key in Set(local.fields.keys).union(base.fields.keys) where local.fields[key] != base.fields[key] {
            merged.fields[key] = local.fields[key]
        }
        // A live folder's hides merge hide by hide: one device hiding a pull request while the other
        // lets an old hide go keeps both changes. Its stack names likewise, name by name: two devices
        // naming two stacks at once keep both.
        if id.kind == .liveFolder {
            for field in [hiddenField, stackNamesField] where local.fields[field] != base.fields[field] {
                merged.fields[field] = .array(byID(base: elements(base.fields[field]), local: elements(local.fields[field]),
                                                   remote: elements(remote.fields[field])))
            }
        }
        return merged
    }

    static let hiddenField = "hidden"
    static let stackNamesField = "stackNames"

    private static func elements(_ value: JSONValue?) -> [JSONValue] {
        if case .array(let items) = value { items } else { [] }
    }

    private static func elementID(_ value: JSONValue) -> String? {
        if case .object(let fields) = value, case .string(let id) = fields["id"] { id } else { nil }
    }

    /// The other device's elements, less what this one removed since `base`, with what it added or
    /// changed (its copy winning where both changed one).
    static func byID(base: [JSONValue], local: [JSONValue], remote: [JSONValue]) -> [JSONValue] {
        let baseByID = Dictionary(base.compactMap { v in elementID(v).map { ($0, v) } }) { a, _ in a }
        let localByID = Dictionary(local.compactMap { v in elementID(v).map { ($0, v) } }) { a, _ in a }
        let removedHere = Set(baseByID.keys).subtracting(localByID.keys)
        var result: [JSONValue] = []
        var seen = Set<String>()
        for item in remote {
            guard let id = elementID(item), !removedHere.contains(id), seen.insert(id).inserted else { continue }
            if let mine = localByID[id], mine != baseByID[id] { result.append(mine) } else { result.append(item) }
        }
        for item in local {
            guard let id = elementID(item), !seen.contains(id), baseByID[id] == nil || baseByID[id] != item else { continue }
            // Added here, or changed here while the other device removed it: kept.
            seen.insert(id)
            result.append(item)
        }
        return result
    }

    /// Merges two orderings of a list. The other device's order stands unless only this one reordered;
    /// either way what each added is put in after the item it followed there, and what each removed
    /// is gone.
    static func list(base: [UUID], local: [UUID], remote: [UUID]) -> [UUID] {
        let remoteReordered = reordered(base, remote)
        if !remoteReordered, reordered(base, local) {
            return applying(base: base, theirs: remote, onto: local)
        }
        return applying(base: base, theirs: local, onto: remote)
    }

    /// Whether the items both lists hold are in a different order.
    private static func reordered(_ old: [UUID], _ new: [UUID]) -> Bool {
        let inNew = Set(new), inOld = Set(old)
        return old.filter(inNew.contains) != new.filter(inOld.contains)
    }

    /// `mine`, minus what `theirs` removed since `base`, plus what `theirs` added.
    static func applying(base: [UUID], theirs: [UUID], onto mine: [UUID]) -> [UUID] {
        let inBase = Set(base), inTheirs = Set(theirs)
        var seen = Set<UUID>()
        var result = mine.filter { !(inBase.contains($0) && !inTheirs.contains($0)) && seen.insert($0).inserted }
        for (index, id) in theirs.enumerated() where !inBase.contains(id) && !seen.contains(id) {
            seen.insert(id)
            // After the nearest item before it in `theirs` that's in the result; first when there's none.
            let anchor = theirs[..<index].last { result.contains($0) }
            let at = anchor.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(id, at: at)
        }
        return result
    }
}
