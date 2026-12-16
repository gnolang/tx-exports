package doppelgopher

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	commit = "0123456789abcdef0123456789abcdef01234567"
	alice  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob    = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	carol  = address("g1w4ek2u3jta047h6lta047h6lta047h6l9huexc")
)

func reset() {
	deployer, official = "", ""
	runs, byRunner, latest = avl.NewTree(), avl.NewTree(), avl.NewTree()
	refOrder, refSeen, catalogue = avl.NewTree(), avl.NewTree(), avl.NewTree()
	forecasts = avl.NewTree()
}

func TestSubmitStoresRunForCaller(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 42, 100, "a-b:3;c:100")
	uassert.Equal(t, 1, id)
	run := runs.Get(padID(1)).(*Run)
	uassert.Equal(t, alice, run.Runner)
	uassert.Equal(t, "lang", run.Mode)
	uassert.Equal(t, "v1.8.1", run.GnoRef)
	uassert.Equal(t, commit, run.GnoCommit)
	uassert.Equal(t, "go1.27.4", run.GoVersion)
	uassert.Equal(t, int64(42), run.Seed)
	uassert.Equal(t, 100, run.Cases)
	uassert.Equal(t, 2, run.Buckets.Size())
	uassert.Equal(t, 3, run.Buckets.Get("a-b").(int))
	uassert.Equal(t, 100, run.Buckets.Get("c").(int))
}

func TestSubmitAcceptsRunWithoutBuckets(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "master", commit, "", -7, 1, "")
	uassert.Equal(t, 0, runs.Get(padID(1)).(*Run).Buckets.Size())
}

func TestSubmitIsAppendOnly(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1")
	testing.SetRealm(testing.NewUserRealm(bob))
	id := Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 2, 10, "b:2")
	uassert.Equal(t, 2, id)
	uassert.Equal(t, 2, runs.Size())
	first := runs.Get(padID(1)).(*Run)
	uassert.Equal(t, alice, first.Runner)
	uassert.Equal(t, int64(1), first.Seed)
	uassert.Equal(t, 1, first.Buckets.Get("a").(int))
}

func TestSubmitRefusesBadShapeWhole(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	many := make([]string, 201)
	for i := range many {
		many[i] = "b" + padID(i) + ":1"
	}
	long := strings.Repeat("a", 65)
	cases := []struct {
		name, mode, ref, commit, goVer string
		cases                          int
		buckets, want                  string
	}{
		{"mode", "other", "v1", commit, "", 5, "", "mode must be lang or persist"},
		{"empty ref", "lang", "", commit, "", 5, "", "gnoRef must be 1 to 64 characters of letters, digits and . _ + -"},
		{"ref with slash", "lang", "a/b", commit, "", 5, "", "gnoRef must be 1 to 64 characters of letters, digits and . _ + -"},
		{"long ref", "lang", long, commit, "", 5, "", "gnoRef must be 1 to 64 characters of letters, digits and . _ + -"},
		{"short commit", "lang", "v1", commit[:39], "", 5, "", "gnoCommit must be 40 lowercase hex characters"},
		{"upper commit", "lang", "v1", strings.ToUpper(commit), "", 5, "", "gnoCommit must be 40 lowercase hex characters"},
		{"non-hex commit", "lang", "v1", strings.Repeat("g", 40), "", 5, "", "gnoCommit must be 40 lowercase hex characters"},
		{"bad go version", "lang", "v1", commit, "go 1.27", 5, "", "goVersion must be at most 32 characters of letters, digits and . _ + -"},
		{"zero cases", "lang", "v1", commit, "", 0, "", "cases must be above zero"},
		{"negative cases", "lang", "v1", commit, "", -1, "", "cases must be above zero"},
		{"count zero", "lang", "v1", commit, "", 5, "a:0", "bucket count must be between 1 and cases"},
		{"count above cases", "lang", "v1", commit, "", 5, "a:6", "bucket count must be between 1 and cases"},
		{"count not a number", "lang", "v1", commit, "", 5, "a:x", "bucket count must be a plain number"},
		{"count signed", "lang", "v1", commit, "", 5, "a:+1", "bucket count must be a plain number"},
		{"count empty", "lang", "v1", commit, "", 5, "a:", "bucket count must be a plain number"},
		{"count huge", "lang", "v1", commit, "", 5, "a:99999999999", "bucket count must be a plain number"},
		{"no colon", "lang", "v1", commit, "", 5, "a", "bucket must look like id:count"},
		{"unsorted", "lang", "v1", commit, "", 5, "b:1;a:1", "bucket ids must be unique and sorted"},
		{"duplicate", "lang", "v1", commit, "", 5, "a:1;a:2", "bucket ids must be unique and sorted"},
		{"upper id", "lang", "v1", commit, "", 5, "A:1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"leading dash", "lang", "v1", commit, "", 5, "-a:1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"trailing dash", "lang", "v1", commit, "", 5, "a-:1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"double dash", "lang", "v1", commit, "", 5, "a--b:1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"underscore id", "lang", "v1", commit, "", 5, "a_b:1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"empty id", "lang", "v1", commit, "", 5, ":1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"trailing semicolon", "lang", "v1", commit, "", 5, "a:1;", "bucket must look like id:count"},
		{"long id", "lang", "v1", commit, "", 5, long + ":1", "bucket id must be kebab-case, 1 to 64 characters"},
		{"too many buckets", "lang", "v1", commit, "", 5, strings.Join(many, ";"), "too many buckets"},
		{"buckets string too long", "lang", "v1", commit, "", 5, strings.Repeat("a", 16001), "buckets string is too long"},
	}
	for _, c := range cases {
		uassert.AbortsWithMessage(t, cur, c.want, func() {
			Submit(cross(cur), c.mode, c.ref, c.commit, c.goVer, 1, c.cases, c.buckets)
		}, c.name)
	}
	uassert.Equal(t, 0, runs.Size())
	uassert.Equal(t, 0, byRunner.Size())
	uassert.Equal(t, 0, latest.Size())
	uassert.Equal(t, 0, refSeen.Size())
}

func TestSubmitSizeLimitsAreExact(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	tokenMsg := "gnoRef must be 1 to 64 characters of letters, digits and . _ + -"
	goMsg := "goVersion must be at most 32 characters of letters, digits and . _ + -"
	idMsg := "bucket id must be kebab-case, 1 to 64 characters"
	countMsg := "bucket count must be a plain number"

	Submit(cross(cur), "lang", strings.Repeat("r", 64), commit, "", 1, 5, "")
	uassert.AbortsWithMessage(t, cur, tokenMsg, func() { Submit(cross(cur), "lang", strings.Repeat("r", 65), commit, "", 1, 5, "") })
	Submit(cross(cur), "lang", "v1", commit, strings.Repeat("g", 32), 1, 5, "")
	uassert.AbortsWithMessage(t, cur, goMsg, func() { Submit(cross(cur), "lang", "v1", commit, strings.Repeat("g", 33), 1, 5, "") })

	Submit(cross(cur), "lang", "v1", commit, "", 2, 5, strings.Repeat("a", 64)+":1")
	uassert.AbortsWithMessage(t, cur, idMsg, func() { Submit(cross(cur), "lang", "v1", commit, "", 1, 5, strings.Repeat("a", 65)+":1") })

	// Submit with a string of exactly 16000 characters passes the length check and fails later on shape.
	uassert.AbortsWithMessage(t, cur, "bucket must look like id:count", func() {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 5, strings.Repeat("a", 16000))
	})
	uassert.AbortsWithMessage(t, cur, "buckets string is too long", func() {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 5, strings.Repeat("a", 16001))
	})

	two, one := make([]string, 200), make([]string, 201)
	for i := range one {
		one[i] = "b" + padID(i) + ":1"
	}
	copy(two, one)
	id := Submit(cross(cur), "lang", "v1", commit, "", 3, 5, strings.Join(two, ";"))
	uassert.Equal(t, 200, runs.Get(padID(id)).(*Run).Buckets.Size())
	uassert.AbortsWithMessage(t, cur, "too many buckets", func() {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 5, strings.Join(one, ";"))
	})

	id = Submit(cross(cur), "lang", "v1", commit, "", 1, 999999999, "a:999999999")
	uassert.Equal(t, 999999999, runs.Get(padID(id)).(*Run).Buckets.Get("a").(int))
	uassert.AbortsWithMessage(t, cur, countMsg, func() {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 2000000000, "a:1000000000")
	})
}

func TestSetBucketSizeLimitsAreExact(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	SetBucket(cross(cur), "a", strings.Repeat("t", 120), "new", 0, false, "", "", "", "")
	uassert.Equal(t, 120, len(catalogue.Get("a").(*BucketInfo).Title))
	uassert.AbortsContains(t, cur, "title", func() { SetBucket(cross(cur), "a", strings.Repeat("t", 121), "new", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "title", func() { SetBucket(cross(cur), "a", "T\tx", "new", 0, false, "", "", "", "") })

	full, over := strings.Repeat("x", 4000), strings.Repeat("x", 4001)
	SetBucket(cross(cur), "a", "T", "new", 0, false, full, full, full, "")
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, over, "", "", "") })
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, "", over, "", "") })
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, "", "", over, "") })
	SetBucket(cross(cur), "a", "T", "new", 0, false, "a\n\tb", "", "", "")

	SetBucket(cross(cur), strings.Repeat("a", 64), "T", "new", 0, false, "", "", "", "")
	uassert.AbortsContains(t, cur, "kebab-case", func() { SetBucket(cross(cur), strings.Repeat("a", 65), "T", "new", 0, false, "", "", "", "") })
}

func TestSetBucketRefusesDeleteCharacter(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "title", func() { SetBucket(cross(cur), "a", "T\x7f", "new", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, "p\x7f", "", "", "") })
	uassert.Equal(t, 0, catalogue.Size())
}

func TestSetBucketIsDeployerOnly(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the deployer may do this", func() {
		SetBucket(cross(cur), "a", "T", "new", 0, false, "p", "l", "r", "")
	})
	uassert.Equal(t, 0, catalogue.Size())

	testing.SetRealm(testing.NewUserRealm(alice))
	SetBucket(cross(cur), "a", "Title", "known", 12, false, "prog", "left", "right", "")
	info := catalogue.Get("a").(*BucketInfo)
	uassert.Equal(t, "Title", info.Title)
	uassert.Equal(t, "known", info.Verdict)
	uassert.Equal(t, 12, info.Issue)
	uassert.Equal(t, "prog", info.Program)
	uassert.Equal(t, "left", info.Left)
	uassert.Equal(t, "right", info.Right)
}

func TestSetBucketAcceptsExampleAtTheCap(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	full := strings.Repeat("x", 4000)
	SetBucket(cross(cur), "a", "T", "new", 0, false, full, full, full, "")
	info := catalogue.Get("a").(*BucketInfo)
	uassert.Equal(t, 4000, len(info.Right))
}

func TestSetBucketRefusesBadShape(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	huge := strings.Repeat("x", 4001)
	uassert.AbortsContains(t, cur, "kebab-case", func() { SetBucket(cross(cur), "Bad_Id", "T", "new", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "verdict", func() { SetBucket(cross(cur), "a", "T", "maybe", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "title", func() { SetBucket(cross(cur), "a", "T\nx", "new", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "title", func() { SetBucket(cross(cur), "a", strings.Repeat("t", 121), "new", 0, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "issue", func() { SetBucket(cross(cur), "a", "T", "new", -1, false, "", "", "", "") })
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, huge, "", "", "") })
	uassert.AbortsContains(t, cur, "example", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, "", "l\x00", "", "") })
	uassert.Equal(t, 0, catalogue.Size())
}

func TestSetOfficialIsDeployerOnlyAndOnce(cur realm, t *testing.T) {
	reset()
	deployer = alice
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the deployer may do this", func() { SetOfficial(cross(cur), bob) })
	uassert.Equal(t, address(""), official)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "invalid address", func() { SetOfficial(cross(cur), address("nope")) })
	SetOfficial(cross(cur), bob)
	uassert.Equal(t, bob, official)
	uassert.AbortsWithMessage(t, cur, "official runner is already set", func() { SetOfficial(cross(cur), carol) })
	uassert.Equal(t, bob, official)
}

func TestSetBucketKeepsTheReleaseOfItsExampleAndRefusesABadOne(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "ref", func() { SetBucket(cross(cur), "a", "T", "new", 0, false, "", "", "", "v1 8") })
	SetBucket(cross(cur), "a", "T", "new", 0, false, "", "", "", "v1.8.1")
	uassert.Equal(t, "v1.8.1", catalogueEntry("a").Ref)
	SetBucket(cross(cur), "b", "T", "new", 0, false, "", "", "", "")
	uassert.Equal(t, "", catalogueEntry("b").Ref)
}

func TestSubmitRefusesARunTheCallerAlreadyStored(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1;b:2")
	uassert.AbortsContains(t, cur, "already stored", func() {
		Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1;b:2")
	})
	uassert.Equal(t, 1, runs.Size())
	uassert.Equal(t, 1, runnerRuns(alice).Size())
}

func TestSubmitAcceptsARunWithOtherResultsOrGoVersion(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.28.0", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.28.0", 1, 10, "a:2")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.28.0", 1, 10, "a:2;b:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.28.0", 1, 10, "b:1")
	uassert.Equal(t, 5, runs.Size())
}

func TestSubmitKeepsNoPerRunIndex(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 2, 10, "a:1")
	uassert.Equal(t, 1, latest.Size())
}

func TestSubmitAcceptsARunThatDiffersInOneKeyField(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1")
	other := "fedcba9876543210fedcba9876543210fedcba98"
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.0", commit, "go1.27.4", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", other, "go1.27.4", 1, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 2, 10, "a:1")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 11, "a:1")
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 10, "a:1")
	uassert.Equal(t, 7, runs.Size())
}
