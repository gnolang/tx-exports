// M3 scenario tests: multi-act stories played out by moving the chain clock
// with testing.SkipHeights (signature verified against
// gnovm/tests/stdlibs/testing/context_testing.gno: advances Height by count
// and Time by 5s per block; usage precedent:
// examples/quarantined/gno.land/r/tests/vm/skipheight/skiptime_test.gno).
//
// These are the §14 M3 "source death" and "poisoned source" scenarios. The
// unit tests prove individual rules; these prove the rules compose into sane
// behaviour over time, which is what an operator actually experiences.
package oracle

import (
	"testing"
)

// TestScenario_SourceDeath plays a full feeder-failure story:
//
//	Act 1  all three sources healthy -> median 49050 published, ANSWERING.
//	Act 2  kucoin's feeder dies (stops submitting). After its prices go stale,
//	       kraken+coingecko keep the feed alive: quorum degrades 3->2, median
//	       49125, still ANSWERING. Graceful degradation, not an outage.
//	Act 3  kraken dies too. One fresh source is below quorum -> GetPrice
//	       REFUSES. The last median is NOT erased (f.published stays true,
//	       f.median stays 49125) - the dashboard keeps the evidence of what
//	       the feed last believed while refusing to serve it as current.
//	Act 4  everyone comes back -> full quorum, median 49050, ANSWERING.
//
// Staleness boundary is exact (feedmath: age == window is fresh, window+1 is
// stale, cross-checked in Python): skips of 301 blocks against the 300-block
// default window.
func TestScenario_SourceDeath(cur realm, t *testing.T) {
	setup(cur, 100)
	f := mustFeedFor(t, asset)

	// Act 1: healthy.
	submitAs(cur, kucoinKey, "kucoin", 48900)
	submitAs(cur, krakenKey, "kraken", 49050)
	submitAs(cur, coingeckoK, "coingecko", 49200)
	if p, _ := GetPrice(asset); p != 49050 {
		t.Fatalf("act 1: published %d, want 49050", p)
	}
	if f.included != 3 {
		t.Fatalf("act 1: included %d, want 3", f.included)
	}

	// Act 2: kucoin dies at h100; at h401 its age is 301 > 300 -> stale.
	testing.SkipHeights(301)
	submitAs(cur, krakenKey, "kraken", 49050)
	submitAs(cur, coingeckoK, "coingecko", 49200)
	if p, _ := GetPrice(asset); p != 49125 {
		t.Fatalf("act 2: published %d, want 49125 (median of the surviving pair)", p)
	}
	if f.included != 2 {
		t.Fatalf("act 2: included %d, want 2 (kucoin must be culled by staleness)", f.included)
	}

	// Act 3: kraken dies too. Only coingecko keeps submitting.
	testing.SkipHeights(301) // h702: kucoin+kraken ages 602/301 -> stale
	submitAs(cur, coingeckoK, "coingecko", 49200)
	mustPanic(t, "act 3: GetPrice below quorum", func() { GetPrice(asset) })
	if !f.published || f.median != 49125 {
		t.Fatalf("act 3: last median erased (published=%v median=%d); evidence must survive", f.published, f.median)
	}

	// Act 4: full recovery, all three fresh again at h702.
	submitAs(cur, kucoinKey, "kucoin", 48900)
	submitAs(cur, krakenKey, "kraken", 49050)
	p, h := GetPrice(asset)
	if p != 49050 || h != 702 {
		t.Fatalf("act 4: got (%d, %d), want (49050, 702)", p, h)
	}
	if f.included != 3 {
		t.Fatalf("act 4: included %d, want 3", f.included)
	}
}

// TestScenario_PoisonedSourceDuringOutage is the OTHER half of O19, updated
// for O23 (owner-approved 2026-11-28 after the live crash-lock incident).
//
// Pre-O23, Act 3's shots were REJECTED against the last published median even
// though that median had gone stale. O23 removed the stale-median reference -
// it was exactly what deadlocked the live feed during a genuine 14% crash -
// so during an outage the guard now stands aside, as at bootstrap. What this
// scenario proves is that the invariant that actually matters survives: the
// attacker's price gets STORED (no reference exists in the window; storing is
// unavoidable and harmless) but can never PUBLISH. A lone poison source is
// below quorum, a poison+honest pair culls to nothing (O19), and the honest
// majority still republishes the honest median while the poison sits visibly
// culled as an OUTLIER - public evidence, never deleted.
//
//	Act 1  honest cluster publishes 49050.
//	Act 2  total outage: all sources AND the median go stale, feed refuses.
//	Act 3  a compromised coingecko spams 99200 through the outage. Every
//	       shot is accepted into storage (guard aside, O23) but nothing
//	       publishes and GetPrice keeps refusing: one fresh poison source
//	       is below quorum. rejected stays 0 - the guard is not the layer
//	       defending here, the consistent-subset quorum is.
//	Act 4  honest sources return. kucoin alone beside the poison forms a
//	       disagreeing pair: culled to nothing, still frozen. kraken
//	       completes the honest cluster: median 48975 publishes, poison
//	       permanently culled and displayed as OUTLIER.
//	Act 5  one more attack attempt -> REJECTED by the deviation guard, now
//	       anchored on the fresh consistent honest pair. Median never moved
//	       to poison at any point in the scenario.
func TestScenario_PoisonedSourceDuringOutage(cur realm, t *testing.T) {
	setup(cur, 100)
	f := mustFeedFor(t, asset)
	coingecko := f.getSource("coingecko")

	// Act 1: honest publication.
	submitAs(cur, kucoinKey, "kucoin", 48900)
	submitAs(cur, krakenKey, "kraken", 49050)
	submitAs(cur, coingeckoK, "coingecko", 49200)
	if p, _ := GetPrice(asset); p != 49050 {
		t.Fatalf("act 1: published %d, want 49050", p)
	}

	// Act 2: outage - everyone goes stale.
	testing.SkipHeights(301) // h401
	mustPanic(t, "act 2: GetPrice during a total outage", func() { GetPrice(asset) })

	// Act 3: attacker spams through the outage, time passing between shots.
	// The stale median no longer judges (O23): shots are stored, never served.
	for i := int64(1); i <= 3; i++ {
		submitAs(cur, coingeckoK, "coingecko", 99200)
		if !coingecko.hasSubmission || coingecko.price != 99200 {
			t.Fatalf("act 3 shot %d: the no-reference window must store the submission", i)
		}
		if coingecko.rejected != 0 {
			t.Fatalf("act 3 shot %d: rejected=%d, want 0 (the guard stands aside, O23)", i, coingecko.rejected)
		}
		if f.median != 49050 || f.medianAt != 100 {
			t.Fatalf("act 3 shot %d: poison moved the published state (%d @%d)", i, f.median, f.medianAt)
		}
		mustPanic(t, "act 3: a lone poison source is below quorum and must not answer",
			func() { GetPrice(asset) })
		testing.SkipHeights(50)
	}

	// Act 4: honest majority returns (h551 after the skips above).
	submitAs(cur, kucoinKey, "kucoin", 48900)
	// Poison+honest pair: midpoint 74050, each >29% away -> both culled ->
	// survivors below quorum -> still frozen. The feed refuses, as it must.
	mustPanic(t, "act 4: a poison+honest pair must not answer", func() { GetPrice(asset) })
	if f.medianAt != 100 {
		t.Fatalf("act 4: the disagreeing pair published (%d @%d), want still frozen", f.median, f.medianAt)
	}

	submitAs(cur, krakenKey, "kraken", 49050)
	p, _ := GetPrice(asset)
	if p != 48975 {
		t.Fatalf("act 4: published %d, want 48975 (median of the honest pair)", p)
	}
	if f.included != 2 {
		t.Fatalf("act 4: included %d, want 2 (the poison must be culled)", f.included)
	}
	if !f.isOutlier(coingecko, 551) {
		t.Fatal("act 4: the stored poison price must display as OUTLIER (fresh but culled)")
	}

	// Act 5: attack again against the fresh consistent reference.
	submitAs(cur, coingeckoK, "coingecko", 99200)
	if coingecko.rejected != 1 {
		t.Fatalf("act 5: rejected=%d, want 1", coingecko.rejected)
	}
	if p2, _ := GetPrice(asset); p2 != 48975 {
		t.Fatalf("act 5: median moved to %d, want 48975", p2)
	}
}
