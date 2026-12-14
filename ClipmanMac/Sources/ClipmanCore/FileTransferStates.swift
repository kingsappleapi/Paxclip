import Foundation

/// Task states and the only transitions allowed between them. `VERIFYING`
/// always precedes `COMPLETED`, and `COMPLETED` always precedes `CLIPBOARD_READY`,
/// so a task can never claim files it has not checked or publish a clipboard it
/// has not finished. Ported from `src/FileTransferStates.cs`.
public enum FileTransferTaskState: String, Sendable, CaseIterable, Equatable {
    case created = "CREATED"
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

    public var wireValue: String { rawValue }

    public static func parse(_ wire: String) -> FileTransferTaskState? {
        FileTransferTaskState(rawValue: wire.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    public var isTerminal: Bool {
        self == .failed || self == .cancelled || self == .expired || self == .clipboardReady
    }

    public func canTransition(to target: FileTransferTaskState) -> Bool {
        if self == target { return false }
        switch self {
        case .created:
            return [.manifestSent, .failed, .cancelled, .expired].contains(target)
        case .manifestSent:
            return [.accepted, .failed, .cancelled, .expired].contains(target)
        case .accepted:
            return [.transferring, .paused, .failed, .cancelled, .expired].contains(target)
        case .transferring:
            return [.verifying, .paused, .failed, .cancelled, .expired].contains(target)
        case .verifying:
            return [.completed, .failed, .cancelled, .expired].contains(target)
        case .completed:
            return [.clipboardReady, .failed].contains(target)
        case .paused:
            return [.transferring, .failed, .cancelled, .expired].contains(target)
        case .failed, .cancelled, .expired, .clipboardReady:
            return false
        }
    }

    public var allowedTargets: [FileTransferTaskState] {
        FileTransferTaskState.allCases.filter { canTransition(to: $0) }
    }
}
