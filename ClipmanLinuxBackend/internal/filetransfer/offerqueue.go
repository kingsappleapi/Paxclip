package filetransfer

import "sync"

// OfferQueue enforces the two admission rules of ADR-009: at most two offers may be waiting on the
// user, and one device may not ring the bell more than three times in a minute. A refusal happens
// before anything is read from the connection, so nothing on disk is touched.
type OfferQueue struct {
	mu      sync.Mutex
	offers  map[string][]int64
	pending int
}

// NewOfferQueue creates an empty queue.
func NewOfferQueue() *OfferQueue {
	return &OfferQueue{offers: map[string][]int64{}}
}

// TryBegin reserves a slot before the dialog opens. The returned reason is stable.
func (q *OfferQueue) TryBegin(deviceID string, nowUnixMs int64) (bool, string, string) {
	q.mu.Lock()
	defer q.mu.Unlock()
	history := q.offers[deviceID]
	if deviceID != "" && len(history) > 0 {
		kept := history[:0]
		for _, at := range history {
			if nowUnixMs-at <= OfferRateLimitWindowMilliseconds {
				kept = append(kept, at)
			}
		}
		history = kept
		q.offers[deviceID] = history
		if len(history) >= OfferRateLimitCount {
			return false, "too_many_offers", "This device offered files too many times in a row. Wait a minute and try again."
		}
	}
	if q.pending >= OfferPendingLimit {
		return false, "busy", "Two offers are already waiting on this device. Answer them first."
	}
	if deviceID != "" {
		q.offers[deviceID] = append(history, nowUnixMs)
	}
	q.pending++
	return true, "", ""
}

// End releases the slot. It must run on every path, including refusals and timeouts.
func (q *OfferQueue) End() {
	q.mu.Lock()
	if q.pending > 0 {
		q.pending--
	}
	q.mu.Unlock()
}

// Pending reports how many offers are waiting.
func (q *OfferQueue) Pending() int {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.pending
}

// Clear forgets the rate history; used when the feature is turned off.
func (q *OfferQueue) Clear() {
	q.mu.Lock()
	q.offers = map[string][]int64{}
	q.pending = 0
	q.mu.Unlock()
}

// SessionGrants remembers the "this session only" permission an unpaired device got when the user
// pressed Save (ADR-007). It lives in memory, expires with the offer TTL, and never reaches
// paired-devices.json.
type SessionGrants struct {
	mu     sync.Mutex
	grants map[string]int64
}

// NewSessionGrants creates an empty grant table.
func NewSessionGrants() *SessionGrants {
	return &SessionGrants{grants: map[string]int64{}}
}

// Grant allows one certificate pin until now+duration.
func (g *SessionGrants) Grant(pin string, nowUnixMs, durationMilliseconds int64) {
	if pin == "" {
		return
	}
	if durationMilliseconds < 0 {
		durationMilliseconds = 0
	}
	g.mu.Lock()
	g.grants[pin] = nowUnixMs + durationMilliseconds
	g.mu.Unlock()
}

// IsGranted reports whether the pin still holds a grant.
func (g *SessionGrants) IsGranted(pin string, nowUnixMs int64) bool {
	if pin == "" {
		return false
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	until, ok := g.grants[pin]
	if !ok {
		return false
	}
	if nowUnixMs > until {
		delete(g.grants, pin)
		return false
	}
	return true
}

// Revoke drops one grant.
func (g *SessionGrants) Revoke(pin string) {
	g.mu.Lock()
	delete(g.grants, pin)
	g.mu.Unlock()
}

// Clear drops every grant.
func (g *SessionGrants) Clear() {
	g.mu.Lock()
	g.grants = map[string]int64{}
	g.mu.Unlock()
}
