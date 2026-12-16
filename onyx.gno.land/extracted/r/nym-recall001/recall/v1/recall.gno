// Package recall is a registry of recall notices for published code.
//
// Code on gno.land cannot be changed after it is published, so a publisher
// who finds a flaw can only publish a replacement and hope that users notice.
// Here the publisher of a path can mark it deprecated or recalled and name a
// successor. Other realms call Guard to stop themselves from running on a
// recalled dependency.
//
// Only whoever controls a path's namespace can issue notices for it. Anyone
// can file a report about any path, but a report is a claim by its author: it
// is shown apart from notices and never affects Guard.
package recall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-recall001/notice/v1"
	"gno.land/r/sys/users"
)

// maxHops bounds how many successors are followed from any path.
const maxHops = 16

// entry is the append-only notice history of one path.
type entry struct {
	revisions []notice.Status
}

func (e *entry) latest() notice.Status {
	return e.revisions[len(e.revisions)-1]
}

// feedItem points at one revision of one path.
type feedItem struct {
	path     string
	revision int
}

var (
	entries = avl.NewTree() // path -> *entry
	feed    = avl.NewTree() // sequence key -> feedItem, oldest first
)

// Deprecate marks path as superseded. It still passes Guard.
// The successor is optional; the reason is required.
func Deprecate(cur realm, path, successor, reason string) {
	issue(0, cur, notice.Deprecated, path, successor, reason)
}

// Recall marks path as unsafe to rely on. Guard stops on it from now on.
// The successor is optional; the reason is required.
func Recall(cur realm, path, successor, reason string) {
	issue(0, cur, notice.Recalled, path, successor, reason)
}

// Reinstate lifts the notice in force on path. The history stays.
func Reinstate(cur realm, path, reason string) {
	if Get(path).Level == notice.Active {
		panic("recall: there is no notice in force on " + path)
	}
	issue(0, cur, notice.Active, path, "", reason)
}

func issue(_ int, rlm realm, level notice.Level, path, successor, reason string) {
	if !rlm.IsCurrent() {
		panic("recall: stale realm value")
	}
	caller := rlm.Previous().Address()
	p := mustParse(path)
	if !Controls(caller, p.Namespace) {
		panic("recall: " + caller.String() + " does not control the namespace " + p.Namespace)
	}
	checkText("reason", reason, 1, 280)
	if successor != "" {
		checkSuccessor(path, successor)
	}

	e, _ := entries.Get(path).(*entry)
	if e == nil {
		e = &entry{}
		entries.Set(path, e)
	}
	s := notice.Status{
		Path:      path,
		Level:     level,
		Reason:    reason,
		Successor: successor,
		Revision:  len(e.revisions) + 1,
		IssuedBy:  caller,
		Height:    runtime.ChainHeight(),
		Time:      time.Now().Unix(),
	}
	e.revisions = append(e.revisions, s)
	feed.Set(seqKey(feed.Size()+1), feedItem{path, s.Revision})

	chain.Emit("Notice",
		"path", path,
		"level", level.String(),
		"successor", successor,
		"revision", strconv.Itoa(s.Revision),
		"by", caller.String(),
	)
}

// checkSuccessor refuses a successor that would lead back to path. Every edge
// passes through here, so the successor graph never contains a cycle.
func checkSuccessor(path, successor string) {
	mustParse(successor)
	next := successor
	for hops := 0; next != ""; hops++ {
		if next == path {
			panic("recall: that successor leads back to " + path)
		}
		if hops == maxHops {
			panic("recall: the successor chain is too long")
		}
		next = Get(next).Successor
	}
}

// Controls reports whether addr speaks for a namespace: it is the address the
// namespace is named after, or the owner of that name in r/sys/users.
//
// This follows the chain's own rule for who may publish under a namespace,
// with one deliberate difference. An owner who has since renamed keeps control
// here, because code published under the old name still exists and the old name
// can never be registered by anyone else.
func Controls(addr address, namespace string) bool {
	if !addr.IsValid() {
		return false
	}
	if addr.String() == namespace {
		return true
	}
	user, _ := users.ResolveName(namespace)
	return user != nil && user.Addr() == addr
}

func mustParse(path string) notice.Path {
	p, err := notice.ParsePath(path)
	if err != nil {
		panic("recall: " + strconv.Quote(path) + " is " + err.Error())
	}
	return p
}

// seqKey turns a sequence number into a key that sorts numerically.
func seqKey(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
