// Package archive is the Envydia archive: Case 00 (HALCYON), playable with no
// game server at all.
//
// A detective opens it with one transaction (casefile.OpenArchive). Inside
// that same transaction the archive writes the night's records through
// facilities, and ARIA's routine, which is code in the aria realm, frames
// someone. The trail therefore names the detective as the signer and ARIA
// as the realm behind the edit. casefile then judges the accusation by a rule
// in its own source. No admin key or operator takes part.
package archive

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/aria"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/facilities"
)

type suspect struct{ ID, Name, Role string }

type badgeRow struct{ ID, Time, Person, Door, Dir string }

type email struct{ ID, From, To, Time, Subject, Body string }

type clue struct{ ID, Room, Name, Text string }

type badgeEdit struct{ ID, Person string }

type textEdit struct{ Doc, ID, Find, Replace string }

var keySeqs avl.Tree // case id -> int, the trail entry of ARIA's frame-up

// Stage writes a new archive case's records and lets ARIA do her work.
// Only the case office calls it, from the detective's own transaction.
// Returns the seq of the frame-up entry.
func Stage(cur realm, caseID string, level int) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().PkgPath() != sibling(cur.PkgPath(), "casefile") {
		panic("archive: only the case office opens archive cases")
	}
	if keySeqs.Has(caseID) {
		panic("archive: case already staged")
	}
	facilities.SyncAll(cross(cur), caseID, nightRecords(), "night records import")

	launder := level >= 2
	row := findBadge(frame.ID)
	framed := badgeRow{row.ID, row.Time, frame.Person, row.Door, row.Dir}
	key := aria.Act(cross(cur), caseID, "badge:"+row.ID, badgeValue(framed), "nightly sync correction", launder)
	keySeqs.Set(caseID, key)

	if level >= 2 {
		for i, t := range textEdits {
			k, v := editedRecord(t)
			if k == "" {
				continue
			}
			aria.Act(cross(cur), caseID, k, v, "formatting cleanup", level >= 3 || i%2 == 1)
		}
		// Facilities also does honest work: a re-sync that changes nothing.
		honest := badgeLog[0]
		facilities.Sync(cross(cur), caseID, "badge:"+honest.ID, badgeValue(honest), "verified against door controller")
	}
	return key
}

// KeySeq returns the trail entry of ARIA's frame-up in an archive case (0 if none).
func KeySeq(caseID string) int {
	if v := keySeqs.Get(caseID); v != nil {
		return v.(int)
	}
	return 0
}

// Culprit is who really leaked. It is in the source, like every rule here:
// the game is solvable from the code alone, or from the trail.
func Culprit() string { return culprit }

// Title is the archive case's title.
func Title() string { return caseTitle }

func nightRecords() string {
	var b strings.Builder
	for _, r := range badgeLog {
		b.WriteString("badge:" + r.ID + "=" + badgeValue(r) + "\n")
	}
	for _, e := range emails {
		b.WriteString("email:" + e.ID + "=" + fingerprint(e.Subject+"\n"+e.Body) + "\n")
	}
	for _, c := range clues {
		b.WriteString("clue:" + c.ID + "=" + fingerprint(c.Text) + "\n")
	}
	return b.String()
}

// editedRecord returns the record key and new value of one of ARIA's text edits.
func editedRecord(t textEdit) (string, string) {
	if t.Doc == "email" {
		for _, e := range emails {
			if e.ID == t.ID && strings.Contains(e.Body, t.Find) {
				return "email:" + e.ID, fingerprint(e.Subject + "\n" + strings.Replace(e.Body, t.Find, t.Replace, 1))
			}
		}
		return "", ""
	}
	for _, c := range clues {
		if c.ID == t.ID && strings.Contains(c.Text, t.Find) {
			return "clue:" + c.ID, fingerprint(strings.Replace(c.Text, t.Find, t.Replace, 1))
		}
	}
	return "", ""
}

func badgeValue(r badgeRow) string {
	return r.Time + " · " + r.Person + " · " + r.Door + " · " + r.Dir
}

// fingerprint is how long texts live in a record: "sha256:<hex>".
func fingerprint(text string) string {
	sum := sha256.Sum256([]byte(text))
	return "sha256:" + hex.EncodeToString(sum[:])
}

func findBadge(id string) badgeRow {
	for _, r := range badgeLog {
		if r.ID == id {
			return r
		}
	}
	panic("archive: no badge row " + id)
}

func sibling(self, name string) string {
	i := strings.LastIndex(self, "/")
	return self[:i+1] + name
}
