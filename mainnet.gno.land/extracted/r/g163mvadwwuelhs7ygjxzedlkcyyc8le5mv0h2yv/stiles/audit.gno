package stiles

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
)

// MaxAuditRecords bounds the records one audit call reads and replays.
// Replay is O(n log n) with a Tally, but every record is still read through
// the realm's own getter, so one call stays bounded.
const MaxAuditRecords = 100

// maxAuditNotes is how many mismatch lines a recorded checkpoint keeps.
const maxAuditNotes = 5

// auditState is a realm's recorded live audit: records [0, Cursor) have been
// replayed, Tally holds the scoring state after them, and Mismatches counts
// what failed. RecordLiveAudit advances it; AuditLive extends a fork of it
// read-only, so an audit never has to start again from record 1.
type auditState struct {
	Cursor     int
	Tally      *rules.Tally
	LastHeight int64
	Mismatches int
	First      []string // the first maxAuditNotes mismatch lines
	At         int64    // block of the last RecordLiveAudit
}

// auditNote is one mismatch line and the ledger index of its record.
type auditNote struct {
	Index int
	Line  string
}

// auditStep replays the records the getter returns from index st.Cursor
// onward, at most MaxAuditRecords of them, into st (which it changes). It
// returns the mismatches for those records, how many it read, and whether the
// ledger has more records past them.
//
// Each record must:
//   - carry the next sequence number (seq = index+1), so the getter can't
//     skip, repeat or reorder records between audit calls;
//   - claim the rule version that was active at its height (a record scored
//     under a still-pending or cancelled version is a mismatch, so the
//     MinDelay notice can't be skipped);
//   - not go back in height;
//   - carry the points the claimed rules award (rules.Tally.Check).
func auditStep(r *Realm, st *auditState) ([]auditNote, int, bool) {
	log := r.ledger(st.Cursor, MaxAuditRecords+1) // the target's own code, under its own authority
	more := len(log) > MaxAuditRecords
	if more {
		log = log[:MaxAuditRecords]
	}
	lookup := lookupVersion(r)
	var notes []auditNote
	for k, rec := range log {
		i := st.Cursor + k
		who := "seq " + i64(rec.Seq) + " " + rec.Actor.String() + ": "
		bad := ""
		switch {
		case rec.Seq != int64(i+1):
			bad = who + "is record " + strconv.Itoa(i+1) + " of the ledger; the getter skipped, repeated or reordered records"
		case rec.RuleVersion != versionAt(r, rec.Height):
			bad = who + "claims rules v" + strconv.Itoa(rec.RuleVersion) + ", but v" +
				strconv.Itoa(versionAt(r, rec.Height)) + " was active at block " + i64(rec.Height)
		case i > 0 && rec.Height < st.LastHeight:
			bad = who + "height " + i64(rec.Height) + " is before the previous record's " + i64(st.LastHeight)
		}
		m, mismatch := st.Tally.Check(rec, lookup)
		if bad == "" && mismatch {
			bad = m.String()
		}
		if bad != "" {
			notes = append(notes, auditNote{Index: i, Line: bad})
		}
		st.LastHeight = rec.Height
	}
	st.Cursor += len(log)
	return notes, len(log), more
}

// AuditLive replays the production ledger, read through the getter the realm
// registered, against the published rules. It writes nothing.
//
// It starts from the recorded checkpoint (RecordLiveAudit), so it never has to
// replay from record 1, and audits at most MaxAuditRecords further records.
// Mismatches among the records it audits in [from, from+limit) are listed;
// limit < 1 means all of them. The report says what the checkpoint already
// covered and how many records it didn't reach. It proves the ledger is
// consistent with the published rules; a dishonest getter can still lie
// about its own ledger.
func AuditLive(path string, from, limit int) string {
	r := mustRealm(path)
	if from < 0 {
		from = 0
	}
	end := int(^uint(0) >> 1)
	if limit >= 1 && from+limit > from {
		end = from + limit
	}
	st := &auditState{Tally: rules.NewTally()}
	var b strings.Builder
	if a := r.audit; a != nil {
		st = &auditState{Cursor: a.Cursor, Tally: a.Tally.Fork(), LastHeight: a.LastHeight}
		b.WriteString("recorded at block " + i64(a.At) + ": records 1-" + strconv.Itoa(a.Cursor) +
			", " + plural(a.Mismatches, "mismatch") + "\n")
		for _, l := range a.First {
			b.WriteString("  " + l + "\n")
		}
		if a.Mismatches > len(a.First) {
			b.WriteString("  ...and " + strconv.Itoa(a.Mismatches-len(a.First)) + " more\n")
		}
	}
	start := st.Cursor
	notes, n, more := auditStep(r, st)
	if n == 0 {
		b.WriteString("audited 0 new records of " + path + ": no mismatches")
	} else {
		// keep the mismatches whose record's ledger index is in [from, end)
		// (the index, not the Seq the record claims, which the getter controls)
		var kept []string
		for _, nt := range notes {
			if nt.Index >= from && nt.Index < end {
				kept = append(kept, nt.Line)
			}
		}
		b.WriteString("audited records " + strconv.Itoa(start+1) + "-" + strconv.Itoa(start+n) + " of " + path + ": ")
		if len(kept) == 0 {
			b.WriteString("no mismatches")
		} else {
			b.WriteString(plural(len(kept), "mismatch") + "\n" + strings.Join(kept, "\n"))
		}
	}
	if more {
		b.WriteString("\nnot audited: records after " + strconv.Itoa(start+n) +
			" (one audit reads " + strconv.Itoa(MaxAuditRecords) + " records; RecordLiveAudit saves the progress)")
	}
	return b.String()
}

// RecordLiveAudit advances the realm's recorded audit by up to
// MaxAuditRecords records and appends a LIVE_AUDIT record with the result
// (FR-22). Anyone may call it; it reads the realm's own getter, so the realm's
// code runs under the realm's authority and can only change its own state.
func RecordLiveAudit(cur realm, path string) string {
	r := mustRealm(path)
	if r.audit == nil {
		r.audit = &auditState{Tally: rules.NewTally()}
	}
	st := r.audit
	start := st.Cursor
	var notes []auditNote
	var n int
	if err := safeCall(func() { notes, n, _ = auditStep(r, st) }); err != nil {
		fail(ErrHarness, path+": the ledger getter failed: "+err.Error())
	}
	if n == 0 {
		fail(ErrNothingToAudit, path+" has no records past "+strconv.Itoa(start))
	}
	st.Mismatches += len(notes)
	for _, nt := range notes {
		if len(st.First) < maxAuditNotes {
			st.First = append(st.First, auditLine(nt.Line))
		}
	}
	st.At = runtime.ChainHeight()
	ref := "records " + strconv.Itoa(start+1) + "-" + strconv.Itoa(st.Cursor) + ": " + plural(len(notes), "mismatch")
	appendRecord(r, KindLiveAudit, ref, activeVersion(r))
	chain.Emit("LiveAudit", "realm", path, "from", strconv.Itoa(start+1), "to", strconv.Itoa(st.Cursor),
		"mismatches", strconv.Itoa(len(notes)))
	return ref
}

// versionAt is the rule version that was active at height h: the highest
// uncancelled version whose ActivateAt is at or below h.
func versionAt(r *Realm, h int64) int {
	for i := len(r.Versions) - 1; i >= 0; i-- {
		v := r.Versions[i]
		if !v.Cancelled && v.ActivateAt <= h {
			return i + 1
		}
	}
	return 1
}

// maxAuditLine bounds a saved mismatch note: it quotes the audited realm's
// own ledger (actors, ops), which the caller of RecordLiveAudit pays to store.
const maxAuditLine = 200

// auditLine is a mismatch note fit to store: one line of printable text
// (control characters become spaces), at most maxAuditLine bytes plus "...".
func auditLine(s string) string {
	var b strings.Builder
	for _, c := range clean(s) {
		if c < 0x20 || c == 0x7f {
			c = ' '
		}
		b.WriteRune(c)
	}
	out := b.String()
	if len(out) <= maxAuditLine {
		return out
	}
	cut := maxAuditLine
	for cut > 0 && !utf8.RuneStart(out[cut]) {
		cut--
	}
	return out[:cut] + "..."
}
