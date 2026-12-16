package samego

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// A page view runs every experiment but saves nothing. Recheck runs them all
// inside a transaction and keeps the result, so anyone can see whether Gno's
// answers stay the same from block to block and across chain upgrades.

type recheck struct {
	by     string // who called Recheck
	height int64
	same   int    // experiments that gave real Go's answer
	digest string // first 12 hex digits of sha256 over every Gno answer, in order
}

var (
	rechecks      []recheck // the last 10
	totalRechecks int
	firstDigest   string // Gno's answers at the first recheck
	digestChanges int    // rechecks whose answers differed from the one before
)

// Recheck runs every experiment now, in this transaction, and records the result.
func Recheck(cur realm) string {
	rows := runAll()
	var all strings.Builder
	for _, r := range rows {
		all.WriteString(r.e.id + "\x00" + r.gno + "\n")
	}
	sum := sha256.Sum256([]byte(all.String()))
	c := recheck{
		by:     cur.Previous().Address().String(),
		height: runtime.ChainHeight(),
		same:   countSame(rows),
		digest: hex.EncodeToString(sum[:])[:12],
	}
	note := "the first recheck"
	if totalRechecks == 0 {
		firstDigest = c.digest
	} else {
		if c.digest != rechecks[len(rechecks)-1].digest {
			digestChanges++
		}
		if c.digest == firstDigest {
			note = "unchanged since the first recheck"
		} else {
			note = "different from the first recheck"
		}
	}
	rechecks = append(rechecks, c)
	if len(rechecks) > 10 {
		rechecks = rechecks[len(rechecks)-10:]
	}
	totalRechecks++
	record(kindRecheck, false)
	return "rechecked: " + strconv.Itoa(c.same) + " of " + strconv.Itoa(len(rows)) + " give the same answer; Gno's answers " + c.digest + ", " + note + ", at block " + strconv.FormatInt(c.height, 10)
}

func renderRechecks() string {
	name := realmName()
	var b strings.Builder
	b.WriteString("## Rechecked in a transaction\n\n")
	b.WriteString("This page reruns everything on each view but keeps nothing. [Recheck](/r/" + name + "$help&func=Recheck) reruns all of it inside a transaction and records the result, so the record shows whether Gno's answers hold from block to block and across chain upgrades.\n\n")
	if totalRechecks == 0 {
		b.WriteString("Nobody has rechecked yet.\n\n")
		return b.String()
	}
	b.WriteString("Rechecked " + plural(totalRechecks, "time", "times") + ". ")
	if digestChanges == 0 {
		b.WriteString("Gno's answers were the same every time.\n\n")
	} else {
		b.WriteString("Gno's answers changed " + plural(digestChanges, "time", "times") + " between rechecks.\n\n")
	}
	b.WriteString("| Block | By | Same answer | Gno's answers (sha256) |\n|---|---|---|---|\n")
	for i := len(rechecks) - 1; i >= 0; i-- {
		c := rechecks[i]
		b.WriteString("| " + strconv.FormatInt(c.height, 10) + " | " + short(c.by) + " | " + strconv.Itoa(c.same) + " of " + strconv.Itoa(len(experiments)) + " | `" + c.digest + "` |\n")
	}
	b.WriteString("\n")
	return b.String()
}
