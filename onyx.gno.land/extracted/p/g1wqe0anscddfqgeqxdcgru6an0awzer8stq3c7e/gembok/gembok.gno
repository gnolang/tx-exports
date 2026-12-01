// Package gembok ("padlock") provides /p/ objects that only their owner
// realm can mutate, even when a pointer to them leaks.
//
// # Why
//
// Under the interrealm rules of Gno v1.8 (borrow rule #2, see
// docs/resources/gno-interrealm.md and gno-security-guide.md §5.1a), a
// method of a /p/ type called on an object stored in realm V runs with V's
// storage authority, whoever the caller is. The documented advice is: never
// hand out a pointer to mutable state. Gembok is a second line for when that
// advice is broken by accident: every mutator also asks for the caller's live
// realm value and refuses anyone but the owner realm, so a leaked handle
// fails closed.
//
// # Why the API is Inc(0, cur)
//
// A function whose first parameter has type realm is a crossing function, and
// a /p/ package cannot declare those. Gembok's mutators must not cross: they
// run inside the caller's frame and only inspect the caller's cur. The leading
// `_ int` keeps them plain functions. This is the same token-style convention
// as grc20 (`teller.Transfer(0, cur, to, amount)`) and ownable
// (`TransferOwnership(0, cur, newOwner)`); see effective-gno.md, "Construct
// safe objects".
//
// # Ownership model
//
// The owner is the realm (package path, any `#sub` suffix dropped) whose live
// cur created the object. It is bound to code, not to a user address: anyone
// may call the owner realm's crossing functions, and those functions may
// mutate; no other realm's code may, even with a pointer in hand.
//
// A realm value is accepted only if rlm.IsCurrent() (the live frame's own
// cur: not forged, not stale, not a stored copy), it is not a user or
// ephemeral (MsgRun) realm, and its host path equals the owner.
//
// # What Gembok does NOT protect
//
//   - The variable that holds the object. If the owner realm exports a
//     non-crossing function that replaces it, e.g.
//     `func Reset(_ int, rlm realm) { box = gembok.NewCounter(0, rlm) }`,
//     another realm can call it with its own cur and become the owner of the
//     new object (borrow rule #1 runs Reset with the owner realm's storage).
//     Keep holders unexported, mutate them only in crossing functions, and
//     do not export reset/re-create helpers.
//   - Anything done with the owner's cur. Passing cur to foreign code (a hook,
//     an interface method) delegates full authority, by design.
//   - Values stored inside a peta.Map (sub-package gembok/peta). Map guards
//     its own Set/Remove; a pointer to a mutable /p/ object stored as a value
//     is exposed as usual by Get.
//
// These rules are the documented ones; Gembok does not change the VM.
package gembok

// Lock binds an object to the realm that created it. Keep it in an
// unexported field of your own /p/ type and call Check at the top of every
// mutator (see Counter, or gembok/peta for a map built on Lock).
// The zero Lock has no owner and refuses every Check.
type Lock struct {
	owner string
}

// NewLock returns a Lock owned by the realm whose live cur is rlm.
func NewLock(_ int, rlm realm) Lock {
	return Lock{owner: hostOf("NewLock", rlm)}
}

// Owner returns the owner realm's package path ("" for the zero Lock).
func (l Lock) Owner() string { return l.owner }

// Check panics unless rlm is the live cur of the owner realm (or one of its
// cur.Sub identities). Call it before any write. op labels the panic message
// (e.g. "Map.Set").
func (l Lock) Check(_ int, rlm realm, op string) {
	l.check(op, rlm)
}

func (l Lock) check(op string, rlm realm) {
	if l.owner == "" {
		panic("gembok: " + op + ": object has no owner (create it with a New* constructor)")
	}
	got := callerPath(op, rlm)
	// Same host as chain.SplitPkgSubPath, without its cost (~270k gas per
	// call in v1.8): the owner itself, or one of its "<owner>#sub" identities.
	// '#' cannot occur in a real package path.
	if got == l.owner || (len(got) > len(l.owner) && got[len(l.owner)] == '#' && got[:len(l.owner)] == l.owner) {
		return
	}
	panic("gembok: " + op + ": refused, caller " + got + " is not owner " + l.owner)
}

// hostOf returns the validated caller's host path (any "#sub" dropped).
func hostOf(op string, rlm realm) string {
	p := callerPath(op, rlm)
	for i := 0; i < len(p); i++ {
		if p[i] == '#' {
			return p[:i]
		}
	}
	return p
}

// callerPath validates a caller-supplied realm value and returns its PkgPath.
func callerPath(op string, rlm realm) string {
	if rlm == nil {
		panic("gembok: " + op + ": nil realm")
	}
	if !rlm.IsCurrent() {
		panic("gembok: " + op + ": realm value is not the live caller's cur")
	}
	if rlm.IsUser() || rlm.IsEphemeral() {
		panic("gembok: " + op + ": only a code realm can own or mutate, not " + rlm.String())
	}
	p := rlm.PkgPath()
	if p == "" || p[0] == '#' {
		panic("gembok: " + op + ": realm has no package path")
	}
	return p
}
