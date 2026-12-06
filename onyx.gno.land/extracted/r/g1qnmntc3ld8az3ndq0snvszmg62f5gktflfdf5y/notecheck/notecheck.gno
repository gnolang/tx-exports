// Package notecheck is another account's realm that asks Crossnotes whether a note is
// shown, in two ways, to measure what Gno's multi-user design saves.
//
// Check reads the note's live status straight from the Crossnotes realm (another user's
// code and data), with its own types, in the same transaction. CheckRelayed is what an
// app has to do when it cannot call another app: a relayer account reads the status off
// chain and posts it here with Report, and the app answers from that copy.
package notecheck

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging"
	crossnotes "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1"
)

// Relayer is the one account allowed to post statuses for the relayed path.
const Relayer address = "g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c"

type answer struct {
	Status bridging.Status
	Height int64
}

var (
	relayed = map[string]answer{} // statuses posted by the relayer
	direct  = map[string]answer{} // last answer of Check
	viaCopy = map[string]answer{} // last answer of CheckRelayed
	checks  int
)

// Check answers from Crossnotes itself: one typed call into another user's realm.
func Check(cur realm, noteID string) string {
	st := crossnotes.GetNote(noteID).Status
	direct[noteID] = answer{st, runtime.ChainHeight()}
	checks++
	return st.String()
}

// Report stores a status the relayer read off chain.
func Report(cur realm, noteID, status string) {
	if cur.Previous().Address() != Relayer {
		panic("notecheck: only the relayer can report")
	}
	relayed[noteID] = answer{bridging.ParseStatus(status), runtime.ChainHeight()}
}

// CheckRelayed answers from the relayer's last copy.
func CheckRelayed(cur realm, noteID string) string {
	a, ok := relayed[noteID]
	if !ok {
		panic("notecheck: the relayer has not reported note " + strconv.Quote(noteID))
	}
	viaCopy[noteID] = answer{a.Status, runtime.ChainHeight()}
	checks++
	return a.Status.String()
}

// Render lists the last answers of both paths.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# notecheck\n\nAsks [Crossnotes](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/crossnotes/v1) whether a note is shown: directly (one call into another user's realm) or from a relayer's copy.\n\n")
	b.WriteString("| Note | Direct | at block | Relayed copy | at block |\n|---|---|---|---|---|\n")
	for id, d := range direct {
		r, ok := viaCopy[id]
		rs, rh := "", ""
		if ok {
			rs, rh = r.Status.String(), strconv.FormatInt(r.Height, 10)
		}
		b.WriteString("| " + id + " | " + d.Status.String() + " | " + strconv.FormatInt(d.Height, 10) + " | " + rs + " | " + rh + " |\n")
	}
	b.WriteString("\n" + strconv.Itoa(checks) + " checks.\n")
	return b.String()
}
