import Foundation

/// The seven states the cross-device file list shows, and the exact actions each one allows
/// (ADR §3.8 / M1.1). Every action the list offers is decided here, so a state can never show a
/// button that would do nothing, and the rule is covered by tests rather than by the window.
public enum FileTransferClipStates {
    public static let waitingTransfer = "waiting_transfer"
    public static let transferring = "transferring"
    public static let waitingDownload = "waiting_download"
    public static let cached = "cached"
    public static let failed = "failed"
    public static let expired = "expired"
    public static let cleaned = "cleaned"

    public static let allStates: [String] = [
        waitingTransfer, transferring, waitingDownload, cached, failed, expired, cleaned
    ]

    /// Maps a stored record to one display state. "Transferring" also covers verifying, because
    /// the user sees one activity; the word the list shows is still accurate.
    public static func displayState(for record: FileTransferClipRecord?) -> String {
        guard let record else { return cleaned }
        let state = record.state.uppercased()
        if state == FileTransferClipRecord.stateWaitingDownload { return waitingDownload }
        if state == FileTransferClipRecord.stateCached { return cached }
        if state == FileTransferClipRecord.stateExpired { return expired }
        if state == FileTransferClipRecord.stateCleaned { return cleaned }
        if state == FileTransferClipRecord.stateFailed { return failed }
        if state == FileTransferTaskState.created.wireValue ||
            state == FileTransferTaskState.manifestSent.wireValue ||
            state == FileTransferTaskState.accepted.wireValue ||
            state == FileTransferTaskState.offered.wireValue ||
            state == FileTransferTaskState.paused.wireValue {
            return waitingTransfer
        }
        if state == FileTransferTaskState.transferring.wireValue ||
            state == FileTransferTaskState.verifying.wireValue {
            return transferring
        }
        if state == FileTransferTaskState.completed.wireValue {
            return record.cachedPaths.isEmpty ? waitingTransfer : cached
        }
        if state == FileTransferTaskState.clipboardReady.wireValue { return cached }
        if state == FileTransferTaskState.cancelled.wireValue { return failed }
        return waitingTransfer
    }

    public static func label(_ display: String, localize: (String) -> String = { $0 }) -> String {
        switch display.lowercased() {
        case waitingTransfer: return localize("Waiting to send")
        case transferring: return localize("Transferring")
        case waitingDownload: return localize("Waiting for download")
        case cached: return localize("Cached")
        case failed: return localize("Failed")
        case expired: return localize("Expired")
        case cleaned: return localize("Cleared from cache")
        default: return display
        }
    }

    /// Only an announced clip that is not on disk can be downloaded.
    public static func canDownload(_ display: String) -> Bool {
        display == waitingDownload
    }

    /// The retry action is offered for a failed download as well.
    public static func canRetry(_ display: String) -> Bool {
        display == failed
    }

    /// Only bytes that are actually in the cache can be copied or opened.
    public static func canCopy(_ display: String) -> Bool {
        display == cached
    }

    public static func isOnClipboard(_ record: FileTransferClipRecord?) -> Bool {
        record?.state == FileTransferTaskState.clipboardReady.wireValue
    }

    public static func canOpen(_ display: String) -> Bool {
        canCopy(display)
    }

    public static func canRemove(_ display: String) -> Bool {
        display == cached || display == failed || display == expired
    }

    /// A sentence for the screen reader that says what the state means, not just its name.
    public static func describe(
        _ display: String,
        fileCount: Int,
        totalBytes: Int64,
        localize: (String) -> String = { $0 }
    ) -> String {
        let size = formatSize(totalBytes, localize: localize)
        let files = fileCount == 1
            ? localize("1 file")
            : localize("{0} files").replacingOccurrences(of: "{0}", with: String(fileCount))
        func fill(_ key: String) -> String {
            localize(key)
                .replacingOccurrences(of: "{0}", with: files)
                .replacingOccurrences(of: "{1}", with: size)
        }
        switch display.lowercased() {
        case waitingTransfer: return fill("{0}, {1}. Waiting for the sending device.")
        case transferring: return fill("{0}, {1}. Transferring now.")
        case waitingDownload: return fill("{0}, {1}. Needs a download before it can be pasted.")
        case cached: return fill("{0}, {1}. Cached and ready to paste or open.")
        case failed: return fill("{0}, {1}. The transfer failed.")
        case expired: return fill("{0}, {1}. No longer offered by the sending device.")
        case cleaned: return fill("{0}, {1}. Only the record remains; the files were cleared.")
        default: return fill("{0}, {1}.")
        }
    }

    public static func formatSize(_ bytes: Int64, localize: (String) -> String = { $0 }) -> String {
        let value = max(0, bytes)
        if value < 1024 {
            return localize("{0} bytes").replacingOccurrences(of: "{0}", with: String(value))
        }
        if value < 1024 * 1024 {
            return localize("{0} KB").replacingOccurrences(of: "{0}", with: String(value / 1024))
        }
        if value < 1024 * 1024 * 1024 {
            return localize("{0} MB").replacingOccurrences(of: "{0}", with: String(value / (1024 * 1024)))
        }
        let gigabytes = (Double(value) / (1024 * 1024 * 1024) * 10).rounded() / 10
        return localize("{0} GB").replacingOccurrences(of: "{0}", with: String(format: "%.1f", gigabytes))
    }
}
