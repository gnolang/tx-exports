package antibody

import (
	"chain"
	"chain/runtime"
	"strconv"
)

const (
	resultUnchecked = "unchecked"
	resultPass      = "pass"
	resultFail      = "fail"

	maxIDLen = 48
)

type invariant struct {
	id      string
	check   func() bool
	enabled bool
	last    string
}

// Guard runs fn under the Shield (FR-G-10). Pass 0 and the adopting realm's
// own cur as rlm, so rlm.Previous() is the caller being checked. In order it:
//
//  1. rejects with PAUSED unless the Shield is Active and any external
//     Breaker (SetBreaker) is not paused,
//  2. rejects with BLOCKED if the caller matches a subscribed antibody,
//     unless the caller is a trusted realm (TrustCaller, FR-G-15),
//  3. runs fn,
//  4. evaluates every enabled invariant in registration order, rejecting
//     with INVARIANT at the first failure (FR-G-21),
//  5. rejects with RATE if any meter's window sum exceeds its limit
//     (meters are updated by fn through Meter.Add).
//
// A rejection panics, which reverts every state change fn made (SRS C-2).
// Nested guarded calls inside fn skip steps 1, 2, 4 and 5; the outermost
// Guard checks once on exit (FR-G-14). Trusted callers skip only step 2:
// invariants and meters always apply.
func (s *Shield) Guard(_ int, rlm realm, fn func()) {
	outer := s.depth == 0
	var addr address
	var path string
	if outer {
		if s.state != Active {
			reject(CodePaused, "breaker", s.state.String()+": "+s.lastTripReason)
		}
		if s.breaker != nil && s.breaker.IsPaused() {
			reject(CodePaused, "external-breaker", "delegated breaker is paused")
		}
		addr, path = callerOf(0, rlm)
		if !s.isTrusted(path) {
			s.checkBlocked(addr, path)
		}
	}

	s.depth++
	func() {
		defer func() { s.depth-- }()
		fn()
	}()
	if !outer {
		return
	}

	for _, inv := range s.invariants {
		if !inv.enabled {
			continue
		}
		if !inv.check() {
			s.rejectSignal(CodeInvariant, inv.id, "post-call check failed", addr, path)
		}
		inv.last = resultPass
	}
	for _, m := range s.meters {
		if !m.enabled {
			continue
		}
		if used, over := m.usage(); over {
			s.rejectSignal(CodeRate, m.id, "used="+strconv.FormatInt(used, 10)+" limit="+strconv.FormatInt(m.limit, 10), addr, path)
		}
	}
}

// callerOf returns the caller's address and, when the caller is a code
// realm, its package path (FR-G-32). Direct user calls and MsgRun scripts
// both resolve to the signing user with an empty path.
func callerOf(_ int, rlm realm) (address, string) {
	prev := rlm.Previous()
	if prev.IsUser() {
		return prev.Address(), ""
	}
	if prev.IsEphemeral() {
		if origin := prev.Previous(); origin != nil {
			return origin.Address(), ""
		}
		return prev.Address(), ""
	}
	return prev.Address(), prev.PkgPath()
}

func (s *Shield) checkBlocked(addr address, path string) {
	for _, sub := range s.subs {
		blocked, id := sub.check(addr, path, sub.minSeverity)
		if blocked && !s.isIgnored(id) {
			reject(CodeBlocked, id, "caller "+addr.String()+" matched registry "+sub.name)
		}
	}
}

// EventReject is the type of the event emitted before an attack-signal
// rejection (FR-G-12).
const EventReject = "AntibodyReject"

// rejectSignal emits an AntibodyReject event, then panics (FR-G-12). Only
// INVARIANT and RATE are attack signals. The panic reverts the transaction,
// and Gno v1.8 drops events of failed transactions, so the watcher must
// still parse the error string (FR-W-03); the event is for chains or
// simulations that keep it.
func (s *Shield) rejectSignal(code, rule, detail string, caller address, callerPath string) {
	chain.Emit(EventReject,
		"code", code,
		"rule", rule,
		"caller", caller.String(),
		"callerPath", callerPath,
		"height", strconv.FormatInt(runtime.ChainHeight(), 10),
	)
	reject(code, rule, detail)
}

// reject panics with the structured message of FR-G-11.
func reject(code, rule, detail string) {
	panic("ANTIBODY:" + code + ":" + rule + ":" + detail)
}

// Invariant registers a post-call check (FR-G-20). ids are unique slugs of
// lowercase letters, digits and dashes. check must be O(1) over maintained
// totals (SRS C-3) and must not mutate state.
func (s *Shield) Invariant(id string, check func() bool) {
	mustSlug(id)
	if check == nil {
		panic("antibody: nil invariant check")
	}
	if s.findInvariant(id) != nil || s.findMeter(id) != nil {
		panic("antibody: duplicate check id " + id)
	}
	s.invariants = append(s.invariants, &invariant{id: id, check: check, enabled: true, last: resultUnchecked})
}

// SetInvariantEnabled disables or re-enables an invariant at runtime
// (FR-G-24). Owner only; the change shows in Status and Render.
func (s *Shield) SetInvariantEnabled(_ int, rlm realm, id string, enabled bool) {
	s.mustOwner(0, rlm)
	inv := s.findInvariant(id)
	if inv == nil {
		panic("antibody: unknown invariant " + id)
	}
	inv.enabled = enabled
}

func (s *Shield) findInvariant(id string) *invariant {
	for _, inv := range s.invariants {
		if inv.id == id {
			return inv
		}
	}
	return nil
}

// Subscribe makes every guarded call consult a threat registry (FR-G-30,
// FR-G-31). name labels the registry in rejections; minSeverity (1-3) is
// passed to check.
func (s *Shield) Subscribe(name string, check BlockCheck, minSeverity int) {
	if check == nil {
		panic("antibody: nil BlockCheck")
	}
	if minSeverity < 1 || minSeverity > 3 {
		panic("antibody: minSeverity must be 1..3")
	}
	mustSlug(name)
	for _, sub := range s.subs {
		if sub.name == name {
			panic("antibody: duplicate subscription " + name)
		}
	}
	s.subs = append(s.subs, &subscription{name: name, check: check, minSeverity: minSeverity})
}

func mustSlug(id string) {
	if id == "" || len(id) > maxIDLen {
		panic("antibody: id must be 1.." + strconv.Itoa(maxIDLen) + " characters")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			panic("antibody: id " + strconv.Quote(id) + " must use a-z, 0-9 and -")
		}
	}
}

// TrustCaller exempts a calling code realm from antibody (BLOCKED) checks,
// for the realm's own helper realms (FR-G-15). Invariants, meters and the
// pause switch still apply to it. Call from init, like Invariant.
func (s *Shield) TrustCaller(realmPath string) {
	if realmPath == "" {
		panic("antibody: TrustCaller needs a realm path")
	}
	if !s.isTrusted(realmPath) {
		s.trusted = append(s.trusted, realmPath)
	}
}

// UntrustCaller removes a trusted realm. Owner only.
func (s *Shield) UntrustCaller(_ int, rlm realm, realmPath string) {
	s.mustOwner(0, rlm)
	for i, p := range s.trusted {
		if p == realmPath {
			s.trusted = append(s.trusted[:i], s.trusted[i+1:]...)
			return
		}
	}
}

func (s *Shield) isTrusted(path string) bool {
	if path == "" {
		return false // users and MsgRun are never trusted
	}
	for _, p := range s.trusted {
		if p == path {
			return true
		}
	}
	return false
}
