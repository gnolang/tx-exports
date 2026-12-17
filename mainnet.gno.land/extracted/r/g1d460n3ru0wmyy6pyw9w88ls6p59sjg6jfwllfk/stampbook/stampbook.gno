// Package stampbook is an on-chain receipt registry: anyone can stamp a
// content hash with a title, and anyone can verify or endorse a stamp.
// It answers "was this exact work already recorded, by whom, and when?"
// without trusting a screenshot or a platform database.
package stampbook

import (
	"strconv"
	"strings"

	"chain/runtime"
)

type Stamp struct {
	ID          int
	Owner       address
	Title       string
	ContentHash string
	Note        string
	Height      int64
	Endorsements int
	EndorsedBy  map[address]bool
}

var (
	stamps   []*Stamp
	byHash   = map[string]int{}
	nextID   = 1
)

// StampWork records a new receipt. The same content hash can only be
// stamped once, so the first stamper keeps priority.
func StampWork(cur realm, title, contentHash, note string) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("stampbook: direct user call required")
	}
	title = strings.TrimSpace(title)
	contentHash = strings.TrimSpace(contentHash)
	if title == "" || len(title) > 120 {
		panic("stampbook: title must be 1-120 chars")
	}
	if len(contentHash) < 8 || len(contentHash) > 128 {
		panic("stampbook: content hash must be 8-128 chars")
	}
	if len(note) > 280 {
		panic("stampbook: note too long")
	}
	if _, exists := byHash[contentHash]; exists {
		panic("stampbook: hash already stamped")
	}
	s := &Stamp{
		ID:          nextID,
		Owner:       caller.Address(),
		Title:       title,
		ContentHash: contentHash,
		Note:        note,
		Height:      runtime.ChainHeight(),
		EndorsedBy:  map[address]bool{},
	}
	nextID++
	stamps = append(stamps, s)
	byHash[contentHash] = s.ID
	return s.ID
}

// Endorse adds one endorsement per address; the owner cannot self-endorse.
func Endorse(cur realm, id int) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("stampbook: direct user call required")
	}
	s := get(id)
	if s.Owner == caller.Address() {
		panic("stampbook: owner cannot endorse own stamp")
	}
	if s.EndorsedBy[caller.Address()] {
		panic("stampbook: already endorsed")
	}
	s.EndorsedBy[caller.Address()] = true
	s.Endorsements++
	return s.Endorsements
}

func get(id int) *Stamp {
	if id < 1 || id > len(stamps) {
		panic("stampbook: no such stamp")
	}
	return stamps[id-1]
}

// Verify returns the stamp id for a content hash, or 0 if unrecorded.
func Verify(contentHash string) int {
	return byHash[strings.TrimSpace(contentHash)]
}

// Count returns the total number of stamps.
func Count() int { return len(stamps) }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# StampBook\n\n")
	b.WriteString("On-chain receipts for creative and technical work. ")
	b.WriteString("Stamp a content hash once; anyone can verify priority and endorse it.\n\n")
	b.WriteString("Total stamps: **" + strconv.Itoa(len(stamps)) + "**\n\n")
	if len(stamps) == 0 {
		b.WriteString("_No stamps yet. Call `StampWork(title, contentHash, note)` to record the first receipt._\n")
		return b.String()
	}
	b.WriteString("| ID | Title | Owner | Hash | Height | Endorsements |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	start := 0
	if len(stamps) > 50 {
		start = len(stamps) - 50
	}
	for _, s := range stamps[start:] {
		b.WriteString("| " + strconv.Itoa(s.ID) + " | " + escape(s.Title) +
			" | `" + string(s.Owner) + "` | `" + escape(s.ContentHash) +
			"` | " + strconv.FormatInt(s.Height, 10) +
			" | " + strconv.Itoa(s.Endorsements) + " |\n")
	}
	return b.String()
}

func escape(s string) string {
	return strings.ReplaceAll(s, "|", "\\|")
}
