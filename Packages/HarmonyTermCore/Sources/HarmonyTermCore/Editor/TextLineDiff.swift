import Foundation

public enum DiffLineKind: String, Sendable, Equatable {
    case unchanged
    case removed
    case inserted
}

public struct DiffLine: Identifiable, Sendable, Equatable {
    public let id: Int
    public let kind: DiffLineKind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(id: Int, kind: DiffLineKind, oldLineNumber: Int?, newLineNumber: Int?, text: String) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

public struct DiffSummary: Sendable, Equatable {
    public let addedCount: Int
    public let removedCount: Int
    public let unchangedCount: Int

    public var hasChanges: Bool {
        addedCount > 0 || removedCount > 0
    }
}

public enum TextLineDiff {
    public static func compute(remoteText: String, localText: String) -> [DiffLine] {
        let oldLines = splitLines(remoteText)
        let newLines = splitLines(localText)

        let difference = newLines.difference(from: oldLines)
        var removedOffsets = Set<Int>()
        var insertedByOffset: [Int: String] = [:]

        for change in difference {
            switch change {
            case let .remove(offset, _, _):
                removedOffsets.insert(offset)
            case let .insert(offset, element, _):
                insertedByOffset[offset] = element
            }
        }

        var result: [DiffLine] = []
        result.reserveCapacity(max(oldLines.count, newLines.count))

        var oldIndex = 0
        var newIndex = 0
        var idCounter = 0

        while oldIndex < oldLines.count || newIndex < newLines.count {
            if oldIndex < oldLines.count, removedOffsets.contains(oldIndex) {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .removed,
                        oldLineNumber: oldIndex + 1,
                        newLineNumber: nil,
                        text: oldLines[oldIndex]
                    )
                )
                idCounter += 1
                oldIndex += 1
                continue
            }

            if newIndex < newLines.count, let inserted = insertedByOffset[newIndex] {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .inserted,
                        oldLineNumber: nil,
                        newLineNumber: newIndex + 1,
                        text: inserted
                    )
                )
                idCounter += 1
                newIndex += 1
                continue
            }

            if oldIndex < oldLines.count, newIndex < newLines.count {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .unchanged,
                        oldLineNumber: oldIndex + 1,
                        newLineNumber: newIndex + 1,
                        text: oldLines[oldIndex]
                    )
                )
                idCounter += 1
                oldIndex += 1
                newIndex += 1
            } else {
                break
            }
        }

        return result
    }

    public static func summary(of lines: [DiffLine]) -> DiffSummary {
        var added = 0
        var removed = 0
        var unchanged = 0
        for line in lines {
            switch line.kind {
            case .inserted: added += 1
            case .removed: removed += 1
            case .unchanged: unchanged += 1
            }
        }
        return DiffSummary(addedCount: added, removedCount: removed, unchangedCount: unchanged)
    }

    private static func splitLines(_ text: String) -> [String] {
        let normalized = RemoteTextCodec.normalizeToLF(text)
        if normalized.isEmpty {
            return []
        }
        return normalized.components(separatedBy: "\n")
    }
}
