package filetransfer

// Task state wire names. VERIFYING always precedes COMPLETED and COMPLETED always precedes
// CLIPBOARD_READY, so a task can never claim files it has not checked.
const (
	StateCreated        = "CREATED"
	StateManifestSent   = "MANIFEST_SENT"
	StateAccepted       = "ACCEPTED"
	StateTransferring   = "TRANSFERRING"
	StateVerifying      = "VERIFYING"
	StateCompleted      = "COMPLETED"
	StateClipboardReady = "CLIPBOARD_READY"
	StateFailed         = "FAILED"
	StateCancelled      = "CANCELLED"
	StatePaused         = "PAUSED"
	StateExpired        = "EXPIRED"
)

// CanTransition reports whether a task may move from one state to another.
func CanTransition(from, to string) bool {
	if from == to {
		return false
	}
	switch from {
	case StateCreated:
		return to == StateManifestSent || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateManifestSent:
		return to == StateAccepted || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateAccepted:
		return to == StateTransferring || to == StatePaused || to == StateFailed ||
			to == StateCancelled || to == StateExpired
	case StateTransferring:
		return to == StateVerifying || to == StatePaused || to == StateFailed ||
			to == StateCancelled || to == StateExpired
	case StateVerifying:
		return to == StateCompleted || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateCompleted:
		return to == StateClipboardReady || to == StateFailed
	case StatePaused:
		return to == StateTransferring || to == StateFailed || to == StateCancelled || to == StateExpired
	default:
		return false
	}
}

// IsTerminal reports whether no further work is expected for a state.
func IsTerminal(state string) bool {
	return state == StateFailed || state == StateCancelled || state == StateExpired || state == StateClipboardReady
}

// IsKnownState accepts only the documented wire names.
func IsKnownState(state string) bool {
	switch state {
	case StateCreated, StateManifestSent, StateAccepted, StateTransferring, StateVerifying,
		StateCompleted, StateClipboardReady, StateFailed, StateCancelled, StatePaused, StateExpired:
		return true
	default:
		return false
	}
}