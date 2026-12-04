// Package giftjar is a small realm that shows other Gno contracts paying into
// Uhodl. Anyone can send GNOT to a Uhodl goal or plan with a short note; the
// gift jar forwards the coins to Uhodl in the same transaction and keeps a
// public wall of the notes.
//
// It uses Uhodl's composability hook: send coins to uhodl.Address(), then call
// uhodl.DepositSent(cross(cur), goalID).
package giftjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	uhodl "gno.land/r/g1pt0p4lsrp3qtm4wq30rvslggyjngagv6vw6qaw/uhodl/v4"
)

type gift struct {
	From   address
	Goal   uint64
	Amount int64
	Note   string
	At     time.Time
}

var gifts []gift

// Gift forwards the ugnot sent with the call into Uhodl goal `goalID`,
// with an optional note of up to 80 characters.
func Gift(cur realm, goalID uint64, note string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("gifts must come straight from a wallet")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("send some GNOT with your gift")
	}
	note = strings.TrimSpace(note)
	if len(note) > 80 {
		panic("keep the note under 80 characters")
	}
	for _, r := range note {
		if r < 32 || r == 127 {
			panic("the note cannot contain control characters")
		}
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), uhodl.Address(), chain.Coins{{"ugnot", amount}})
	uhodl.DepositSent(cross(cur), goalID)

	gifts = append(gifts, gift{From: prev.Address(), Goal: goalID, Amount: amount, Note: note, At: time.Now()})
}

// Count returns the number of gifts sent through the jar.
func Count() int { return len(gifts) }

// Render shows the latest gifts.
func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# 🎁 Gift Jar\n\n")
	sb.WriteString("Send GNOT straight into a friend's Uhodl savings goal, with a note. ")
	sb.WriteString("This realm forwards the coins to Uhodl in the same transaction.\n\n")
	if len(gifts) == 0 {
		sb.WriteString("No gifts yet.\n")
		return sb.String()
	}
	sb.WriteString("| When | To goal | Amount | Note |\n|---|---|---|---|\n")
	for i := len(gifts) - 1; i >= 0 && i >= len(gifts)-20; i-- {
		g := gifts[i]
		sb.WriteString("| " + g.At.UTC().Format("2 Jan 2006") + " | #" + strconv.FormatUint(g.Goal, 10) +
			" | " + strconv.FormatInt(g.Amount/1_000_000, 10) + "." + pad6(g.Amount%1_000_000) + " GNOT | " + escape(g.Note) + " |\n")
	}
	return sb.String()
}

func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	return strings.Repeat("0", 6-len(s)) + s
}

func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '<', '>', '!':
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
