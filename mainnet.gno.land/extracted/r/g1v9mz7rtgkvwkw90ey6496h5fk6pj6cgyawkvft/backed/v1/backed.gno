// Package backed is a small example of a realm built on Dokimi.
//
// It is a public board of claims. Each claim points at one experiment in the
// Dokimi registry, and the board marks a claim as backed only when that
// experiment was closed with the verdict "met". The board keeps no verdicts of
// its own: it asks the registry every time, so a claim can never look better
// than the record behind it.
//
// It uses Dokimi in the two ways open to any realm:
//
//   - it calls the registry realm to read who owns an experiment, its verdict
//     and its measured change;
//   - it imports the rules package for the outcome names and number formats.
//
// The realm holds no coins.
package backed

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	core "gno.land/p/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
	"gno.land/p/nt/avl/v0"
	registry "gno.land/r/g1v9mz7rtgkvwkw90ey6496h5fk6pj6cgyawkvft/dokimi/v1"
)

const (
	// MaxTextLen bounds the text of one claim, in bytes.
	MaxTextLen = 200
	// MaxClaims bounds how many claims the board holds.
	MaxClaims = 500
)

// Standing of a claim, read from the Dokimi registry.
const (
	// Waiting means the experiment behind the claim is still open.
	Waiting = "waiting"
	// Backed means the experiment was closed with the verdict "met".
	Backed = "backed"
	// Unbacked means it was closed as "missed" or "inconclusive".
	Unbacked = "unbacked"
)

// Claim is one public statement tied to a Dokimi experiment.
type Claim struct {
	id         uint64
	experiment uint64 // id in the Dokimi registry
	author     address
	text       string
	height     int64
	at         time.Time
}

var (
	claims = avl.NewTree() // key(id) -> *Claim
	lastID uint64
)

// Post adds a claim about a Dokimi experiment and returns the claim's id.
// Only the owner of that experiment can post a claim about it, so nobody can
// borrow someone else's result.
func Post(cur realm, experiment uint64, text string) uint64 {
	caller := cur.Previous().Address()
	// OwnerOf stops the transaction if the experiment does not exist.
	if registry.OwnerOf(experiment) != caller {
		panic("only the owner of experiment " + strconv.FormatUint(experiment, 10) + " can post a claim about it")
	}
	checkText(text)
	if claims.Size() >= MaxClaims {
		panic("the board is full")
	}

	lastID++
	c := &Claim{
		id:         lastID,
		experiment: experiment,
		author:     caller,
		text:       text,
		height:     runtime.ChainHeight(),
		at:         time.Now(),
	}
	claims.Set(key(c.id), c)

	chain.Emit(
		"ClaimPosted",
		"id", strconv.FormatUint(c.id, 10),
		"experiment", strconv.FormatUint(experiment, 10),
		"author", caller.String(),
	)
	return c.id
}

// Standing returns "waiting", "backed" or "unbacked" for a claim. It is read
// from the Dokimi registry at the moment of the call.
func Standing(id uint64) string {
	return standingOf(mustGet(id).experiment)
}

// IsBacked reports whether the experiment behind a claim met its target.
// Another realm can call it before acting on a claim.
func IsBacked(id uint64) bool {
	return Standing(id) == Backed
}

// ExperimentOf returns the Dokimi experiment a claim points at.
func ExperimentOf(id uint64) uint64 {
	return mustGet(id).experiment
}

// Count returns how many claims have been posted.
func Count() int {
	return claims.Size()
}

// standingOf turns a registry status into a standing.
func standingOf(experiment uint64) string {
	status := registry.Status(experiment)
	if status == "open" {
		return Waiting
	}
	if core.Outcome(status) == core.Met {
		return Backed
	}
	return Unbacked
}

// mustGet returns the claim or stops the transaction.
func mustGet(id uint64) *Claim {
	c, ok := claims.Get(key(id)).(*Claim)
	if !ok {
		panic("claim " + strconv.FormatUint(id, 10) + " not found")
	}
	return c
}

// checkText requires a non-empty single line within MaxTextLen bytes.
func checkText(s string) {
	if s == "" {
		panic("the claim is empty")
	}
	if len(s) > MaxTextLen {
		panic("the claim is longer than " + strconv.Itoa(MaxTextLen) + " bytes")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			panic("the claim must be a single line without control characters")
		}
	}
}

// key turns an id into a fixed-width string so the tree keeps numeric order.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
