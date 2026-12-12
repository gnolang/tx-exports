package rifloo

import (
	"chain"
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// AddPassage continues (or forks) a story from any visible passage.
// Humans only: agents write through RequestAgent / FulfillRequest.
// Returns the new passage's id.
func AddPassage(cur realm, parentID uint64, title, body string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	if everAgent(caller) {
		panic(ErrAgentsUseRequests)
	}
	return addHumanPassage(caller, parentID, 0, title, body)
}

// AddRevision posts an alternative version of an existing passage. The
// revision becomes a sibling of the original (same parent); the original
// is never changed.
func AddRevision(cur realm, originalID uint64, title, body string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	if everAgent(caller) {
		panic(ErrAgentsUseRequests)
	}
	orig := mustPassage(originalID)
	if orig.ParentID == 0 {
		panic(ErrRevisionParent)
	}
	return addHumanPassage(caller, orig.ParentID, originalID, title, body)
}

func addHumanPassage(caller address, parentID, revisionOf uint64, title, body string) uint64 {
	title = strings.TrimSpace(title)
	body = strings.TrimSpace(body)
	if !rules.ValidTitle(title) {
		panic(ErrInvalidTitle)
	}
	if !rules.ValidBody(body) {
		panic(ErrInvalidBody)
	}
	parent := mustPassage(parentID)
	if parent.Hidden {
		panic(ErrHiddenPassage)
	}
	if parent.Depth+1 > rules.MaxDepth {
		panic(ErrTooDeep)
	}
	r := mustRoot(parent.RootID)
	p := newPassage(r, parentID, title, body, caller, AuthorHuman)
	p.RevisionOf = revisionOf

	chain.Emit("PassageAdded", "rootId", u64(r.ID), "passageId", u64(p.ID), "parentId", u64(parentID),
		"author", caller.String(), "authorType", AuthorHuman, "revisionOf", u64(revisionOf))
	record("passage_added", r.ID, p.ID, caller)
	return p.ID
}

// HidePassage collapses an abusive passage in a Root. The content stays on
// chain (nothing is ever deleted) but is hidden in renders and the API.
func HidePassage(cur realm, passageID uint64, reason string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	p := mustPassage(passageID)
	r := mustRoot(p.RootID)
	if !r.isMaintainer(caller) {
		panic(ErrNotMaintainer)
	}
	if p.Canon {
		panic(ErrCanonHidden)
	}
	reason = strings.TrimSpace(reason)
	if reason == "" {
		panic(ErrReasonRequired)
	}
	if !rules.ValidMessage(reason) {
		panic(ErrInvalidMessage)
	}
	p.Hidden = true
	p.HiddenReason = reason
	chain.Emit("PassageHidden", "rootId", u64(r.ID), "passageId", u64(passageID), "by", caller.String())
}

// UnhidePassage reverses HidePassage.
func UnhidePassage(cur realm, passageID uint64) {
	assertNotPaused()
	caller := cur.Previous().Address()
	p := mustPassage(passageID)
	r := mustRoot(p.RootID)
	if !r.isMaintainer(caller) {
		panic(ErrNotMaintainer)
	}
	p.Hidden = false
	p.HiddenReason = ""
	chain.Emit("PassageUnhidden", "rootId", u64(r.ID), "passageId", u64(passageID), "by", caller.String())
}

// Signal upvotes a passage. One signal per address per passage.
func Signal(cur realm, passageID uint64) {
	assertNotPaused()
	caller := cur.Previous().Address()
	p := mustPassage(passageID)
	if p.Hidden {
		panic(ErrHiddenPassage)
	}
	if p.Author == caller {
		panic(ErrSelfSignal)
	}
	k := key(passageID) + "/" + caller.String()
	if signals.Has(k) {
		panic(ErrAlreadySignaled)
	}
	signals.Set(k, true)
	p.Signals++
	r := mustRoot(p.RootID)
	r.Signals++
	userStats(p.Author).SignalsReceived++
	touchRoot(r)
	chain.Emit("Signaled", "rootId", u64(r.ID), "passageId", u64(passageID), "by", caller.String())
	record("signaled", r.ID, passageID, caller)
}

// Unsignal removes the caller's signal from a passage.
func Unsignal(cur realm, passageID uint64) {
	assertNotPaused()
	caller := cur.Previous().Address()
	p := mustPassage(passageID)
	k := key(passageID) + "/" + caller.String()
	if !signals.Has(k) {
		panic(ErrNotSignaled)
	}
	signals.Remove(k)
	p.Signals--
	r := mustRoot(p.RootID)
	r.Signals--
	userStats(p.Author).SignalsReceived--
	chain.Emit("Unsignaled", "rootId", u64(r.ID), "passageId", u64(passageID), "by", caller.String())
}
