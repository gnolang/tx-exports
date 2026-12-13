package stiles

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/spec"
)

// appendRecord adds one entry to r's hash-linked history.
//
// A rule version takes effect by height alone, with no transaction. So before
// writing anything, appendRecord first writes a RULES_ACTIVATED record for
// every version that has activated since the last record, giving the history
// a hash-linked entry for each activation (at the first record written after
// it, naming the block it became active at).
func appendRecord(r *Realm, kind, ref string, ruleVersion int) Record {
	syncActivations(r)
	return writeRecord(r, kind, ref, ruleVersion)
}

func syncActivations(r *Realm) {
	h := runtime.ChainHeight()
	for r.activated < len(r.Versions) {
		v := r.Versions[r.activated]
		if !v.Cancelled && v.ActivateAt > h {
			return
		}
		r.activated++
		if !v.Cancelled {
			writeRecord(r, KindRulesActivated, "v"+strconv.Itoa(r.activated)+" active since block "+i64(v.ActivateAt), r.activated)
		}
	}
}

func writeRecord(r *Realm, kind, ref string, ruleVersion int) Record {
	rec := Record{
		Seq:          int64(r.records.size() + 1),
		Realm:        r.Path,
		Kind:         kind,
		Ref:          clean(ref),
		RuleVersion:  ruleVersion,
		SuiteVersion: r.SuiteVersion,
		Height:       runtime.ChainHeight(),
		PrevHash:     r.LastHash,
	}
	rec.Hash = RecordHash(rec.PrevHash, rec.Realm, rec.Kind, rec.Ref, rec.RuleVersion, rec.SuiteVersion, rec.Height, rec.Seq)
	r.records.add(encodeRecord(rec))
	r.LastHash = rec.Hash
	return rec
}

// RecordHash is hex(sha256(PrevHash|Realm|Kind|Ref|RuleVersion|SuiteVersion|Height|Seq)).
// It lets an exported history be checked without historical node state.
func RecordHash(prevHash, realmPath, kind, ref string, ruleVersion, suiteVersion int, height, seq int64) string {
	s := prevHash + "|" + realmPath + "|" + kind + "|" + ref + "|" +
		strconv.Itoa(ruleVersion) + "|" + strconv.Itoa(suiteVersion) + "|" +
		strconv.FormatInt(height, 10) + "|" + strconv.FormatInt(seq, 10)
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// encodeRecord: seq|kind|ref|ruleVersion|suiteVersion|height|prevHash|hash (the RecordsText format).
func encodeRecord(rec Record) string {
	return strings.Join([]string{
		i64(rec.Seq), rec.Kind, rec.Ref, strconv.Itoa(rec.RuleVersion), strconv.Itoa(rec.SuiteVersion),
		i64(rec.Height), rec.PrevHash, rec.Hash,
	}, "|")
}

func decodeRecord(path, line string) Record {
	f := strings.Split(line, "|")
	return Record{
		Seq: atoi64(f[0]), Realm: path, Kind: f[1], Ref: f[2], RuleVersion: atoi(f[3]),
		SuiteVersion: atoi(f[4]), Height: atoi64(f[5]), PrevHash: f[6], Hash: f[7],
	}
}

// encodeRun: header fields joined by '|', a newline, then the trace.
func encodeRun(run *RunRecord) string {
	return strings.Join([]string{
		run.ID, run.Scenario, strconv.Itoa(run.RuleVersion), strconv.Itoa(run.SuiteVersion), run.Verdict,
		strconv.Itoa(run.FirstFailStep), clean(run.Invariant), strconv.Itoa(int(run.Severity)), clean(run.Failed),
		run.Runner.String(), i64(run.Height), run.EvidenceHash,
	}, "|") + "\n" + run.Trace
}

func decodeRun(r *Realm, s string) *RunRecord {
	nl := strings.Index(s, "\n")
	f := strings.Split(s[:nl], "|")
	return &RunRecord{
		ID: f[0], Realm: r.Path, Engine: r.Engine, Harness: r.Harness, Scenario: f[1],
		RuleVersion: atoi(f[2]), SuiteVersion: atoi(f[3]), Verdict: f[4], FirstFailStep: atoi(f[5]),
		Invariant: f[6], Severity: spec.Severity(atoi(f[7])), Failed: f[8], Runner: address(f[9]),
		Height: atoi64(f[10]), EvidenceHash: f[11], Trace: s[nl+1:],
	}
}

// encodeFinding: id|invariant|severity|scenario|runID|ruleVersion|confirmedAt.
// Invariant IDs are checked by collectInvariants (A-Z, 0-9, '-'), so no field holds '|'.
func encodeFinding(f Finding) string {
	return strings.Join([]string{f.ID, clean(f.Invariant), strconv.Itoa(int(f.Severity)), f.Scenario, f.RunID,
		strconv.Itoa(f.RuleVersion), i64(f.ConfirmedAt)}, "|")
}

func decodeFinding(path, line string) Finding {
	f := strings.Split(line, "|")
	return Finding{ID: f[0], Realm: path, Invariant: f[1], Severity: spec.Severity(atoi(f[2])), Scenario: f[3],
		RunID: f[4], RuleVersion: atoi(f[5]), ConfirmedAt: atoi64(f[6])}
}

// clean keeps '|' and newlines out of stored fields, so lines stay parseable.
func clean(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	return strings.ReplaceAll(s, "\n", " ")
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func atoi(s string) int {
	n, _ := strconv.Atoi(s)
	return n
}

func atoi64(s string) int64 {
	n, _ := strconv.ParseInt(s, 10, 64)
	return n
}
