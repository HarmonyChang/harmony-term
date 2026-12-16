import Foundation

public enum DiffLineKind: String, Sendable, Equatable {
    case unchanged
    case removed
    case inserted
    case notice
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
    /// 裁剪公共前后缀后，允许进入 Myers 精确 diff 的最大中间总行数（超出则降级为受限预览 diff，防止大文件 O(D²) OOM）。
    public static let maxExactMiddleLines = 4_000
    private static let truncatedPreviewLinesPerSide = 400

    public static func compute(remoteText: String, localText: String) -> [DiffLine] {
        let oldLines = splitLines(remoteText)
        let newLines = splitLines(localText)

        let minCount = min(oldLines.count, newLines.count)
        var prefixCount = 0
        while prefixCount < minCount && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        while suffixCount < (minCount - prefixCount)
            && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let midOldStart = prefixCount
        let midOldEnd = oldLines.count - suffixCount
        let midNewStart = prefixCount
        let midNewEnd = newLines.count - suffixCount
        let midOldCount = midOldEnd - midOldStart
        let midNewCount = midNewEnd - midNewStart

        var result: [DiffLine] = []
        result.reserveCapacity(min(oldLines.count + newLines.count, maxExactMiddleLines + 2048))
        var idCounter = 0

        for idx in 0 ..< prefixCount {
            result.append(
                DiffLine(
                    id: idCounter,
                    kind: .unchanged,
                    oldLineNumber: idx + 1,
                    newLineNumber: idx + 1,
                    text: oldLines[idx]
                )
            )
            idCounter += 1
        }

        if midOldCount + midNewCount > maxExactMiddleLines {
            let shownOld = min(midOldCount, truncatedPreviewLinesPerSide)
            for offset in 0 ..< shownOld {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .removed,
                        oldLineNumber: midOldStart + offset + 1,
                        newLineNumber: nil,
                        text: oldLines[midOldStart + offset]
                    )
                )
                idCounter += 1
            }
            if midOldCount > shownOld {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .notice,
                        oldLineNumber: nil,
                        newLineNumber: nil,
                        text: "…（远端变更区域过大，已省略其余 \(midOldCount - shownOld) 行远端内容以避免卡顿）"
                    )
                )
                idCounter += 1
            }

            let shownNew = min(midNewCount, truncatedPreviewLinesPerSide)
            for offset in 0 ..< shownNew {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .inserted,
                        oldLineNumber: nil,
                        newLineNumber: midNewStart + offset + 1,
                        text: newLines[midNewStart + offset]
                    )
                )
                idCounter += 1
            }
            if midNewCount > shownNew {
                result.append(
                    DiffLine(
                        id: idCounter,
                        kind: .notice,
                        oldLineNumber: nil,
                        newLineNumber: nil,
                        text: "…（本地变更区域过大，已省略其余 \(midNewCount - shownNew) 行本地内容以避免卡顿）"
                    )
                )
                idCounter += 1
            }
        } else if midOldCount > 0 || midNewCount > 0 {
            let midOld = Array(oldLines[midOldStart ..< midOldEnd])
            let midNew = Array(newLines[midNewStart ..< midNewEnd])
            let difference = midNew.difference(from: midOld)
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

            var oldIndex = 0
            var newIndex = 0
            while oldIndex < midOld.count || newIndex < midNew.count {
                if oldIndex < midOld.count, removedOffsets.contains(oldIndex) {
                    result.append(
                        DiffLine(
                            id: idCounter,
                            kind: .removed,
                            oldLineNumber: midOldStart + oldIndex + 1,
                            newLineNumber: nil,
                            text: midOld[oldIndex]
                        )
                    )
                    idCounter += 1
                    oldIndex += 1
                    continue
                }

                if newIndex < midNew.count, let inserted = insertedByOffset[newIndex] {
                    result.append(
                        DiffLine(
                            id: idCounter,
                            kind: .inserted,
                            oldLineNumber: nil,
                            newLineNumber: midNewStart + newIndex + 1,
                            text: inserted
                        )
                    )
                    idCounter += 1
                    newIndex += 1
                    continue
                }

                if oldIndex < midOld.count, newIndex < midNew.count {
                    result.append(
                        DiffLine(
                            id: idCounter,
                            kind: .unchanged,
                            oldLineNumber: midOldStart + oldIndex + 1,
                            newLineNumber: midNewStart + newIndex + 1,
                            text: midOld[oldIndex]
                        )
                    )
                    idCounter += 1
                    oldIndex += 1
                    newIndex += 1
                } else {
                    break
                }
            }
        }

        for offset in 0 ..< suffixCount {
            let oldIdx = midOldEnd + offset
            let newIdx = midNewEnd + offset
            result.append(
                DiffLine(
                    id: idCounter,
                    kind: .unchanged,
                    oldLineNumber: oldIdx + 1,
                    newLineNumber: newIdx + 1,
                    text: oldLines[oldIdx]
                )
            )
            idCounter += 1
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
            case .notice: break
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
