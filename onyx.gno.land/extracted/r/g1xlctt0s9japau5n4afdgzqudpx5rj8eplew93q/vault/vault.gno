// Vault: a pass-gated room of Tavern Commons (Wristband, a Propforge feature).
//
// The Vault keeps only its own entry receipts. Pass state is read from the
// Propforge realm (the Wristband issuer) through the non-crossing IsValid and GetPassView calls;
// this realm never copies or mutates issuer state. It is also the template
// for any gated room: copy it, change the constants, list it in Commons.
//
// Door rule: Enter succeeds only if propforge.IsValid(passID, caller, VenueID)
// is true right now. A pass scoped to another venue is refused; a pass scoped
// "*" opens every room.
package vault

import (
	"bytes"
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/manifest"
	"gno.land/r/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/propforge"
)

const (
	VenueID     = "vault"
	VenueName   = "The Vault"
	maxReceipts = 100
)

// Receipt is this room's local proof that it read issuer state at entry time.
type Receipt struct {
	PassID        string
	Visitor       address
	At            int64
	StatusAtEntry string
}

var receipts []*Receipt

// Layout tells the 3D village how to draw this room (fixed kit only).
func Layout() string {
	return manifest.Layout{
		Theme:   "vault",
		Props:   []string{"chest", "banner", "table"},
		Actions: []string{"reward"},
	}.String()
}

// Enter gates entry on the issuer's live pass state and records a receipt only
// on success. A failed call writes nothing.
func Enter(cur realm, passID string) (bool, error) {
	caller := cur.Previous().Address()

	v, ok := propforge.GetPassView(passID)
	if !ok {
		return false, errors.New("vault: pass not found")
	}
	if !propforge.IsValid(passID, caller, VenueID) {
		return false, errors.New("vault: pass not valid")
	}

	receipts = append(receipts, &Receipt{
		PassID:        passID,
		Visitor:       caller,
		At:            time.Now().Unix(),
		StatusAtEntry: v.Status.String(),
	})
	if len(receipts) > maxReceipts {
		receipts = receipts[len(receipts)-maxReceipts:]
	}

	chain.Emit(
		"Entry",
		"venueID", VenueID,
		"passID", passID,
		"visitor", caller.String(),
		"status", v.Status.String(),
	)
	return true, nil
}

// EntryCount returns the number of recorded entries. Non-crossing.
func EntryCount() int {
	return len(receipts)
}

// Render serves the room page and the pass-scoped door page.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "pass/"):
		return renderPass(strings.TrimPrefix(path, "pass/"))
	default:
		return "# Not found\n\nNo such " + VenueName + " page.\n"
	}
}

func renderHome() string {
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(VenueName)
	b.WriteString("\n\n🔒 Wristband holders only. Pass state is read from the [issuer](/r/dev/propforge:band).\n\n")
	b.WriteString("- Venue ID: `")
	b.WriteString(VenueID)
	b.WriteString("`\n- Village: [Tavern Commons](/r/dev/commons)\n- Entry: `Enter(cur, passID)`\n\n## Recent entries\n\n")
	if len(receipts) == 0 {
		b.WriteString("_No entries yet._\n")
		return b.String()
	}
	b.WriteString("| Pass | Visitor | Status | At |\n|---|---|---|---|\n")
	shown := 0
	for i := len(receipts) - 1; i >= 0 && shown < 10; i-- {
		r := receipts[i]
		b.WriteString("| ")
		b.WriteString(r.PassID)
		b.WriteString(" | `")
		b.WriteString(r.Visitor.String())
		b.WriteString("` | ")
		b.WriteString(r.StatusAtEntry)
		b.WriteString(" | `")
		b.WriteString(strconv.FormatInt(r.At, 10))
		b.WriteString("` |\n")
		shown++
	}
	return b.String()
}

func renderPass(passID string) string {
	var b bytes.Buffer
	b.WriteString("# ")
	b.WriteString(VenueName)
	b.WriteString(" - pass `")
	b.WriteString(passID)
	b.WriteString("`\n\n")

	v, ok := propforge.GetPassView(passID)
	if !ok {
		b.WriteString("_Unknown pass._\n")
		return b.String()
	}

	status := v.Status.String()
	open := propforge.IsValid(passID, v.Holder, VenueID)
	reason := status
	switch {
	case open && status == "lent":
		reason = "delegate"
	case open:
		reason = "owner"
	case status != "revoked" && status != "expired":
		reason = "scope"
	}

	door := "CLOSED"
	if open {
		door = "OPEN"
	}
	b.WriteString("- Door: **")
	b.WriteString(door)
	b.WriteString("**\n- Holder: `")
	b.WriteString(v.Holder.String())
	b.WriteString("`\n- Status: **")
	b.WriteString(status)
	b.WriteString("**\n- Reason: `")
	b.WriteString(reason)
	b.WriteString("`\n- Seconds left: **")
	b.WriteString(strconv.FormatInt(v.SecondsLeft, 10))
	b.WriteString("**\n")
	return b.String()
}
