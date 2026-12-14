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
	// file-transfer/2 adds a quote state and a refusal that is a terminal state of its own.
	StateOffered  = "OFFERED"
	StateDeclined = "DECLINED"
)

// Delivery names the two ways a transfer can end up on the other device. COMPLETED is terminal
// only for a direct transfer; a clipboard transfer still owes CLIPBOARD_READY (ADR §3.7).
const (
	DeliveryClipboard = "clipboard"
	DeliveryDirect    = "direct"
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

// CanTransitionV2 is the file-transfer/2 state machine: CREATED → OFFERED → ACCEPTED → TRANSFERRING
// → VERIFYING → COMPLETED, with DECLINED as its own terminal state. COMPLETED is terminal only for
// the direct delivery dimension; the clipboard path keeps its v1 obligation.
func CanTransitionV2(from, to, delivery string) bool {
	if from == to {
		return false
	}
	if delivery != DeliveryDirect {
		return CanTransition(from, to)
	}
	switch from {
	case StateCreated:
		return to == StateOffered || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateOffered:
		return to == StateAccepted || to == StateDeclined || to == StateFailed ||
			to == StateCancelled || to == StateExpired
	case StateAccepted:
		return to == StateTransferring || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateTransferring:
		return to == StateVerifying || to == StateFailed || to == StateCancelled || to == StateExpired
	case StateVerifying:
		return to == StateCompleted || to == StateFailed || to == StateCancelled || to == StateExpired
	default:
		return false
	}
}

// IsTerminalV2 reports whether a direct transfer has nothing left to do.
func IsTerminalV2(state, delivery string) bool {
	if delivery == DeliveryDirect {
		return state == StateCompleted || state == StateFailed || state == StateCancelled ||
			state == StateExpired || state == StateDeclined
	}
	return IsTerminal(state)
}

// IsKnownState accepts only the documented wire names.
func IsKnownState(state string) bool {
	switch state {
	case StateCreated, StateManifestSent, StateAccepted, StateTransferring, StateVerifying,
		StateCompleted, StateClipboardReady, StateFailed, StateCancelled, StatePaused, StateExpired,
		StateOffered, StateDeclined:
		return true
	default:
		return false
	}
}