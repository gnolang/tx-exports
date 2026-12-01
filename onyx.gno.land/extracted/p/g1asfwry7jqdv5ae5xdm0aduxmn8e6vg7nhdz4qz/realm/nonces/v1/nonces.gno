// Package nonces tracks one-time request numbers with a bounded replay window.
package nonces

const WindowSize = 64

// Window records the highest accepted nonce and its 63 predecessors. A zero
// value is ready to use. Keep one window per authenticated subject and scope.
type Window struct {
	highest uint64
	seen    uint64
}

// Use accepts a positive nonce once while it is in the window. Accepting a
// higher nonce advances the window. Persist the returned value with the action.
func (w Window) Use(nonce uint64) (Window, bool) {
	if nonce == 0 {
		return w, false
	}
	if nonce > w.highest {
		distance := nonce - w.highest
		if distance >= WindowSize {
			w.seen = 1
		} else {
			w.seen = w.seen<<distance | 1
		}
		w.highest = nonce
		return w, true
	}
	distance := w.highest - nonce
	if distance >= WindowSize {
		return w, false
	}
	bit := uint64(1) << distance
	if w.seen&bit != 0 {
		return w, false
	}
	w.seen |= bit
	return w, true
}
