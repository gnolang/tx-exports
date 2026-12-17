// Package doppelgopher keeps Doppelgopher runs and shows them as gnoweb pages.
// Runs are append-only. Only the deployer sets the bucket catalogue and the
// one official runner.
package doppelgopher

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

type Run struct {
	ID        int
	Runner    address
	Mode      string
	GnoRef    string
	GnoCommit string
	GoVersion string
	Seed      int64
	Cases     int
	Time      int64     // block time, unix seconds
	Buckets   *avl.Tree // bucket id -> int count
}

type BucketInfo struct {
	Title   string
	Verdict string
	Issue   int
	Found   bool // the issue was filed from Doppelgopher's own findings
	Program string
	Left    string
	Right   string
	Ref     string // the release whose run produced the example, "" for a listed bucket
}

var (
	deployer address
	official address

	runs      = avl.NewTree() // padded run id -> *Run
	byRunner  = avl.NewTree() // runner -> *avl.Tree of padded run id -> *Run
	latest    = avl.NewTree() // runner/mode/ref -> *Run
	refOrder  = avl.NewTree() // padded first-seen sequence -> ref
	refSeen   = avl.NewTree() // ref -> true
	catalogue = avl.NewTree() // bucket id -> *BucketInfo
)

func init(cur realm) {
	deployer = cur.Previous().Address()
	baseURL = ownBase(cur)
}

// ownBase is the realm's gnoweb path, so tests can read it from inside the realm.
func ownBase(cur realm) string {
	return strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Submit stores one run for the caller and returns its id. A run that breaks
// any shape rule is refused whole. buckets is "id:count;id:count", sorted by id.
func Submit(cur realm, mode, gnoRef, gnoCommit, goVersion string, seed int64, cases int, buckets string) int {
	parsed := validateRun(mode, gnoRef, gnoCommit, goVersion, cases, buckets)

	runner := cur.Previous().Address()
	if prev := latest.Get(latestKey(runner, mode, gnoRef)); prev != nil && sameRun(prev.(*Run), gnoCommit, goVersion, seed, cases, parsed) {
		panic("run already stored for this runner, mode, release, commit, seed and cases")
	}

	tree := avl.NewTree()
	for _, e := range parsed {
		tree.Set(e.id, e.count)
	}
	id := runs.Size() + 1
	run := &Run{
		ID:        id,
		Runner:    runner,
		Mode:      mode,
		GnoRef:    gnoRef,
		GnoCommit: gnoCommit,
		GoVersion: goVersion,
		Seed:      seed,
		Cases:     cases,
		Time:      time.Now().Unix(),
		Buckets:   tree,
	}

	runs.Set(padID(id), run)
	runnerRuns(run.Runner).Set(padID(id), run)
	latest.Set(latestKey(run.Runner, mode, gnoRef), run)
	if run.Runner == official {
		indexRef(gnoRef)
	}
	return id
}

// sameRun says the run matches prev in every field. Only the newest run of a runner, mode and ref is kept to
// compare, so a repeat after a different run in between is stored again.
func sameRun(prev *Run, gnoCommit, goVersion string, seed int64, cases int, parsed []entry) bool {
	if prev.GnoCommit != gnoCommit || prev.GoVersion != goVersion || prev.Seed != seed || prev.Cases != cases || prev.Buckets.Size() != len(parsed) {
		return false
	}
	for _, e := range parsed {
		if count := prev.Buckets.Get(e.id); count == nil || count.(int) != e.count {
			return false
		}
	}
	return true
}

// indexRef records a release in official first-seen order. Only the official
// runner's refs are indexed, so no other runner can order or bloat official pages.
func indexRef(ref string) {
	if !refSeen.Has(ref) {
		refSeen.Set(ref, true)
		refOrder.Set(padID(refSeen.Size()), ref)
	}
}

// SetBucket sets the catalogue entry for a bucket id. Deployer only.
func SetBucket(cur realm, id, title, verdict string, issue int, found bool, program, left, right, ref string) {
	assertDeployer(cur)
	if !validKebab(id) {
		panic("bucket id must be kebab-case, 1 to 64 characters")
	}
	if !validText(title, maxTitle, false) {
		panic("title must be one line of at most 120 characters")
	}
	if verdict != VerdictNew && verdict != VerdictKnown && verdict != VerdictIntended {
		panic("verdict must be new, known or intended")
	}
	if issue < 0 {
		panic("issue must not be negative")
	}
	if found && verdict != VerdictKnown {
		panic("only a known issue can be found by Doppelgopher")
	}
	for _, s := range []string{program, left, right} {
		if !validText(s, maxExample, true) {
			panic("example text must be at most 4000 characters without control characters")
		}
	}
	if ref != "" && !validToken(ref, maxRef) {
		panic("ref must be a release name")
	}
	if program == "" && left == "" && right == "" {
		if old := catalogue.Get(id); old != nil {
			prev := old.(*BucketInfo)
			program, left, right, ref = prev.Program, prev.Left, prev.Right, prev.Ref
		}
	}
	catalogue.Set(id, &BucketInfo{Title: title, Verdict: verdict, Issue: issue, Found: found, Program: program, Left: left, Right: right, Ref: ref})
}

// SetOfficial names the one official runner. Deployer only, once.
func SetOfficial(cur realm, addr address) {
	assertDeployer(cur)
	if official != "" {
		panic("official runner is already set")
	}
	if !addr.IsValid() {
		panic("invalid address")
	}
	official = addr
	if v := byRunner.Get(addr.String()); v != nil {
		v.(*avl.Tree).Iterate("", "", func(_ string, r any) bool {
			indexRef(r.(*Run).GnoRef)
			return false
		})
	}
}

func assertDeployer(cur realm) {
	if cur.Previous().Address() != deployer {
		panic("only the deployer may do this")
	}
}

func latestKey(runner address, mode, ref string) string {
	return runner.String() + "/" + mode + "/" + ref
}

func runnerRuns(addr address) *avl.Tree {
	if v := byRunner.Get(addr.String()); v != nil {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	byRunner.Set(addr.String(), t)
	return t
}
