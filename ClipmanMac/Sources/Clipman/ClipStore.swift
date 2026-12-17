import Foundation
import CryptoKit
import ClipmanCore

@MainActor
protocol ClipStoreDelegate: AnyObject {
    func clipStoreDidChange()
    func clipStoreNeedsPassword(for path: String) -> String?
    func clipStoreDidFail(error: Error)
}

enum ClipStoreAddResult: Equatable, Sendable {
    case saved
    case failed
    case refused(String)
}

final class ClipStore: @unchecked Sendable {
    weak var delegate: ClipStoreDelegate?

    private let queue = DispatchQueue(label: "Paxclip.ClipStore")
    private var database = ClipDatabase()
    private var source: DispatchSourceFileSystemObject?
    private var reloadWorkItem: DispatchWorkItem?
    private var fileDescriptor: CInt = -1
    private var password = ""
    private(set) var databaseURL: URL
    private var machineName: String

    init(databaseURL: URL, machineName: String) {
        self.databaseURL = databaseURL
        self.machineName = machineName
    }

    func setMachineName(_ value: String) {
        queue.sync {
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && name != self.machineName {
                self.machineName = name
            }
        }
    }

    func setDatabaseURL(_ url: URL, password: String = "") {
        queue.async {
            self.databaseURL = url
            self.password = password
            let loaded = self.loadLocked()
            self.resetWatcherLocked()
            if loaded {
                DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
            }
        }
    }

    func load() {
        queue.async {
            let loaded = self.loadLocked()
            self.resetWatcherLocked()
            if loaded {
                DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
            }
        }
    }

    func entries() -> [ClipEntry] {
        queue.sync { sortedEntriesLocked() }
    }

    func entries(sortMode: String, descending: Bool) -> [ClipEntry] {
        queue.sync { sortedEntriesLocked(sortMode: sortMode, descending: descending) }
    }

    func entryCount() -> Int {
        queue.sync { database.Entries.count }
    }

    func newestRemoteCreatedEntry(excluding sourceMachine: String) -> ClipEntry? {
        queue.sync {
            database.Entries
                .filter {
                    !$0.Text.isEmpty
                    && $0.CreatedUnixMs > 0
                    && !$0.SourceMachine.isEmpty
                    && $0.SourceMachine.caseInsensitiveCompare(sourceMachine) != .orderedSame
                }
                .max {
                    if $0.CreatedUnixMs == $1.CreatedUnixMs { return $0.Id < $1.Id }
                    return $0.CreatedUnixMs < $1.CreatedUnixMs
                }
        }
    }

    func hasRecentlyTouchedRemoteText(_ text: String, excluding sourceMachine: String, within milliseconds: Int64 = 90_000) -> Bool {
        guard !text.isEmpty else { return false }
        let cutoff = TimeUtil.nowUnixMs() - milliseconds
        return queue.sync {
            database.Entries.contains {
                $0.Text == text
                && !$0.SourceMachine.isEmpty
                && $0.SourceMachine.caseInsensitiveCompare(sourceMachine) != .orderedSame
                && max($0.CreatedUnixMs, $0.LastUsedUnixMs) >= cutoff
            }
        }
    }

    func entry(id: String) -> ClipEntry? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return queue.sync {
            database.Entries.first { $0.Id == trimmed }
        }
    }

    func addText(_ text: String, group: String = "", richText: RichTextPayload? = nil, maxEntries: Int = 1000, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        addTextWithResult(text, group: group, richText: richText, maxEntries: maxEntries) { result in
            completion?(result == .saved)
        }
    }

    func addTextWithResult(
        _ text: String,
        group: String = "",
        richText: RichTextPayload? = nil,
        maxEntries: Int = 1000,
        maxEmbeddedImageBytes: Int? = nil,
        completion: (@MainActor @Sendable (ClipStoreAddResult) -> Void)? = nil
    ) {
        guard !text.isEmpty else {
            Task { @MainActor in
                completion?(.failed)
            }
            return
        }
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRichText = RichTextData.normalize(richText)
        let incomingImage = EmbeddedImageHTML.imageInfo(from: normalizedRichText)
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else {
                Task { @MainActor in
                    completion?(.failed)
                }
                return
            }
            let now = TimeUtil.nowUnixMs()
            let normalizedGroup = self.canonicalGroupLocked(trimmedGroup)
            let matchingIndex = self.database.Entries.firstIndex(where: { $0.Text == text })
            if let maxEmbeddedImageBytes, let incomingImage {
                let existingBytes = self.database.Entries.enumerated().reduce(0) { total, pair in
                    pair.offset == matchingIndex ? total : total + (EmbeddedImageHTML.imageInfo(from: pair.element.RichText)?.data.count ?? 0)
                }
                if existingBytes + incomingImage.data.count > maxEmbeddedImageBytes {
                    Task { @MainActor in
                        completion?(.refused(Localization.t("Rich Text history already uses its 8 MiB embedded-image allowance.")))
                    }
                    return
                }
            }
            if let index = matchingIndex {
                self.database.Entries[index].LastUsedUnixMs = now
                self.database.Entries[index].SourceMachine = self.machineName
                if let richText = normalizedRichText {
                    self.database.Entries[index].RichText = richText
                    self.database.Entries[index].RichTextUpdatedUnixMs = now
                }
                if !normalizedGroup.isEmpty {
                    self.database.Entries[index].Group = normalizedGroup
                    self.database.Entries[index].ModifiedUnixMs = now
                }
            } else {
                self.database.Entries.append(ClipEntry(
                    Text: text,
                    Group: normalizedGroup,
                    SourceMachine: self.machineName,
                    CreatedUnixMs: now,
                    LastUsedUnixMs: now,
                    ModifiedUnixMs: now,
                    ManualOrder: self.nextManualOrderLocked(),
                    RichText: normalizedRichText,
                    RichTextUpdatedUnixMs: normalizedRichText == nil ? 0 : now
                ))
            }
            self.pruneLocked(maxEntries: maxEntries)
            let saved = self.saveLocked()
            Task { @MainActor in
                if saved {
                    self.delegate?.clipStoreDidChange()
                }
                completion?(saved ? .saved : .failed)
            }
        }
    }

    func addManualEntry(
        text: String,
        name: String,
        group: String,
        isPinned: Bool,
        isTemplate: Bool,
        maxEntries: Int = 1000,
        completion: (@MainActor @Sendable (ClipStoreAddResult) -> Void)? = nil
    ) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            Task { @MainActor in completion?(.failed) }
            return
        }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else {
                Task { @MainActor in completion?(.failed) }
                return
            }
            let now = TimeUtil.nowUnixMs()
            let normalizedGroup = self.canonicalGroupLocked(group.trimmingCharacters(in: .whitespacesAndNewlines))
            if let index = self.database.Entries.firstIndex(where: { $0.Text == trimmedText }) {
                self.database.Entries[index].Name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                self.database.Entries[index].Group = normalizedGroup
                self.database.Entries[index].SourceMachine = self.machineName
                self.database.Entries[index].LastUsedUnixMs = now
                self.database.Entries[index].ModifiedUnixMs = now
                self.database.Entries[index].Pinned = isPinned
                self.database.Entries[index].IsTemplate = isTemplate
            } else {
                self.database.Entries.append(ClipEntry(
                    Text: trimmedText,
                    Name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    Group: normalizedGroup,
                    SourceMachine: self.machineName,
                    CreatedUnixMs: now,
                    LastUsedUnixMs: now,
                    ModifiedUnixMs: now,
                    Pinned: isPinned,
                    IsTemplate: isTemplate,
                    ManualOrder: self.nextManualOrderLocked()
                ))
            }
            self.pruneLocked(maxEntries: maxEntries)
            let saved = self.saveLocked()
            Task { @MainActor in
                if saved { self.delegate?.clipStoreDidChange() }
                completion?(saved ? .saved : .failed)
            }
        }
    }

    func entryID(forText text: String) -> String {
        queue.sync { database.Entries.first(where: { $0.Text == text })?.Id ?? "" }
    }

    func mergeCapturedText(baseID: String, baseText: String, firstTapID: String, firstTapText: String, mergedText: String, group: String, completion: (@MainActor @Sendable (String?) -> Void)? = nil) {
        guard !mergedText.isEmpty else {
            Task { @MainActor in completion?(nil) }
            return
        }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else {
                Task { @MainActor in completion?(nil) }
                return
            }
            let newestMatchingIndex: (String) -> Int? = { text in
                self.database.Entries.indices
                    .filter { !self.database.Entries[$0].Pinned && self.database.Entries[$0].Text == text }
                    .max { self.database.Entries[$0].LastUsedUnixMs < self.database.Entries[$1].LastUsedUnixMs }
            }
            let baseIndex = baseID.isEmpty
                ? newestMatchingIndex(baseText)
                : self.database.Entries.firstIndex { $0.Id.caseInsensitiveCompare(baseID) == .orderedSame }
            let firstIndex = firstTapID.isEmpty
                ? newestMatchingIndex(firstTapText)
                : self.database.Entries.firstIndex { $0.Id.caseInsensitiveCompare(firstTapID) == .orderedSame }
            let targetID: String?
            if let baseIndex, !self.database.Entries[baseIndex].Pinned {
                targetID = self.database.Entries[baseIndex].Id
            } else if let firstIndex, !self.database.Entries[firstIndex].Pinned {
                targetID = self.database.Entries[firstIndex].Id
            } else {
                targetID = nil
            }
            let now = TimeUtil.nowUnixMs()
            let savedID: String
            if let targetID, let index = self.database.Entries.firstIndex(where: { $0.Id == targetID }) {
                self.database.Entries[index].Text = mergedText
                self.database.Entries[index].SourceMachine = self.machineName
                self.database.Entries[index].LastUsedUnixMs = now
                self.database.Entries[index].ModifiedUnixMs = now
                self.database.Entries[index].IsTemplate = false
                self.database.Entries[index].RichText = nil
                self.database.Entries[index].RichTextUpdatedUnixMs = now
                if self.database.Entries[index].Group.isEmpty && !group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.database.Entries[index].Group = self.canonicalGroupLocked(group)
                }
                savedID = targetID
            } else {
                let entry = ClipEntry(
                    Text: mergedText,
                    Group: self.canonicalGroupLocked(group),
                    SourceMachine: self.machineName,
                    CreatedUnixMs: now,
                    LastUsedUnixMs: now,
                    ModifiedUnixMs: now,
                    ManualOrder: self.nextManualOrderLocked()
                )
                self.database.Entries.append(entry)
                savedID = entry.Id
            }
            let partialIndex = firstTapID.isEmpty
                ? newestMatchingIndex(firstTapText).flatMap { self.database.Entries[$0].Id == savedID ? nil : $0 }
                : self.database.Entries.firstIndex(where: {
                    $0.Id.caseInsensitiveCompare(firstTapID) == .orderedSame && $0.Id != savedID && !$0.Pinned
                })
            if let partialIndex {
                let partial = self.database.Entries.remove(at: partialIndex)
                SyncConflictResolver.addDeletedEntry(id: partial.Id, text: partial.Text, machineName: self.machineName, to: &self.database)
            }
            self.pruneLocked(maxEntries: 1000)
            let saved = self.saveLocked()
            Task { @MainActor in
                if saved { self.delegate?.clipStoreDidChange() }
                completion?(saved ? savedID : nil)
            }
        }
    }

    func pushEntriesToOtherMachines(ids: [String]) {
        let idSet = Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !idSet.isEmpty else { return }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            let selected = self.database.Entries.filter { idSet.contains($0.Id) && !$0.Text.isEmpty }
            guard !selected.isEmpty else { return }

            var now = TimeUtil.nowUnixMs()
            for entry in selected {
                guard let index = self.database.Entries.firstIndex(where: { $0.Id == entry.Id }) else { continue }
                self.database.Entries[index].SourceMachine = self.machineName
                self.database.Entries[index].CreatedUnixMs = now
                self.database.Entries[index].LastUsedUnixMs = now
                now += 1
            }

            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func markUsed(_ id: String) {
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }) else { return }
            self.database.Entries[index].LastUsedUnixMs = TimeUtil.nowUnixMs()
            self.saveLocked()
        }
    }

    func togglePinned(_ id: String) {
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }) else { return }
            self.database.Entries[index].Pinned.toggle()
            self.database.Entries[index].ModifiedUnixMs = TimeUtil.nowUnixMs()
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func delete(_ id: String) {
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }),
                  !self.database.Entries[index].Pinned else {
                return
            }
            let deletedText = self.database.Entries[index].Text
            self.database.Entries.remove(at: index)
            SyncConflictResolver.addDeletedEntry(id: id, text: deletedText, machineName: self.machineName, to: &self.database)
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func setNameAndText(id: String, name: String, text: String) {
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }) else { return }
            let now = TimeUtil.nowUnixMs()
            self.database.Entries[index].Name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasEmbeddedImage = EmbeddedImageHTML.imageInfo(from: self.database.Entries[index].RichText) != nil
            let nextText = hasEmbeddedImage ? self.database.Entries[index].Text : text
            let textChanged = self.database.Entries[index].Text != nextText
            self.database.Entries[index].Text = nextText
            self.database.Entries[index].LastUsedUnixMs = now
            self.database.Entries[index].ModifiedUnixMs = now
            if textChanged {
                self.database.Entries[index].RichText = nil
                self.database.Entries[index].RichTextUpdatedUnixMs = self.database.Entries[index].LastUsedUnixMs
            }
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func setNameIfEmpty(id: String, expectedText: String, name: String, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            Task { @MainActor in completion?(false) }
            return
        }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked(),
                  let index = self.database.Entries.firstIndex(where: { $0.Id == id }),
                  self.database.Entries[index].Text == expectedText,
                  self.database.Entries[index].Name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                Task { @MainActor in completion?(false) }
                return
            }
            self.database.Entries[index].Name = trimmedName
            self.database.Entries[index].ModifiedUnixMs = TimeUtil.nowUnixMs()
            let saved = self.saveLocked()
            Task { @MainActor in
                if saved { self.delegate?.clipStoreDidChange() }
                completion?(saved)
            }
        }
    }

    func setTemplate(id: String, isTemplate: Bool) {
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }) else { return }
            guard EmbeddedImageHTML.imageInfo(from: self.database.Entries[index].RichText) == nil else { return }
            self.database.Entries[index].IsTemplate = isTemplate
            self.database.Entries[index].ModifiedUnixMs = TimeUtil.nowUnixMs()
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func setGroup(ids: [String], group: String) {
        let idSet = Set(ids)
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idSet.isEmpty else { return }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            let normalizedGroup = self.canonicalGroupLocked(trimmed)
            var changed = false
            let now = TimeUtil.nowUnixMs()
            for index in self.database.Entries.indices where idSet.contains(self.database.Entries[index].Id) {
                self.database.Entries[index].Group = normalizedGroup
                self.database.Entries[index].LastUsedUnixMs = now
                self.database.Entries[index].ModifiedUnixMs = now
                changed = true
            }
            guard changed else { return }
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    private func canonicalGroupLocked(_ requested: String) -> String {
        guard !requested.isEmpty else { return "" }
        let matching = database.Entries.filter {
            $0.Group.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(requested) == .orderedSame
        }
        let spellings = Dictionary(grouping: matching) {
            $0.Group.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return spellings.values.map { entries in
            (
                label: entries[0].Group.trimmingCharacters(in: .whitespacesAndNewlines),
                count: entries.count,
                latest: entries.map { max($0.ModifiedUnixMs, $0.LastUsedUnixMs, $0.CreatedUnixMs) }.max() ?? 0
            )
        }
        .sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.latest != $1.latest { return $0.latest > $1.latest }
            return $0.label < $1.label
        }
        .first?.label ?? requested
    }

    func moveEntries(ids: [String], direction: Int, visibleIDs: [String]) {
        let idSet = Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !idSet.isEmpty, direction != 0 else { return }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            self.normalizeManualOrderLocked()
            let selected = self.database.Entries.filter { idSet.contains($0.Id) }
            guard let first = selected.first,
                  !selected.contains(where: { $0.Pinned != first.Pinned }) else {
                return
            }

            let band = self.database.Entries
                .filter { $0.Pinned == first.Pinned }
                .sorted {
                    if $0.ManualOrder == $1.ManualOrder { return $0.CreatedUnixMs < $1.CreatedUnixMs }
                    return $0.ManualOrder < $1.ManualOrder
                }
            let bandByID = Dictionary(uniqueKeysWithValues: band.map { ($0.Id, $0) })
            let ordered = visibleIDs.compactMap { bandByID[$0] }
            guard ordered.count == visibleIDs.count,
                  let reorderedIDs = VisibleEntryOrder.moving(
                    visibleIDs: ordered.map(\.Id),
                    selectedIDs: ids,
                    direction: direction
                  ) else { return }
            let manualOrderSlots = ordered.map(\.ManualOrder).sorted()

            let now = TimeUtil.nowUnixMs()
            for (offset, id) in reorderedIDs.enumerated() {
                guard let index = self.database.Entries.firstIndex(where: { $0.Id == id }) else { continue }
                let nextOrder = manualOrderSlots[offset]
                if self.database.Entries[index].ManualOrder != nextOrder {
                    self.database.Entries[index].ManualOrder = nextOrder
                    self.database.Entries[index].ModifiedUnixMs = now
                }
            }
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func insertTextsAfterSelected(
        _ entries: [ClipEntry],
        afterID: String?,
        maxEmbeddedImageBytes: Int? = nil,
        completion: (@MainActor @Sendable (ClipStoreAddResult) -> Void)? = nil
    ) {
        queue.async {
            let source = entries.compactMap { entry -> ClipEntry? in
                guard !entry.Text.isEmpty else { return nil }
                var normalized = entry
                normalized.RichText = RichTextData.normalize(entry.RichText)
                return normalized
            }
            guard !source.isEmpty else {
                Task { @MainActor in completion?(.failed) }
                return
            }
            guard self.mergeLatestBeforeWriteLocked() else {
                Task { @MainActor in completion?(.failed) }
                return
            }
            if let maxEmbeddedImageBytes {
                let replacedTexts = Set(source.map(\.Text))
                let existingBytes = self.database.Entries.reduce(0) { total, entry in
                    guard !replacedTexts.contains(entry.Text) else { return total }
                    return total + (EmbeddedImageHTML.imageInfo(from: entry.RichText)?.data.count ?? 0)
                }
                let incomingBytes = source.reduce(0) { total, entry in
                    total + (EmbeddedImageHTML.imageInfo(from: entry.RichText)?.data.count ?? 0)
                }
                guard existingBytes + incomingBytes <= maxEmbeddedImageBytes else {
                    Task { @MainActor in
                        completion?(.refused(Localization.t("Rich Text history already uses its 8 MiB embedded-image allowance.")))
                    }
                    return
                }
            }
            let now = TimeUtil.nowUnixMs()
            let order: Int64
            if let afterID,
               let after = self.database.Entries.first(where: { $0.Id == afterID }) {
                order = after.ManualOrder + 1
            } else {
                order = self.nextManualOrderLocked()
            }
            for index in self.database.Entries.indices where self.database.Entries[index].ManualOrder >= order {
                self.database.Entries[index].ManualOrder += Int64(source.count)
            }
            for (offset, entry) in source.enumerated() {
                self.database.Entries.removeAll { $0.Text == entry.Text }
                self.database.Entries.append(ClipEntry(
                    Text: entry.Text,
                    Name: entry.Name,
                    Group: entry.Group,
                    SourceMachine: entry.SourceMachine.isEmpty ? self.machineName : entry.SourceMachine,
                    CreatedUnixMs: entry.CreatedUnixMs == 0 ? now : entry.CreatedUnixMs,
                    LastUsedUnixMs: entry.LastUsedUnixMs == 0 ? now : entry.LastUsedUnixMs,
                    ModifiedUnixMs: entry.ModifiedUnixMs == 0 ? now : entry.ModifiedUnixMs,
                    Pinned: false,
                    IsTemplate: entry.IsTemplate,
                    ManualOrder: order + Int64(offset),
                    RichText: entry.RichText,
                    RichTextUpdatedUnixMs: entry.RichText == nil ? 0 : now
                ))
            }
            SyncConflictResolver.normalize(&self.database)
            let saved = self.saveLocked()
            Task { @MainActor in
                if saved {
                    self.delegate?.clipStoreDidChange()
                }
                completion?(saved ? .saved : .failed)
            }
        }
    }

    func importEntries(from url: URL, importPassword: String? = nil, completion: @escaping @Sendable (Result<Int, Error>) -> Void) {
        queue.async {
            do {
                guard self.mergeLatestBeforeWriteLocked() else {
                    DispatchQueue.main.async { completion(.failure(ClipDatabaseError.passwordRequired)) }
                    return
                }
                let imported = try self.loadImportedEntriesLocked(from: url, importPassword: importPassword)
                var added = 0
                for var entry in imported where !entry.Text.isEmpty {
                    if self.database.Entries.contains(where: { $0.Text == entry.Text }) { continue }
                    if entry.Id.isEmpty {
                        entry.Id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                    }
                    if entry.CreatedUnixMs == 0 {
                        entry.CreatedUnixMs = TimeUtil.nowUnixMs()
                    }
                    if entry.LastUsedUnixMs == 0 {
                        entry.LastUsedUnixMs = entry.CreatedUnixMs
                    }
                    if entry.ModifiedUnixMs == 0 {
                        entry.ModifiedUnixMs = TimeUtil.nowUnixMs()
                    }
                    if entry.ManualOrder <= 0 {
                        entry.ManualOrder = self.nextManualOrderLocked()
                    }
                    if entry.SourceMachine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        entry.SourceMachine = self.machineName
                    }
                    self.database.Entries.append(entry)
                    added += 1
                }
                if added > 0 {
                    SyncConflictResolver.normalize(&self.database)
                    self.saveLocked()
                }
                DispatchQueue.main.async {
                    self.delegate?.clipStoreDidChange()
                    completion(.success(added))
                }
            } catch {
                DispatchQueue.main.async {
                    self.delegate?.clipStoreDidFail(error: error)
                    completion(.failure(error))
                }
            }
        }
    }

    func exportDatabase(to url: URL, exportPassword: String? = nil, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        queue.async {
            do {
                guard self.mergeLatestBeforeWriteLocked() else {
                    DispatchQueue.main.async { completion(.failure(ClipDatabaseError.passwordRequired)) }
                    return
                }
                if url.pathExtension.caseInsensitiveCompare("txt") == .orderedSame {
                    let text = self.sortedEntriesLocked().map(\.Text).joined(separator: "\n---\n")
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try text.write(to: url, atomically: true, encoding: .utf8)
                } else {
                    var snapshot = self.database
                    snapshot.UpdatedUnixMs = TimeUtil.nowUnixMs()
                    try ClipDatabaseFile.saveAtomic(url, database: snapshot, password: exportPassword ?? self.exportPassword(for: url))
                }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async {
                    self.delegate?.clipStoreDidFail(error: error)
                    completion(.failure(error))
                }
            }
        }
    }

    func replaceTexts(_ updates: [(id: String, text: String)]) {
        let updateMap = Dictionary(uniqueKeysWithValues: updates.map { ($0.id, $0.text) })
        guard !updateMap.isEmpty else { return }
        queue.async {
            guard self.mergeLatestBeforeWriteLocked() else { return }
            var changed = false
            let now = TimeUtil.nowUnixMs()
            for index in self.database.Entries.indices {
                guard let text = updateMap[self.database.Entries[index].Id],
                      self.database.Entries[index].Text != text
                else { continue }
                self.database.Entries[index].Text = text
                self.database.Entries[index].LastUsedUnixMs = now
                self.database.Entries[index].ModifiedUnixMs = now
                changed = true
            }
            guard changed else { return }
            self.saveLocked()
            DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
        }
    }

    func currentPassword() -> String {
        queue.sync { password }
    }

    private func loadImportedEntriesLocked(from url: URL, importPassword: String? = nil) throws -> [ClipEntry] {
        if url.pathExtension.caseInsensitiveCompare("txt") == .orderedSame {
            let content = try String(contentsOf: url, encoding: .utf8)
            return content
                .components(separatedBy: "\n---\n")
                .flatMap { $0.components(separatedBy: "\r\n---\r\n") }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map {
                    ClipEntry(
                        Text: $0,
                        SourceMachine: machineName,
                        CreatedUnixMs: TimeUtil.nowUnixMs(),
                        LastUsedUnixMs: TimeUtil.nowUnixMs(),
                        ManualOrder: nextManualOrderLocked()
                    )
                }
        }

        let imported = try ClipDatabaseFile.load(url, password: importPassword ?? exportPassword(for: url))
        return imported.Entries.filter { !$0.Text.isEmpty }
    }

    private func exportPassword(for url: URL) -> String {
        url.pathExtension.caseInsensitiveCompare("clipdb") == .orderedSame ? password : ""
    }

    private func loadLocked() -> Bool {
        do {
            _ = try SyncConflictResolver.resolveDatabaseConflicts(databaseURL: databaseURL, password: password)
            database = try loadDatabaseWithPasswordLocked()
            normalizeManualOrderLocked()
            return true
        } catch {
            DispatchQueue.main.async { self.delegate?.clipStoreDidFail(error: error) }
            return false
        }
    }

    private func loadDatabaseWithPasswordLocked() throws -> ClipDatabase {
        do {
            return try ClipDatabaseFile.load(databaseURL, password: password)
        } catch ClipDatabaseError.passwordRequired, ClipDatabaseError.incorrectPassword {
            if let supplied = DispatchQueue.main.sync(execute: { delegate?.clipStoreNeedsPassword(for: databaseURL.path) }) {
                password = supplied
                return try ClipDatabaseFile.load(databaseURL, password: supplied)
            }
            throw ClipDatabaseError.passwordRequired
        }
    }

    private func mergeLatestBeforeWriteLocked() -> Bool {
        do {
            _ = try SyncConflictResolver.resolveDatabaseConflicts(databaseURL: databaseURL, password: password)
            let latest = try loadDatabaseWithPasswordLocked()
            SyncConflictResolver.merge(into: &database, source: latest)
            SyncConflictResolver.normalize(&database)
            return true
        } catch {
            DispatchQueue.main.async { self.delegate?.clipStoreDidFail(error: error) }
            return false
        }
    }

    @discardableResult
    private func saveLocked() -> Bool {
        do {
            SyncConflictResolver.normalize(&database)
            database.UpdatedUnixMs = TimeUtil.nowUnixMs()
            try ClipDatabaseFile.saveAtomic(databaseURL, database: database, password: password)
            resetWatcherLocked()
            return true
        } catch {
            DispatchQueue.main.async { self.delegate?.clipStoreDidFail(error: error) }
            return false
        }
    }

    private func sortedEntriesLocked() -> [ClipEntry] {
        sortedEntriesLocked(sortMode: "LastUsed", descending: true)
    }

    private func sortedEntriesLocked(sortMode: String, descending: Bool) -> [ClipEntry] {
        let pinned = database.Entries.filter(\.Pinned).sorted {
            if $0.ManualOrder == $1.ManualOrder { return $0.CreatedUnixMs > $1.CreatedUnixMs }
            return $0.ManualOrder < $1.ManualOrder
        }
        let normal = sortNormalEntriesLocked(database.Entries.filter { !$0.Pinned }, sortMode: sortMode, descending: descending)
        return pinned + normal
    }

    private func sortNormalEntriesLocked(_ entries: [ClipEntry], sortMode: String, descending: Bool) -> [ClipEntry] {
        switch sortMode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "ADDED":
            return entries.sorted { descending ? $0.CreatedUnixMs > $1.CreatedUnixMs : $0.CreatedUnixMs < $1.CreatedUnixMs }
        case "TEXT":
            return entries.sorted {
                let result = $0.Text.localizedCaseInsensitiveCompare($1.Text)
                return descending ? result == .orderedDescending : result == .orderedAscending
            }
        case "GROUP":
            return entries.sorted {
                let result = $0.Group.localizedCaseInsensitiveCompare($1.Group)
                if result == .orderedSame { return $0.LastUsedUnixMs > $1.LastUsedUnixMs }
                return descending ? result == .orderedDescending : result == .orderedAscending
            }
        case "MACHINE":
            return entries.sorted {
                let result = $0.SourceMachine.localizedCaseInsensitiveCompare($1.SourceMachine)
                if result == .orderedSame { return $0.LastUsedUnixMs > $1.LastUsedUnixMs }
                return descending ? result == .orderedDescending : result == .orderedAscending
            }
        case "MANUAL":
            return entries.sorted {
                if $0.ManualOrder == $1.ManualOrder { return $0.LastUsedUnixMs > $1.LastUsedUnixMs }
                return descending ? $0.ManualOrder > $1.ManualOrder : $0.ManualOrder < $1.ManualOrder
            }
        case "LASTUSED":
            fallthrough
        default:
            return entries.sorted { descending ? $0.LastUsedUnixMs > $1.LastUsedUnixMs : $0.LastUsedUnixMs < $1.LastUsedUnixMs }
        }
    }

    private func normalizeManualOrderLocked() {
        SyncConflictResolver.normalize(&database)
    }

    private func nextManualOrderLocked() -> Int64 {
        (database.Entries.map(\.ManualOrder).max() ?? 0) + 1
    }

    private func pruneLocked(maxEntries: Int) {
        let pinned = database.Entries.filter(\.Pinned)
        let normal = database.Entries.filter { !$0.Pinned }.sorted { $0.LastUsedUnixMs > $1.LastUsedUnixMs }
        database.Entries = pinned + Array(normal.prefix(maxEntries))
    }

    private func resetWatcherLocked() {
        reloadWorkItem?.cancel()
        reloadWorkItem = nil
        source?.cancel()
        source = nil
        if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }

        let directoryURL = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        fileDescriptor = open(directoryURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fileDescriptor, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: queue)
        watcher.setEventHandler { [weak self] in
            self?.scheduleReloadLocked()
        }
        watcher.setCancelHandler { [fd = fileDescriptor] in
            if fd >= 0 { close(fd) }
        }
        source = watcher
        watcher.resume()
        fileDescriptor = -1
    }

    private func scheduleReloadLocked() {
        reloadWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let loaded = self.loadLocked()
            self.resetWatcherLocked()
            if loaded {
                DispatchQueue.main.async { self.delegate?.clipStoreDidChange() }
            }
        }
        reloadWorkItem = workItem
        queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: workItem)
    }
}
