package stiles

import (
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
)

// MaxAuditRecords bounds one live audit: Replay is O(n^2) and must start at
// record 0, because cooldowns, nonces and caps depend on earlier records.
const MaxAuditRecords = 200

// AuditLive replays the production ledger, read through the getter the realm
// registered, and reports the records in [from, from+limit) that fail a check:
//
//   - the record claims the rule version that was active at its height (a
//     record scored under a still-pending or cancelled version is a mismatch,
//     so the MinDelay notice can't be skipped);
//   - heights never go backwards;
//   - its points equal what the claimed rules award (rules.Replay).
//
// It writes nothing. Replay is O(n^2) and must start at record 0, so at most
// MaxAuditRecords records are audited, and the report says how many exist
// beyond that. It proves the ledger is consistent with the published rules;
// a dishonest getter can still lie about its own ledger.
func AuditLive(path string, from, limit int) string {
	r := mustRealm(path)
	if from < 0 {
		from = 0
	}
	if limit < 1 {
		limit = MaxAuditRecords
	}
	end := from + limit
	if end > MaxAuditRecords {
		end = MaxAuditRecords
	}
	// One extra record tells us whether the ledger goes past the audit window.
	log := r.ledger(0, MaxAuditRecords+1) // the target's own code, under its own authority
	more := len(log) > MaxAuditRecords
	if more {
		log = log[:MaxAuditRecords]
	}
	if end > len(log) {
		end = len(log)
	}
	copied := make([]rules.ActionRecord, len(log))
	copy(copied, log)

	bad := map[int64]string{}
	var order []int64
	note := func(seq int64, msg string) {
		if _, seen := bad[seq]; !seen {
			order = append(order, seq)
			bad[seq] = msg
		}
	}
	var lastHeight int64
	for i, rec := range copied {
		if i < from || i >= end {
			lastHeight = rec.Height
			continue
		}
		if want := versionAt(r, rec.Height); rec.RuleVersion != want {
			note(rec.Seq, "seq "+i64(rec.Seq)+" "+rec.Actor.String()+": claims rules v"+strconv.Itoa(rec.RuleVersion)+
				", but v"+strconv.Itoa(want)+" was active at block "+i64(rec.Height))
		}
		if i > 0 && rec.Height < lastHeight {
			note(rec.Seq, "seq "+i64(rec.Seq)+" "+rec.Actor.String()+": height "+i64(rec.Height)+
				" is before the previous record's "+i64(lastHeight))
		}
		lastHeight = rec.Height
	}
	for _, m := range rules.Replay(copied, lookupVersion(r)) {
		if idx := int(m.Seq) - 1; idx >= from && idx < end {
			note(m.Seq, m.String())
		}
	}

	var head string
	if end <= from {
		head = "audited 0 records of " + path + ": "
	} else {
		head = "audited records " + strconv.Itoa(from+1) + "-" + strconv.Itoa(end) + " of " + path + ": "
	}
	var lines []string
	for _, seq := range order {
		lines = append(lines, bad[seq])
	}
	tail := ""
	if more {
		tail = "\nnot audited: records after " + strconv.Itoa(MaxAuditRecords) +
			" (a live audit replays from record 1 and stops at " + strconv.Itoa(MaxAuditRecords) + ")"
	}
	if len(lines) == 0 {
		return head + "no mismatches" + tail
	}
	return head + plural(len(lines), "mismatch") + "\n" + strings.Join(lines, "\n") + tail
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
