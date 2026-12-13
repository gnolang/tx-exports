package molt

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	successor = "gno.land/r/test/jar/v1"
	stranger  = "gno.land/r/test/stranger"
	notice    = 10
	deadline  = 50
)

// list is an Exporter over parallel slices.
type list struct {
	keys, values []string
	escrow       int64
}

func (l *list) Len() int                     { return len(l.keys) }
func (l *list) At(i int) (key, value string) { return l.keys[i], l.values[i] }
func (l *list) Escrow() int64                { return l.escrow }

// table is an Importer over a map. edit, when set, changes what Put stores;
// drop, when set, makes Put store nothing for that key.
type table struct {
	m      map[string]string
	escrow int64
	edit   func(key, value string) string
	drop   string
}

func newTable() *table { return &table{m: map[string]string{}} }

func (tb *table) Put(key, value string) {
	if key == tb.drop {
		return
	}
	if tb.edit != nil {
		value = tb.edit(key, value)
	}
	tb.m[key] = value
}

func (tb *table) Get(key string) (string, bool) {
	v, ok := tb.m[key]
	return v, ok
}

func (tb *table) Escrow() int64 { return tb.escrow }

func encodeForTest(recs []record) string {
	var b strings.Builder
	for _, r := range recs {
		writeRecord(&b, r.key, r.value)
	}
	return b.String()
}

func itoa(i int) string { return strconv.Itoa(i) }

func fiveRecords() *list {
	return &list{
		keys:   []string{"jar/a", "jar/b", "jar/c", "jar/d", "meta/count"},
		values: []string{"100:1:rent", "250:2:", "7:3:a:b", "0:4:empty jar", "4"},
	}
}

// fixture builds a Source and a Sink inside a crossing frame, as a realm's
// init would.
func fixture(cur realm, exp Exporter, imp Importer) (src *Source, snk *Sink, home string) {
	func(cur realm) {
		home = cur.PkgPath()
		src = NewSource(0, cur, exp, notice, deadline)
		snk = NewSink(0, cur, "gno.land/r/test/jar/v0", imp)
	}(cross(cur))
	// Here the source and the sink share one realm. On chain the sink lives
	// at the successor's path, so bind its digest the way it would be there.
	snk.predecessor = home
	snk.digest = seed(home, successor)
	return
}

// asSuccessor runs f in a crossing frame whose previous realm is the
// announced successor, as Export and Seal see it on chain.
func asSuccessor(cur realm, f func(cur realm)) {
	testing.SetRealm(testing.NewCodeRealm(successor))
	f(cross(cur))
}

func announce(cur realm, src *Source) {
	func(cur realm) { src.Announce(0, cur, successor, "adds savings goals") }(cross(cur))
}

// migrate runs a whole migration in batches of size n and returns what
// Seal returned.
func migrate(cur realm, src *Source, snk *Sink, n int) (count int, digest string, coins int64) {
	announce(cur, src)
	testing.SkipHeights(notice)
	for {
		var got int
		asSuccessor(cur, func(cur realm) { got = snk.Ingest(0, cur, src.Export(0, cur, n)) })
		if got == 0 {
			break
		}
	}
	asSuccessor(cur, func(cur realm) {
		snk.Prepare(0, cur)
		count, digest, coins = src.Seal(0, cur)
	})
	return
}

func TestMigrationHappyPath(cur realm, t *testing.T) {
	exp := fiveRecords()
	imp := newTable()
	src, snk, _ := fixture(cur, exp, imp)

	uassert.Equal(t, Live.String(), src.State().String())
	uassert.Equal(t, Pending.String(), snk.State().String())
	uassert.NotPanics(t, nil, func() { src.AssertWritable() })
	uassert.PanicsWithMessage(t, nil, ErrNotLive.Error(), func() { snk.AssertLive() })

	count, digest, coins := migrate(cur, src, snk, 2)

	uassert.Equal(t, Moved.String(), src.State().String())
	uassert.Equal(t, 5, count)
	uassert.Equal(t, int64(0), coins)
	uassert.Equal(t, src.Digest(), digest)
	uassert.Equal(t, snk.Digest(), digest)
	for i, k := range exp.keys {
		uassert.Equal(t, exp.values[i], imp.m[k])
	}
	uassert.PanicsWithMessage(t, nil, ErrMoved.Error(), func() { src.AssertWritable() })

	func(cur realm) { snk.Finish(0, cur, count, digest, coins) }(cross(cur))
	uassert.Equal(t, Open.String(), snk.State().String())
	uassert.NotPanics(t, nil, func() { snk.AssertLive() })
}

func TestBatchSizeDoesNotChangeDigest(cur realm, t *testing.T) {
	var digests []string
	for _, n := range []int{1, 2, 3, 5, MaxBatch} {
		src, snk, _ := fixture(cur, fiveRecords(), newTable())
		_, d, _ := migrate(cur, src, snk, n)
		digests = append(digests, d)
	}
	for _, d := range digests[1:] {
		uassert.Equal(t, digests[0], d)
	}
}

func TestEmptyRealmMigrates(cur realm, t *testing.T) {
	src, snk, _ := fixture(cur, &list{}, newTable())
	count, digest, coins := migrate(cur, src, snk, 10)
	uassert.Equal(t, 0, count)
	func(cur realm) { snk.Finish(0, cur, count, digest, coins) }(cross(cur))
	uassert.Equal(t, Open.String(), snk.State().String())
}

func TestOnlyTheSuccessorCanExportOrSeal(cur realm, t *testing.T) {
	src, _, _ := fixture(cur, fiveRecords(), newTable())
	announce(cur, src)
	testing.SkipHeights(notice)

	testing.SetRealm(testing.NewCodeRealm(stranger))
	uassert.AbortsWithMessage(t, cur, ErrNotSuccessor.Error(), func(cur realm) { src.Export(0, cur, 10) })
	uassert.AbortsWithMessage(t, cur, ErrNotSuccessor.Error(), func(cur realm) { src.Seal(0, cur) })

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, ErrNotSuccessor.Error(), func(cur realm) { src.Export(0, cur, 10) })

	uassert.Equal(t, Announced.String(), src.State().String(), "a refused export must not freeze")
}

func TestNoticeIsEnforced(cur realm, t *testing.T) {
	src, _, _ := fixture(cur, fiveRecords(), newTable())
	announce(cur, src)
	uassert.Equal(t, src.AnnouncedAt()+notice, src.ExportFrom())

	testing.SkipHeights(notice - 1)
	testing.SetRealm(testing.NewCodeRealm(successor))
	uassert.AbortsWithMessage(t, cur, ErrNoticeRunning.Error(), func(cur realm) { src.Export(0, cur, 10) })

	testing.SkipHeights(1)
	uassert.NotAborts(t, cur, func(cur realm) { src.Export(0, cur, 10) })
	uassert.Equal(t, Frozen.String(), src.State().String())
}

func TestAnnounceRules(cur realm, t *testing.T) {
	src, _, home := fixture(cur, fiveRecords(), newTable())
	long := string(make([]byte, MaxNote+1))

	for _, bad := range []string{"", "gno.land/p/test/lib", home, "gno.land/r/" + string(make([]byte, 250))} {
		bad := bad
		uassert.AbortsWithMessage(t, cur, ErrBadSuccessor.Error(), func(cur realm) { src.Announce(0, cur, bad, "") }, bad)
	}
	uassert.AbortsWithMessage(t, cur, ErrNoteTooLong.Error(), func(cur realm) { src.Announce(0, cur, successor, long) })

	announce(cur, src)
	uassert.AbortsWithMessage(t, cur, ErrState.Error(), func(cur realm) { src.Announce(0, cur, stranger, "") }, "no second announcement")

	func(cur realm) { src.Cancel(0, cur) }(cross(cur))
	uassert.Equal(t, Live.String(), src.State().String())
	uassert.Equal(t, "", src.Successor())
	uassert.Equal(t, 0, len(src.Burned()), "cancelling before the freeze burns nothing")
}

func TestFreezeRefusesWritesAndSealNeedsEveryRecord(cur realm, t *testing.T) {
	src, snk, _ := fixture(cur, fiveRecords(), newTable())
	announce(cur, src)
	uassert.NotPanics(t, nil, func() { src.AssertWritable() }, "users can still act during the notice")
	testing.SkipHeights(notice)

	asSuccessor(cur, func(cur realm) { snk.Ingest(0, cur, src.Export(0, cur, 2)) })
	uassert.Equal(t, Frozen.String(), src.State().String())
	uassert.Equal(t, 5, src.Total())
	uassert.Equal(t, 2, src.Cursor())
	uassert.PanicsWithMessage(t, nil, ErrFrozen.Error(), func() { src.AssertWritable() })

	testing.SetRealm(testing.NewCodeRealm(successor))
	uassert.AbortsWithMessage(t, cur, ErrNotExported.Error(), func(cur realm) { src.Seal(0, cur) })
	uassert.AbortsWithMessage(t, cur, ErrBadBatchSize.Error(), func(cur realm) { src.Export(0, cur, 0) })
	uassert.AbortsWithMessage(t, cur, ErrBadBatchSize.Error(), func(cur realm) { src.Export(0, cur, MaxBatch+1) })

	asSuccessor(cur, func(cur realm) { snk.Ingest(0, cur, src.Export(0, cur, 10)) })
	asSuccessor(cur, func(cur realm) { src.Seal(0, cur) })
	testing.SetRealm(testing.NewCodeRealm(successor))
	uassert.AbortsWithMessage(t, cur, ErrState.Error(), func(cur realm) { src.Seal(0, cur) }, "no second seal")
	uassert.AbortsWithMessage(t, cur, ErrState.Error(), func(cur realm) { src.Export(0, cur, 1) }, "no export after the move")
}

func TestThawAfterDeadlineBurnsTheSuccessor(cur realm, t *testing.T) {
	src, snk, _ := fixture(cur, fiveRecords(), newTable())
	announce(cur, src)
	testing.SkipHeights(notice)
	asSuccessor(cur, func(cur realm) { snk.Ingest(0, cur, src.Export(0, cur, 2)) })

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("anyone")))
	uassert.AbortsWithMessage(t, cur, ErrNotExpired.Error(), func(cur realm) { src.Thaw(0, cur) })

	testing.SkipHeights(deadline + 1)
	testing.SetRealm(testing.NewCodeRealm(successor))
	uassert.AbortsWithMessage(t, cur, ErrExpired.Error(), func(cur realm) { src.Export(0, cur, 10) })
	uassert.AbortsWithMessage(t, cur, ErrExpired.Error(), func(cur realm) { src.Seal(0, cur) })

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("anyone")))
	func(cur realm) { src.Thaw(0, cur) }(cross(cur))
	uassert.Equal(t, Live.String(), src.State().String())
	uassert.NotPanics(t, nil, func() { src.AssertWritable() })
	uassert.Equal(t, successor, src.Burned()[0])
	uassert.AbortsWithMessage(t, cur, ErrBurned.Error(), func(cur realm) { src.Announce(0, cur, successor, "") })
	uassert.NotAborts(t, cur, func(cur realm) { src.Announce(0, cur, "gno.land/r/test/jar/v2", "") })
}

func TestCancelWhileFrozenBurns(cur realm, t *testing.T) {
	src, snk, _ := fixture(cur, fiveRecords(), newTable())
	announce(cur, src)
	testing.SkipHeights(notice)
	asSuccessor(cur, func(cur realm) { snk.Ingest(0, cur, src.Export(0, cur, 2)) })

	func(cur realm) { src.Cancel(0, cur) }(cross(cur))
	uassert.Equal(t, Live.String(), src.State().String())
	uassert.Equal(t, successor, src.Burned()[0])
}

func TestSpoofedTokenIsRefused(cur realm, t *testing.T) {
	src, snk, home := fixture(cur, fiveRecords(), newTable())
	fake := testing.MakeRealm(chain.PackageAddress(home), home, testing.OriginRealm())
	uassert.PanicsWithMessage(t, nil, ErrSpoofedRealm.Error(), func() { src.Announce(0, fake, successor, "") })
	uassert.PanicsWithMessage(t, nil, ErrSpoofedRealm.Error(), func() { snk.Ingest(0, fake, "") })
	uassert.PanicsWithMessage(t, nil, ErrSpoofedRealm.Error(), func() { NewSource(0, fake, fiveRecords(), 1, 1) })
}

func TestSinkCatchesABadCopy(cur realm, t *testing.T) {
	cases := []struct {
		name string
		imp  *table
		msg  string
	}{
		{"edited record", &table{m: map[string]string{}, edit: func(k, v string) string {
			if k == "jar/b" {
				return "251:2:"
			}
			return v
		}}, ErrDigestMismatch.Error()},
		{"lost record", &table{m: map[string]string{}, drop: "jar/c"}, ErrCountMismatch.Error()},
		{"escrow not credited", &table{m: map[string]string{}, escrow: 1}, ErrEscrowMismatch.Error()},
	}
	for _, c := range cases {
		src, snk, _ := fixture(cur, fiveRecords(), c.imp)
		count, digest, coins := migrate(cur, src, snk, 2)
		uassert.AbortsContains(t, cur, c.msg, func(cur realm) { snk.Finish(0, cur, count, digest, coins) }, c.name)
		uassert.Equal(t, Importing.String(), snk.State().String(), c.name)
	}
}

func TestSinkRefusesForgedOrReplayedData(cur realm, t *testing.T) {
	src, snk, _ := fixture(cur, fiveRecords(), newTable())
	count, digest, coins := migrate(cur, src, snk, 5)

	// A batch that did not come from the source: count and digest no longer match.
	forged := encodeForTest([]record{{"jar/z", "999:1:forged"}})
	func(cur realm) { snk.Ingest(0, cur, forged) }(cross(cur))
	uassert.AbortsContains(t, cur, ErrCountMismatch.Error(), func(cur realm) { snk.Finish(0, cur, count, digest, coins) })

	// Replaying a record the sink already holds.
	uassert.AbortsWithMessage(t, cur, ErrDuplicateKey.Error(), func(cur realm) {
		snk.Ingest(0, cur, encodeForTest([]record{{"jar/a", "100:1:rent"}}))
	})
}

func TestFinishChecksCoinsAndPreparation(cur realm, t *testing.T) {
	exp := fiveRecords()
	exp.escrow = 357
	imp := newTable()
	imp.escrow = 357
	src, snk, home := fixture(cur, exp, imp)
	homeAddr := chain.PackageAddress(home)
	testing.IssueCoins(homeAddr, chain.Coins{{Denom, 357}})

	announce(cur, src)
	testing.SkipHeights(notice)
	asSuccessor(cur, func(cur realm) { snk.Ingest(0, cur, src.Export(0, cur, 10)) })

	uassert.AbortsWithMessage(t, cur, ErrNotPrepared.Error(), func(cur realm) { snk.Finish(0, cur, 5, "", 357) })

	// In this test the source and the sink share a realm, so the coins Seal
	// sends leave the realm instead of arriving. Finish sees the difference.
	var count int
	var digest string
	var coins int64
	asSuccessor(cur, func(cur realm) {
		snk.Prepare(0, cur)
		count, digest, coins = src.Seal(0, cur)
	})
	urequire.Equal(t, int64(357), coins)
	uassert.AbortsContains(t, cur, ErrCoinsMismatch.Error(), func(cur realm) { snk.Finish(0, cur, count, digest, coins) })

	// Credit what a real successor would have received, then finish.
	testing.IssueCoins(homeAddr, chain.Coins{{Denom, 2 * 357}})
	func(cur realm) { snk.Finish(0, cur, count, digest, coins) }(cross(cur))
	uassert.Equal(t, Open.String(), snk.State().String())
	uassert.Equal(t, int64(357), snk.Coins())
}

func TestRandomizedMigrations(cur realm, t *testing.T) {
	seedv := uint32(7)
	next := func(n int) int {
		seedv = seedv*1664525 + 1013904223
		return int(seedv>>8) % n
	}
	for round := 0; round < 12; round++ {
		exp := &list{}
		size := next(40)
		for i := 0; i < size; i++ {
			k := "k/" + itoa(i) + "/" + itoa(next(1000))
			v := string(make([]byte, next(20))) + itoa(next(99999))
			exp.keys = append(exp.keys, k)
			exp.values = append(exp.values, v)
		}
		imp := newTable()
		src, snk, _ := fixture(cur, exp, imp)
		count, digest, coins := migrate(cur, src, snk, 1+next(12))
		urequire.Equal(t, size, count)
		func(cur realm) { snk.Finish(0, cur, count, digest, coins) }(cross(cur))
		uassert.Equal(t, Open.String(), snk.State().String())
		for i, k := range exp.keys {
			uassert.Equal(t, exp.values[i], imp.m[k])
		}
	}
}
