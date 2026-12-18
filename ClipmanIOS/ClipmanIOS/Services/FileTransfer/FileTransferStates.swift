import Foundation

/// Task states and the only transitions allowed between them. `VERIFYING`
/// always precedes `COMPLETED`, and `COMPLETED` always precedes `CLIPBOARD_READY`,
/// so a task can never claim files it has not checked or publish a clipboard it
/// has not finished. Ported from `src/FileTransferStates.cs`.
/// How a finished task delivers its files. `clipboard` is the v1 path (cache then clipboard);
/// `direct` writes into a folder the receiver chose and never touches the clipboard.
public enum FileTransferDelivery: String, Sendable, Equatable, CaseIterable {
    case clipboard = "clipboard"
    case direct = "direct"
}

public enum FileTransferTaskState: String, Sendable, CaseIterable, Equatable {
    case created = "CREATED"
    /// v2 only: an offer has been sent and the receiver has not answered yet.
    case offered = "OFFERED"
    case manifestSent = "MANIFEST_SENT"
    case accepted = "ACCEPTED"
    case transferring = "TRANSFERRING"
    case verifying = "VERIFYING"
    case completed = "COMPLETED"
    case clipboardReady = "CLIPBOARD_READY"
    case failed = "FAILED"
    case cancelled = "CANCELLED"
    case paused = "PAUSED"
    case expired = "EXPIRED"
    /// v2 only: the receiver declined the offer. Terminal; nothing was written to disk.
    case declined = "DECLINED"
    /// v3 metadata-only clip: the receiver may download the bytes later.
    case waitingDownload = "WAITING_DOWNLOAD"
    /// v3 cached copy was removed by the user or by the retention sweep.
    case cleaned = "CLEANED"

    public var wireValue: String { rawValue }

    public static func parse(_ wire: String) -> FileTransferTaskState? {
        FileTransferTaskState(rawValue: wire.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    /// v1 compatibility shim: the clipboard path still requires `CLIPBOARD_READY` as its
    /// terminal state, so this is exactly `isTerminal(delivery: .clipboard)`.
    public var isTerminal: Bool {
        isTerminal(delivery: .clipboard)
    }

    /// A direct send finishes at `COMPLETED`; a clipboard task must still reach
    /// `CLIPBOARD_READY`. All failure states are terminal for both deliveries.
    public func isTerminal(delivery: FileTransferDelivery) -> Bool {
        switch self {
        case .failed, .cancelled, .expired, .declined, .cleaned, .clipboardReady:
            return true
        case .completed:
            return delivery == .direct
        default:
            return false
        }
    }

    public func canTransition(to target: FileTransferTaskState) -> Bool {
        if self == target { return false }
        switch self {
        case .created:
            return [.offered, .manifestSent, .waitingDownload, .failed, .cancelled, .expired].contains(target)
        case .offered:
            return [.accepted, .declined, .failed, .cancelled, .expired].contains(target)
        case .manifestSent:
            return [.accepted, .waitingDownload, .failed, .cancelled, .expired].contains(target)
        case .accepted:
            return [.transferring, .waitingDownload, .paused, .failed, .cancelled, .expired].contains(target)
        case .waitingDownload:
            return [.transferring, .failed, .cancelled, .expired, .cleaned].contains(target)
        case .transferring:
            return [.verifying, .paused, .failed, .cancelled, .expired].contains(target)
        case .verifying:
            return [.completed, .failed, .cancelled, .expired].contains(target)
        case .completed:
            return [.clipboardReady, .cleaned, .failed].contains(target)
        case .paused:
            return [.transferring, .failed, .cancelled, .expired].contains(target)
        case .failed, .cancelled, .expired, .declined, .cleaned, .clipboardReady:
            return false
        }
    }

    public var allowedTargets: [FileTransferTaskState] {
        FileTransferTaskState.allCases.filter { canTransition(to: $0) }
    }
}
