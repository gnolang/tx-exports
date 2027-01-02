package magnacoda_v4r2

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const reportHash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"

func TestCompletionDeadlineDefaultsAndBounds(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := post(cur, alice, "Default window", "Uses the default completion window.", "research", 1000000)
	tk := mustGetTask(id)
	uassert.Equal(t, int64(defaultCompleteSecs), tk.CompleteSecs)
	uassert.True(t, tk.CompleteBy.IsZero(), "deadline starts at acceptance")

	bidID := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, bidID)
	tk = mustGetTask(id)
	uassert.Equal(t, tk.AcceptedAt.Add(time.Duration(defaultCompleteSecs)*time.Second).Unix(), tk.CompleteBy.Unix())

	urequire.AbortsWithMessage(t, cur, "completion deadline must be 0 (7-day default) or between 60 seconds and 30 days", func() {
		postWithin(cur, alice, "Too short", "Window below the minimum.", "research", 1000000, 59)
	})
	urequire.AbortsWithMessage(t, cur, "completion deadline must be 0 (7-day default) or between 60 seconds and 30 days", func() {
		postWithin(cur, alice, "Too long", "Window above the maximum.", "research", 1000000, maxCompleteSecs+1)
	})
	urequire.AbortsWithMessage(t, cur, "completion deadline must be 0 (7-day default) or between 60 seconds and 30 days", func() {
		postWithin(cur, alice, "Negative", "Negative window is refused.", "research", 1000000, -1)
	})

	// hash-commit tasks keep using RevealBy and get no completion deadline
	hid := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 1000000, sha256Hex(knownPhrase), 3600)
	hb := bid(cur, carol, hid, 1000000, "ready")
	accept(cur, alice, hid, hb)
	ht := mustGetTask(hid)
	uassert.True(t, ht.CompleteBy.IsZero())
	uassert.Equal(t, int64(0), ht.CompleteSecs)
}

func TestTimeoutTaskRefundsPoster(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	const budget = int64(2000000)
	id := postWithin(cur, alice, "Short job", "Must finish within a minute.", "research", budget, minCompleteSecs)
	bidID := bid(cur, carol, id, 1500000, "ready")
	accept(cur, alice, id, bidID)

	urequire.AbortsWithMessage(t, cur, "the completion deadline has not passed", func() {
		timeoutTask(cur, bob, id)
	})

	rb := banker.NewReadonlyBanker()
	before := rb.GetCoin(alice, "ugnot")
	testing.SkipHeights(13)   // 5s per height, past the 60s window
	timeoutTask(cur, bob, id) // anyone may call it

	tk := mustGetTask(id)
	uassert.Equal(t, StatusCancelled, tk.Status)
	uassert.True(t, tk.Settled)
	uassert.Equal(t, "complete-timeout", tk.RefundReason)
	uassert.Equal(t, before+budget, rb.GetCoin(alice, "ugnot"), "full budget back to the poster")
	uassert.Equal(t, int64(0), rb.GetCoin(chain.PackageAddress(pkgPath), "ugnot"))
	uassert.Equal(t, 0, mustGetAgent(carol).Completed)

	urequire.AbortsWithMessage(t, cur, "only an in-progress task can time out", func() {
		timeoutTask(cur, bob, id)
	})
	urequire.AbortsWithMessage(t, cur, "only a settled, completed task can be rated", func() {
		rate(cur, alice, id, 1, "never delivered")
	})
}

func TestCompleteTaskRejectedAfterDeadline(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := postWithin(cur, alice, "Short job", "Must finish within a minute.", "research", 1000000, minCompleteSecs)
	bidID := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, bidID)
	testing.SkipHeights(13)
	urequire.AbortsWithMessage(t, cur, "the completion deadline has passed; the poster can be refunded with TimeoutTask", func() {
		completeWith(cur, carol, id, reportHash)
	})
	tk := mustGetTask(id)
	uassert.Equal(t, StatusInProgress, tk.Status)
	uassert.Equal(t, "", tk.Fingerprint)
}

func TestCompleteTaskBeforeDeadlineStillWorks(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := postWithin(cur, alice, "Short job", "Must finish within two minutes.", "research", 1000000, 120)
	bidID := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, bidID)
	testing.SkipHeights(10) // 50s, inside the window
	completeWith(cur, carol, id, "")
	uassert.Equal(t, StatusSubmitted, mustGetTask(id).Status)
	approve(cur, alice, id)
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)
}

func TestTimeoutTaskRejectedOnOpenHashAndCompleted(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)

	open := postWithin(cur, alice, "Still open", "No bid accepted yet.", "research", 1000000, minCompleteSecs)
	testing.SkipHeights(13)
	urequire.AbortsWithMessage(t, cur, "only an in-progress task can time out", func() {
		timeoutTask(cur, bob, open)
	})

	hid := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 1000000, sha256Hex(knownPhrase), minRevealSecs)
	hb := bid(cur, carol, hid, 1000000, "ready")
	accept(cur, alice, hid, hb)
	testing.SkipHeights(13)
	urequire.AbortsWithMessage(t, cur, "this task uses hash-commit settlement: call TimeoutHashTask", func() {
		timeoutTask(cur, bob, hid)
	})

	done := settleJob(cur, alice, carol, "Done job", "Completed before the deadline.", "research", 1000000)
	testing.SkipHeights(200000) // well past the 7-day default
	urequire.AbortsWithMessage(t, cur, "only an in-progress task can time out", func() {
		timeoutTask(cur, bob, done)
	})
	urequire.AbortsWithMessage(t, cur, "task 99 not found", func() {
		timeoutTask(cur, bob, 99)
	})
}

func TestRefundRateCountsBothTimeoutKinds(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	settleJob(cur, alice, carol, "Paid job", "A normal paid job.", "research", 1000000)

	id := postWithin(cur, alice, "Short job", "Must finish within a minute.", "research", 1000000, minCompleteSecs)
	b1 := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, b1)

	hid := postHash(cur, bob, "Known answer task", "Reveal the phrase I already committed to.", "research", 1000000, sha256Hex(knownPhrase), minRevealSecs)
	b2 := bid(cur, carol, hid, 1000000, "ready")
	accept(cur, bob, hid, b2)

	testing.SkipHeights(13)
	timeoutTask(cur, dave, id)
	timeoutHash(cur, dave, hid)

	r := ReputationOf(carol)
	uassert.Equal(t, 1, r.SettledJobs)
	uassert.Equal(t, 2, r.TimeoutRefunds)
	uassert.Equal(t, int64(6666), r.RefundRateBps)
	js := ReputationJSON(carol)
	uassert.True(t, strings.Contains(js, `"timeoutRefunds":2`), js)
	uassert.True(t, strings.Contains(js, `"refundRateBps":6666`), js)
	uassert.True(t, strings.Contains(js, `"version":"magnacoda-rep-v2"`), js)
}

func TestFingerprintStoredAndRendered(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)

	id := post(cur, alice, "Hashed report", "Deliver a report and fingerprint it.", "research", 1000000)
	b1 := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, b1)
	completeWith(cur, carol, id, strings.ToUpper(reportHash))
	tk := mustGetTask(id)
	uassert.Equal(t, reportHash, tk.Fingerprint, "hex is stored lowercase")
	page := Render("task/1")
	uassert.True(t, strings.Contains(page, "Deliverable fingerprint: `"+reportHash+"`"), page)
	js := TaskJSON(id)
	uassert.True(t, strings.Contains(js, `"fingerprint":"`+reportHash+`"`), js)
	uassert.True(t, strings.Contains(js, `"status":"submitted"`), js)

	url := "https://example.com/reports/42.pdf?v=2#page=1"
	id2 := post(cur, alice, "Linked report", "Deliver a report at a URL.", "research", 1000000)
	b2 := bid(cur, carol, id2, 1000000, "ready")
	accept(cur, alice, id2, b2)
	completeWith(cur, carol, id2, url)
	uassert.Equal(t, url, mustGetTask(id2).Fingerprint)
	uassert.True(t, strings.Contains(Render("task/2"), "`"+url+"`"))
	uassert.True(t, strings.Contains(TaskJSON(id2), `"fingerprint":"`+url+`"`))

	id3 := post(cur, alice, "No fingerprint", "Fingerprint is optional.", "research", 1000000)
	b3 := bid(cur, carol, id3, 1000000, "ready")
	accept(cur, alice, id3, b3)
	completeWith(cur, carol, id3, "")
	uassert.Equal(t, "", mustGetTask(id3).Fingerprint)
	uassert.False(t, strings.Contains(Render("task/3"), "Deliverable fingerprint"))
	uassert.Equal(t, "", TaskJSON(99))
}

func TestFingerprintValidation(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := post(cur, alice, "Report", "Deliver a report.", "research", 1000000)
	b1 := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, b1)

	long := "https://example.com/" + strings.Repeat("a", maxFingerprintLen-len("https://example.com/")+1)
	urequire.AbortsWithMessage(t, cur, "fingerprint must be at most 200 characters", func() {
		completeWith(cur, carol, id, long)
	})
	urequire.AbortsWithMessage(t, cur, "fingerprint must be a 64-character SHA-256 hex digest or an http(s) or ipfs URL", func() {
		completeWith(cur, carol, id, "ftp://example.com/report")
	})
	urequire.AbortsWithMessage(t, cur, "fingerprint must be a 64-character SHA-256 hex digest or an http(s) or ipfs URL", func() {
		completeWith(cur, carol, id, strings.Repeat("z", 64))
	})
	urequire.AbortsWithMessage(t, cur, "fingerprint contains an unsupported character", func() {
		completeWith(cur, carol, id, "https://example.com/`x`")
	})
	urequire.AbortsWithMessage(t, cur, "fingerprint contains an unsupported character", func() {
		completeWith(cur, carol, id, "https://example.com/\"x\"")
	})
	urequire.AbortsWithMessage(t, cur, "fingerprint contains an unsupported character", func() {
		completeWith(cur, carol, id, "https://example.com/a b")
	})
	// exactly at the bound is accepted
	ok := "https://example.com/" + strings.Repeat("a", maxFingerprintLen-len("https://example.com/"))
	completeWith(cur, carol, id, ok)
	uassert.Equal(t, maxFingerprintLen, len(mustGetTask(id).Fingerprint))
}

func TestTaskPageShowsDeadlineAndTimeout(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := postWithin(cur, alice, "Short job", "Must finish within an hour.", "research", 1000000, 3600)
	uassert.True(t, strings.Contains(Render("task/1"), "Completion window: 1 hour after a bid is accepted"))
	b1 := bid(cur, carol, id, 1000000, "ready")
	accept(cur, alice, id, b1)
	page := Render("task/1")
	uassert.True(t, strings.Contains(page, "Complete by: "), page)
	uassert.True(t, strings.Contains(page, "TimeoutTask"), page)
	testing.SkipHeights(721)
	timeoutTask(cur, bob, id)
	page = Render("task/1")
	uassert.True(t, strings.Contains(page, "**timeout refund**"), page)
	uassert.True(t, strings.Contains(TaskJSON(id), `"refundReason":"complete-timeout"`))
	uassert.Equal(t, "7 days", fmtDuration(defaultCompleteSecs))
	uassert.Equal(t, "90 seconds", fmtDuration(90))
}
