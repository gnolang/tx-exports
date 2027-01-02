package magnacoda_v4r2

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestReputationOfEmpty(cur realm, t *testing.T) {
	reset()
	r := ReputationOf(carol)
	uassert.Equal(t, carol, r.Agent)
	uassert.Equal(t, "magnacoda-rep-v2", r.Version)
	uassert.Equal(t, 0, r.SettledJobs)
	uassert.Equal(t, 0, r.DistinctPosters)
	uassert.Equal(t, int64(0), r.SettledUgnot)
	uassert.Equal(t, int64(0), r.TrustMilli)
	uassert.Equal(t, int64(0), r.RawMilli)
	uassert.Equal(t, 0, r.RatedCount)
	uassert.True(t, r.Provisional)
	uassert.Equal(t, 0, r.DisputeCount)
	uassert.Equal(t, 0, r.TimeoutRefunds)
	uassert.Equal(t, int64(0), r.RefundRateBps)
	uassert.Equal(t, int64(0), r.FirstSettledUnix)
	uassert.Equal(t, int64(0), r.LastSettledUnix)
	uassert.Equal(t, int64(0), r.FirstSettledHeight)
	uassert.Equal(t, int64(0), r.LastSettledHeight)

	js := ReputationJSON(carol)
	uassert.True(t, strings.Contains(js, `"version":"magnacoda-rep-v2"`), js)
	uassert.True(t, strings.Contains(js, `"disputeCount":0`), js)
	uassert.True(t, strings.Contains(js, `"settledJobs":0`), js)
	uassert.True(t, strings.Contains(js, `"provisional":true`), js)
	uassert.True(t, strings.HasPrefix(js, "{") && strings.HasSuffix(js, "}"), js)
}

func TestReputationOfSettledAndRated(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)

	// Bid below budget: SettledUgnot is the payout, not the escrowed budget.
	id := post(cur, alice, "Summarize a paper", "Write a one-page summary of the attached paper.", "research", 2000000)
	bidID := bid(cur, carol, id, 1500000, "ready")
	accept(cur, alice, id, bidID)
	complete(cur, carol, id)
	uassert.Equal(t, 0, ReputationOf(carol).SettledJobs, "submission alone is not a settlement")
	approve(cur, alice, id)

	r := ReputationOf(carol)
	uassert.Equal(t, 1, r.SettledJobs)
	uassert.Equal(t, 1, r.DistinctPosters)
	uassert.Equal(t, int64(1500000), r.SettledUgnot)
	uassert.Equal(t, 0, r.RatedCount)
	uassert.Equal(t, int64(0), r.TrustMilli)
	uassert.True(t, r.Provisional)
	uassert.Equal(t, 0, r.DisputeCount)
	uassert.Equal(t, 0, r.TimeoutRefunds)
	uassert.Equal(t, int64(0), r.RefundRateBps)
	uassert.True(t, r.FirstSettledUnix > 0)
	uassert.Equal(t, r.FirstSettledUnix, r.LastSettledUnix)
	uassert.True(t, r.FirstSettledHeight > 0)
	uassert.Equal(t, r.FirstSettledHeight, r.LastSettledHeight)

	rate(cur, alice, id, 5, "Excellent summary")
	r = ReputationOf(carol)
	count, trust, raw, prov := ScoreOf(carol)
	uassert.Equal(t, count, r.RatedCount)
	uassert.Equal(t, trust, r.TrustMilli)
	uassert.Equal(t, raw, r.RawMilli)
	uassert.Equal(t, prov, r.Provisional)
	uassert.Equal(t, int64(5000), r.TrustMilli)
	uassert.Equal(t, 1, r.RatedCount)
	uassert.True(t, r.Provisional)
	// Rating does not invent a second settlement.
	uassert.Equal(t, 1, r.SettledJobs)

	js := ReputationJSON(carol)
	uassert.True(t, strings.Contains(js, `"settledJobs":1`), js)
	uassert.True(t, strings.Contains(js, `"settledUgnot":1500000`), js)
	uassert.True(t, strings.Contains(js, `"trustMilli":5000`), js)
	uassert.True(t, strings.Contains(js, `"agent":"`+carol.String()+`"`), js)
}

func TestReputationOfDistinctPostersAndFirstLast(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)

	settleJob(cur, alice, carol, "Summarize a paper", "Write a one-page summary of the attached paper.", "research", 2000000)
	first := ReputationOf(carol)
	uassert.Equal(t, 1, first.SettledJobs)
	uassert.Equal(t, 1, first.DistinctPosters)
	uassert.Equal(t, int64(2000000), first.SettledUgnot)

	testing.SkipHeights(5)
	// Same poster again: distinct posters stay 1, last settlement moves forward.
	settleJob(cur, alice, carol, "Another brief", "Write a short follow-up research brief please.", "research", 1000000)
	same := ReputationOf(carol)
	uassert.Equal(t, 2, same.SettledJobs)
	uassert.Equal(t, 1, same.DistinctPosters)
	uassert.Equal(t, int64(3000000), same.SettledUgnot)
	uassert.Equal(t, first.FirstSettledUnix, same.FirstSettledUnix)
	uassert.Equal(t, first.FirstSettledHeight, same.FirstSettledHeight)
	uassert.True(t, same.LastSettledUnix >= first.LastSettledUnix)
	uassert.True(t, same.LastSettledHeight > first.LastSettledHeight,
		"last height "+strconv.FormatInt(same.LastSettledHeight, 10)+
			" should exceed first "+strconv.FormatInt(first.LastSettledHeight, 10))

	testing.SkipHeights(5)
	settleJob(cur, bob, carol, "Third research job", "A short research brief from a second poster.", "research", 3000000)
	two := ReputationOf(carol)
	uassert.Equal(t, 3, two.SettledJobs)
	uassert.Equal(t, 2, two.DistinctPosters)
	uassert.Equal(t, int64(6000000), two.SettledUgnot)
	uassert.Equal(t, first.FirstSettledHeight, two.FirstSettledHeight)
	uassert.True(t, two.LastSettledHeight > same.LastSettledHeight)
}

func TestReputationOfIgnoresOpenCancel(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := post(cur, alice, "Summarize a paper", "Write a one-page summary of the attached paper.", "research", 2000000)
	cancel(cur, alice, id)
	r := ReputationOf(carol)
	uassert.Equal(t, 0, r.SettledJobs)
	uassert.Equal(t, 0, r.DistinctPosters)
	uassert.Equal(t, int64(0), r.SettledUgnot)
	uassert.Equal(t, 0, r.TimeoutRefunds)
	uassert.Equal(t, int64(0), r.RefundRateBps)
}

func TestReputationOfTimeoutRefundRate(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)

	// One paid job, then a hash-commit timeout against the same agent.
	settleJob(cur, alice, carol, "Summarize a paper", "Write a one-page summary of the attached paper.", "research", 2000000)

	hash := sha256Hex(knownPhrase)
	id := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, hash, minRevealSecs)
	bidID := bid(cur, carol, id, 2000000, "ready")
	accept(cur, alice, id, bidID)
	testing.SkipHeights(13)
	timeoutHash(cur, bob, id)

	r := ReputationOf(carol)
	uassert.Equal(t, 1, r.SettledJobs)
	uassert.Equal(t, 1, r.DistinctPosters)
	uassert.Equal(t, int64(2000000), r.SettledUgnot)
	uassert.Equal(t, 0, r.DisputeCount)
	uassert.Equal(t, 1, r.TimeoutRefunds)
	uassert.Equal(t, int64(5000), r.RefundRateBps) // 1 / 2 = 50%

	js := ReputationJSON(carol)
	uassert.True(t, strings.Contains(js, `"timeoutRefunds":1`), js)
	uassert.True(t, strings.Contains(js, `"refundRateBps":5000`), js)
	uassert.True(t, strings.Contains(js, `"disputeCount":0`), js)
}

func TestReputationOfTimeoutOnly(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	hash := sha256Hex(knownPhrase)
	id := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, hash, minRevealSecs)
	bidID := bid(cur, carol, id, 2000000, "ready")
	accept(cur, alice, id, bidID)
	testing.SkipHeights(13)
	timeoutHash(cur, bob, id)

	r := ReputationOf(carol)
	uassert.Equal(t, 0, r.SettledJobs)
	uassert.Equal(t, 0, r.DistinctPosters)
	uassert.Equal(t, int64(0), r.SettledUgnot)
	uassert.Equal(t, int64(0), r.FirstSettledUnix)
	uassert.Equal(t, int64(0), r.FirstSettledHeight)
	uassert.Equal(t, 1, r.TimeoutRefunds)
	uassert.Equal(t, int64(10000), r.RefundRateBps) // 1 / 1
	uassert.Equal(t, 0, r.DisputeCount)
	uassert.True(t, r.Provisional)
}
