package cairnlight

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Drift: what happened to each card when it was run on more than one Gno
// release. The runs come from `cairnlight matrix`, which runs every card on
// each release on a developer machine. The realm only stores what the admin
// posts, so this part is centralized: a verifier's attestation (attest.gno) is
// the trust anchor for "proven", the drift table is a report next to it.

const (
	maxRunsPerPost = 50
	maxRunGas      = 1_000_000_000
)

// Verdicts a run can have. They match the cairnlight CLI's matrix output.
var runVerdicts = map[string]bool{"proven": true, "gone": true, "stopped": true, "changed": true, "invalid": true}

// Run is one card's result on one release.
type Run struct {
	CardID  uint64
	Release string
	Verdict string
	Gas     int64
	Height  int64 // block the admin posted it at
}

// Flip is a card whose verdict differs between two releases.
type Flip struct {
	CardID uint64
	From   string
	To     string
	GasA   int64
	GasB   int64
}

var (
	runs     = avl.NewTree() // "<release>/<card id key>" -> *Run
	releases = avl.NewTree() // release -> true
)

// PostRuns records results for one release. rows is a comma-separated list of
// cardID:verdict:gas, at most 50 per call. Only the admin can post, and a
// posted run can be replaced by posting it again.
func PostRuns(cur realm, release, rows string) int {
	return postRuns(cur.Previous().Address(), release, rows)
}

func postRuns(caller address, release, rows string) int {
	if caller != admin {
		panic(fail("only the admin can post runs"))
	}
	checkVersion(release)
	if strings.Contains(release, "..") {
		panic(fail("a release name cannot contain \"..\""))
	}
	list := strings.Split(rows, ",")
	if len(list) > maxRunsPerPost {
		panic(fail("post at most " + itoa(maxRunsPerPost) + " runs at a time"))
	}
	type parsed struct {
		id      uint64
		verdict string
		gas     int64
	}
	var all []parsed
	for _, row := range list {
		row = strings.TrimSpace(row)
		if row == "" {
			continue
		}
		f := strings.Split(row, ":")
		if len(f) != 3 {
			panic(fail("a run is cardID:verdict:gas, got " + inline(row)))
		}
		id, ok := parseID(f[0])
		if !ok || cards.Get(idKey(id)) == nil {
			panic(fail("no such card in run " + inline(row)))
		}
		if !runVerdicts[f[1]] {
			panic(fail("unknown verdict " + inline(f[1])))
		}
		gas, ok := parseID(f[2])
		if !ok && f[2] != "0" || gas > maxRunGas {
			panic(fail("gas is out of range in run " + inline(row)))
		}
		all = append(all, parsed{id, f[1], int64(gas)})
	}
	if len(all) == 0 {
		panic(fail("no runs to post"))
	}
	// Everything checked: only now write.
	now := runtime.ChainHeight()
	for _, p := range all {
		runs.Set(release+"/"+idKey(p.id), &Run{CardID: p.id, Release: release, Verdict: p.verdict, Gas: p.gas, Height: now})
	}
	releases.Set(release, true)
	chain.Emit("RunsPosted", "release", release, "count", itoa(len(all)))
	return len(all)
}

// GetRun returns a card's result on a release.
func GetRun(cardID uint64, release string) (Run, bool) {
	v := runs.Get(release + "/" + idKey(cardID))
	if v == nil {
		return Run{}, false
	}
	return *v.(*Run), true
}

// Releases lists the releases that have runs, oldest name first.
func Releases() []string {
	out := []string{}
	releases.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// Drift lists the cards whose verdict on release a differs from release b,
// by card id. A card that only has a run on one of them is not a flip.
func Drift(a, b string) []Flip {
	out := []Flip{}
	runs.Iterate(a+"/", a+"0", func(_ string, v any) bool {
		ra := v.(*Run)
		rb, ok := GetRun(ra.CardID, b)
		if ok && rb.Verdict != ra.Verdict {
			out = append(out, Flip{CardID: ra.CardID, From: ra.Verdict, To: rb.Verdict, GasA: ra.Gas, GasB: rb.Gas})
		}
		return len(out) >= maxListLimit
	})
	return out
}

// driftCompared is how many cards have a run on both releases.
func driftCompared(a, b string) int {
	n := 0
	runs.Iterate(a+"/", a+"0", func(_ string, v any) bool {
		if _, ok := GetRun(v.(*Run).CardID, b); ok {
			n++
		}
		return false
	})
	return n
}
