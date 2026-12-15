// Package crosslens is a public register of pre-mainnet checkups.
//
// The CrossLens CLI analyses a Gno package, runs generated adversarial tests
// and submits the numbers here. A report is a signed claim, not a certificate:
// it is stored under the address that submitted it, and its source hash lets
// anyone recompute the static numbers with `crosslens verify`.
package crosslens

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxTarget = 200
	maxCount  = 100000
	pageSize  = 20
)

type report struct {
	id        string
	target    string
	submitter address
	hash      string // sha256 of the non-test .gno sources
	height    int64

	functions int // exported functions
	crossing  int // of which take `cur realm`
	writers   int // of which can change state
	movers    int // of which can move coins or tokens
	open      int // writers or movers with no caller check
	passed    int // generated test cases passed
	total     int // generated test cases judged
}

var (
	lastID seqid.ID
	byID   = avl.NewTree() // id -> *report, oldest first
	byKey  = avl.NewTree() // "target submitter" -> *report
)

// SubmitReport stores the caller's checkup of target, replacing the caller's
// previous one. Reports by other addresses are never touched.
func SubmitReport(cur realm, target, sourceHash string, functions, crossing, writers, movers, open, passed, total int) {
	checkTarget(target)
	checkHash(sourceHash)
	for _, n := range []int{functions, crossing, writers, movers, open, passed, total} {
		if n < 0 || n > maxCount {
			panic("count out of range")
		}
	}
	if crossing > functions || writers > functions || movers > functions || open > functions {
		panic("a function count exceeds the number of functions")
	}
	if passed > total {
		panic("passed exceeds total")
	}

	caller := cur.Previous().Address()
	remove(target, caller)
	r := &report{
		id:        lastID.Next().String(),
		target:    target,
		submitter: caller,
		hash:      sourceHash,
		height:    runtime.ChainHeight(),
		functions: functions,
		crossing:  crossing,
		writers:   writers,
		movers:    movers,
		open:      open,
		passed:    passed,
		total:     total,
	}
	byID.Set(r.id, r)
	byKey.Set(key(target, caller), r)
	chain.Emit("ReportSubmitted", "target", target, "submitter", caller.String(), "hash", sourceHash)
}

// RemoveReport deletes the caller's own report of target.
func RemoveReport(cur realm, target string) {
	caller := cur.Previous().Address()
	if !remove(target, caller) {
		panic("no report by this address")
	}
	chain.Emit("ReportRemoved", "target", target, "submitter", caller.String())
}

// GetReport returns submitter's report of target as JSON, or "" if none.
func GetReport(target string, submitter address) string {
	r, ok := byKey.Get(key(target, submitter)).(*report)
	if !ok {
		return ""
	}
	return ufmt.Sprintf(`{"target":"%s","submitter":"%s","hash":"%s","height":%d,"functions":%d,"crossing":%d,"writers":%d,"movers":%d,"open":%d,"passed":%d,"total":%d}`,
		r.target, r.submitter.String(), r.hash, r.height, r.functions, r.crossing, r.writers, r.movers, r.open, r.passed, r.total)
}

// Size returns the number of stored reports.
func Size() int { return byID.Size() }

func remove(target string, submitter address) bool {
	v, ok := byKey.Remove(key(target, submitter))
	if ok {
		byID.Remove(v.(*report).id)
	}
	return ok
}

func key(target string, submitter address) string {
	return target + " " + submitter.String()
}

// byAuthor reports whether the submitter owns the namespace target lives in,
// i.e. the target is gno.land/r/<submitter>/...
func (r *report) byAuthor() bool {
	return strings.Split(r.target, "/")[2] == r.submitter.String()
}

// checkTarget accepts only plain package paths. Targets are printed by Render,
// so nothing that could carry markdown gets in.
func checkTarget(s string) {
	if len(s) > maxTarget {
		panic("target too long")
	}
	if !strings.HasPrefix(s, "gno.land/r/") && !strings.HasPrefix(s, "gno.land/p/") {
		panic("target must start with gno.land/r/ or gno.land/p/")
	}
	parts := strings.Split(s, "/")
	if len(parts) < 4 {
		panic("target must be a full package path")
	}
	for _, p := range parts {
		if p == "" {
			panic("target has an empty path element")
		}
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '/' || c == '_' || c == '.' || c == '-') {
			panic("target has an invalid character")
		}
	}
}

func checkHash(s string) {
	if len(s) != 64 {
		panic("source hash must be 64 hex characters")
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("source hash must be lowercase hex")
		}
	}
}
