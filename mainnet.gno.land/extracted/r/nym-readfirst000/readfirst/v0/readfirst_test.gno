package readfirst

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/nym-readfirst000/review/v0"
)

const (
	pkgPath  = "gno.land/r/nym-readfirst000/readfirst/v0"
	code1    = "c0de000000000000000000000000000000000000000000000000000000000001"
	code2    = "c0de000000000000000000000000000000000000000000000000000000000002"
	allPass  = "yyyyyyyyyyyyyyyy"
	oneFail  = "yyyyyyyyyyyyynyy"
	saltBase = "salt-0123456789-"
)

var names = []string{"ada", "bob", "cyd", "dan", "eve", "fay", "gus", "hal", "ivy"}

// pay sets the coins of the next call. testing.SetRealm must be called in
// the frame that makes the call, so it stays inline at each call site.
func pay(send int64) {
	if send > 0 {
		testing.SetOriginSend(chain.Coins{{"ugnot", send}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func user(name string) address { return testutils.TestAddress(name) }

// setup registers the reviewers once and funds the realm so Claim can pay.
func setup(cur realm) {
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{"ugnot", 1_000_000_000}})
	for _, n := range names {
		if getReviewer(user(n)) == nil {
			testing.SetRealm(testing.NewUserRealm(user(n)))
			pay(10_000)
			Register(cross(cur), n, "https://github.com/"+n)
		}
	}
}

// books checks that every ugnot the realm holds is owed to someone.
func books(t *testing.T) {
	t.Helper()
	uassert.Equal(t, Held(), Owed(), "held and owed ugnot differ")
}

func salt(a address) string { return saltBase + a.String()[:8] }

// review runs commit and reveal for every seat with the verdicts given in
// seat order, then skips past the reveal window if a seat stays silent.
func runReview(cur realm, t *testing.T, id uint64, verdicts []review.Verdict, hashes []string, lists []string) {
	req := getRequest(id)
	for i, s := range req.Round.Seats {
		if verdicts[i] == review.NoVerdict {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		pay(0)
		CommitReview(cross(cur), id, review.ReviewCommit(id, s.Addr, verdicts[i], hashes[i], lists[i], salt(s.Addr)))
	}
	if !req.Round.allCommitted() {
		testing.SkipHeights(721) // past the commit window
	}
	for i, s := range req.Round.Seats {
		if verdicts[i] == review.NoVerdict {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		pay(0)
		RevealReview(cross(cur), id, verdicts[i].String(), hashes[i], lists[i], "notes from "+s.Addr.String()[:6], salt(s.Addr))
	}
}

func request(cur realm, t *testing.T, requester address, path string, fee int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(requester))
	pay(fee)
	id := RequestReview(cross(cur), path, "please review")
	testing.SetRealm(testing.NewUserRealm(requester))
	pay(0)
	Draw(cross(cur), id)
	return id
}

func TestClearThenChallengeUpheld(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	path := "gno.land/r/g1someone/app/v0"
	author := user("author")
	id := request(cur, t, author, path, 1000)
	req := getRequest(id)
	urequire.Equal(t, 3, len(req.Round.Seats))
	uassert.Equal(t, "in review", StatusOf(path))

	runReview(cur, t, id,
		[]review.Verdict{review.Clear, review.Clear, review.Concerns},
		[]string{code1, code1, code1}, []string{allPass, allPass, oneFail})
	FinalizeReview(cross(cur), id)

	uassert.True(t, IsCleared(path))
	uassert.Equal(t, code1, ClearedCodeHash(path))
	uassert.True(t, strings.Contains(TrustedPaths(), "g1someone/app/v0"))
	rec := getRecord(path)
	uassert.Equal(t, 2, len(rec.Clearers))
	// 1000 fee: 50 protocol, 950 split between the two clearers.
	for _, a := range rec.Clearers {
		uassert.Equal(t, int64(475), Claimable(a))
	}
	uassert.Equal(t, int64(0), Claimable(req.Round.Seats[2].Addr), "minority seat is not paid")

	// A user challenges within the liability period.
	challenger := user("whitehat")
	testing.SetRealm(testing.NewUserRealm(challenger))
	pay(200)
	cid := OpenChallenge(cross(cur), path, "Withdraw lets any caller drain the vault: no owner check.")
	uassert.False(t, IsCleared(path), "a challenged path leaves the list")
	uassert.False(t, strings.Contains(TrustedPaths(), "g1someone/app/v0"))

	testing.SetRealm(testing.NewUserRealm(challenger))
	pay(0)
	DrawJury(cross(cur), cid)
	c := getChallenge(cid)
	for _, s := range c.Round.Seats {
		uassert.False(t, contains(rec.Clearers, s.Addr), "clearers never judge their own clearance")
	}
	for _, s := range c.Round.Seats {
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		pay(0)
		CommitJury(cross(cur), cid, review.JuryCommit(cid, s.Addr, review.Uphold, salt(s.Addr)))
	}
	for _, s := range c.Round.Seats {
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		pay(0)
		RevealJury(cross(cur), cid, "uphold", "confirmed on a local node", salt(s.Addr))
	}
	stakesBefore := getReviewer(rec.Clearers[0]).Stake
	FinalizeChallenge(cross(cur), cid)

	uassert.Equal(t, "revoked", StatusOf(path))
	uassert.Equal(t, stakesBefore/2, getReviewer(rec.Clearers[0]).Stake, "each clearer loses half its stake")
	// Bond 200: 20 jury fee, 180 back. Slashed 2 x 5000 = 10000: 7000 to the challenger.
	uassert.Equal(t, int64(180+7000), Claimable(challenger))
	uassert.Equal(t, int64(10000), c.Slashed)

	// The challenger withdraws its reward.
	testing.SetRealm(testing.NewUserRealm(challenger))
	pay(0)
	Claim(cross(cur))
	uassert.Equal(t, int64(0), Claimable(challenger))
}

func TestConcernsArePublishedNotTrusted(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	path := "gno.land/r/nym-shady123/vault"
	id := request(cur, t, user("asker"), path, 600)
	runReview(cur, t, id,
		[]review.Verdict{review.Concerns, review.Concerns, review.Clear},
		[]string{code2, code2, code2}, []string{oneFail, oneFail, allPass})
	FinalizeReview(cross(cur), id)
	uassert.Equal(t, "concerns", StatusOf(path))
	uassert.False(t, IsCleared(path))
	out := Render("request/" + itoa(id))
	uassert.True(t, strings.Contains(out, "**fail**"), "failed checks are shown")
	uassert.True(t, strings.Contains(out, "notes from"), "notes are shown")
	// The package page lists the failed check by name, and the search box
	// leads to the same page.
	pathPage := Render("path/" + path)
	uassert.True(t, strings.Contains(pathPage, "[!WARNING] Concerns"))
	uassert.True(t, strings.Contains(pathPage, "14. Single-denom balance checks"), "failed check listed")
	uassert.Equal(t, pathPage, Render("check?pkgpath=gno.land%2Fr%2Fnym-shady123%2Fvault"))
	// A new request is allowed after concerns.
	testing.SetRealm(testing.NewUserRealm(user("asker")))
	pay(600)
	RequestReview(cross(cur), path, "second opinion")
}

func TestNoDecisionRefundsAndSlashesSilence(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	path := "gno.land/r/nym-quiet123/app"
	asker := user("refund")
	id := request(cur, t, asker, path, 400)
	silent := getRequest(id).Round.Seats[2].Addr
	stake := getReviewer(silent).Stake
	runReview(cur, t, id,
		[]review.Verdict{review.Clear, review.Concerns, review.NoVerdict},
		[]string{code1, code1, ""}, []string{allPass, oneFail, ""})
	// Both committed seats revealed: the round is done without waiting.
	FinalizeReview(cross(cur), id)

	uassert.Equal(t, "not reviewed", StatusOf(path))
	missed := stake / 20 // 5%
	uassert.Equal(t, stake-missed, getReviewer(silent).Stake)
	uassert.Equal(t, 1, getReviewer(silent).Missed)
	uassert.Equal(t, int64(400)+missed, Claimable(asker), "fee back plus the silent seat's penalty")
}

func TestCommitRevealRules(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	id := request(cur, t, user("rules"), "gno.land/r/nym-rules123/app", 300)
	seats := getRequest(id).Round.Seats
	a := seats[0].Addr
	h := review.ReviewCommit(id, a, review.Clear, code1, allPass, salt(a))

	testing.SetRealm(testing.NewUserRealm(user("outsider")))
	pay(0)
	uassert.AbortsWithMessage(t, cur, "you do not hold a seat in this round", func() { CommitReview(cross(cur), id, h) })
	testing.SetRealm(testing.NewUserRealm(a))
	pay(0)
	uassert.AbortsWithMessage(t, cur, "the reveal phase is not open", func() {
		RevealReview(cross(cur), id, "clear", code1, allPass, "", salt(a))
	})
	CommitReview(cross(cur), id, h)
	uassert.AbortsWithMessage(t, cur, "already committed", func() { CommitReview(cross(cur), id, h) })

	for _, s := range seats[1:] {
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		pay(0)
		CommitReview(cross(cur), id, review.ReviewCommit(id, s.Addr, review.Clear, code1, allPass, salt(s.Addr)))
	}
	testing.SetRealm(testing.NewUserRealm(a))
	pay(0)
	uassert.AbortsWithMessage(t, cur, "reveal does not match the commit", func() {
		RevealReview(cross(cur), id, "concerns", code1, oneFail, "", salt(a))
	})
	uassert.AbortsWithMessage(t, cur, "a clear verdict cannot fail a check", func() {
		RevealReview(cross(cur), id, "clear", code1, oneFail, "", salt(a))
	})
	RevealReview(cross(cur), id, "clear", code1, allPass, "", salt(a))
	uassert.AbortsWithMessage(t, cur, "the round is still in its reveal phase", func() { FinalizeReview(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "already revealed", func() {
		RevealReview(cross(cur), id, "clear", code1, allPass, "", salt(a))
	})
}

func TestDrawExclusions(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	// The namespace owner, the requester and the funders are never drawn.
	owner := user("ada")
	path := "gno.land/r/" + owner.String() + "/app"
	for i := 0; i < 8; i++ {
		testing.SetRealm(testing.NewUserRealm(user("bob")))
		pay(300)
		id := RequestReview(cross(cur), path+itoa(uint64(i)), "")
		testing.SetRealm(testing.NewUserRealm(user("cyd")))
		pay(300)
		Fund(cross(cur), id)
		pay(0)
		Draw(cross(cur), id)
		for _, s := range getRequest(id).Round.Seats {
			uassert.True(t, s.Addr != owner && s.Addr != user("bob") && s.Addr != user("cyd"), "excluded reviewer drawn")
		}
		runReview(cur, t, id,
			[]review.Verdict{review.Invalid, review.Invalid, review.Invalid},
			[]string{code1, code1, code1}, []string{"----------------", "----------------", "----------------"})
		FinalizeReview(cross(cur), id)
		uassert.Equal(t, "invalid", StatusOf(path+itoa(uint64(i))))
	}
}

func TestRequestRules(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(user("r1")))
	pay(300)
	uassert.AbortsWithMessage(t, cur, "path must start with gno.land/r/ or gno.land/p/", func() {
		RequestReview(cross(cur), "example.com/r/a/b", "")
	})
	testing.SetRealm(testing.NewUserRealm(user("r1")))
	pay(100)
	id := RequestReview(cross(cur), "gno.land/p/nym-lib123/math", "")
	testing.SetRealm(testing.NewUserRealm(user("r1")))
	pay(0)
	uassert.AbortsWithMessage(t, cur, "the request needs at least 0.0003 GNOT", func() { Draw(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(user("r2")))
	pay(100)
	uassert.AbortsWithMessage(t, cur, "this path is already requested", func() {
		RequestReview(cross(cur), "gno.land/p/nym-lib123/math", "")
	})
	testing.SetRealm(testing.NewUserRealm(user("r2")))
	pay(0)
	uassert.AbortsWithMessage(t, cur, "only the requester can cancel", func() { CancelRequest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(user("r1")))
	pay(0)
	CancelRequest(cross(cur), id)
	uassert.Equal(t, int64(100), Claimable(user("r1")))
	uassert.Equal(t, "not reviewed", StatusOf("gno.land/p/nym-lib123/math"))
}

func TestReviewerStakeLifecycle(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	a := user("staker")
	testing.SetRealm(testing.NewUserRealm(a))
	pay(1000)
	Register(cross(cur), "staker", "")
	pay(500)
	uassert.AbortsWithMessage(t, cur, "already registered: use AddStake", func() { Register(cross(cur), "staker", "") })
	AddStake(cross(cur))
	stake := getReviewer(a).Stake
	testing.SetRealm(testing.NewUserRealm(a))
	pay(0)
	Unbond(cross(cur), 300)
	uassert.Equal(t, stake-300, getReviewer(a).Stake)
	uassert.AbortsContains(t, cur, "unbonding until", func() { Withdraw(cross(cur)) })
	testing.SkipHeights(48*720 + 1)
	testing.SetRealm(testing.NewUserRealm(a))
	pay(0)
	Withdraw(cross(cur))
	uassert.Equal(t, int64(300), Claimable(a))

	testing.SetRealm(testing.NewUserRealm(user("newbie")))
	pay(10)
	uassert.AbortsWithMessage(t, cur, "stake below the minimum of 1000ugnot", func() { Register(cross(cur), "newbie", "") })
	testing.SetRealm(testing.NewUserRealm(user("newbie")))
	pay(1000)
	uassert.AbortsWithMessage(t, cur, "handle may only use a-z, 0-9, _ and -", func() { Register(cross(cur), "New|bie", "") })
	uassert.AbortsWithMessage(t, cur, "link must be an https URL of at most 200 characters", func() {
		Register(cross(cur), "newbie", "javascript:alert(1)")
	})
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(user("mallory")))
	pay(300)
	id := RequestReview(cross(cur), "gno.land/r/nym-mallory123/app", "| broken | table\n# heading [link](https://evil)")
	out := Render("request/" + itoa(id))
	uassert.False(t, strings.Contains(out, "\n# heading"), "a note cannot open a heading")
	uassert.True(t, strings.Contains(Render(""), "Readfirst"))
	uassert.True(t, strings.Contains(Render("how"), "gno-ai-contract-review"))
	uassert.True(t, strings.Contains(Render("how"), "within 1 hour"))
	uassert.False(t, strings.Contains(Render("how"), "1 hours"))
	uassert.False(t, strings.Contains(Render("how"), "1 days"))
	uassert.True(t, strings.Contains(Render("list"), "-trusted-paths"))
	uassert.True(t, strings.Contains(Render("reviewer/"+user("ada").String()), "@ada"))
	uassert.True(t, strings.Contains(Render("path/gno.land/r/nym-unknown123/x"), "Not reviewed yet"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	uassert.True(t, strings.Contains(Render("check?pkgpath=not-a-path"), "Not a package path"))
	uassert.True(t, strings.Contains(Render("request/"+itoa(id)), "func=CancelRequest&id="), "cancel action")

	// Coins sent to a function that takes none are refused.
	testing.SetRealm(testing.NewUserRealm(user("mallory")))
	pay(5)
	uassert.AbortsWithMessage(t, cur, "this function takes no coins", func() { Draw(cross(cur), id) })
}

func itoa(n uint64) string {
	s := ""
	if n == 0 {
		return "0"
	}
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}

// clear runs a unanimous clear review of path and returns its clearers.
func clear(cur realm, t *testing.T, path string) []address {
	id := request(cur, t, user("req-"+path[len(path)-3:]), path, 300)
	runReview(cur, t, id,
		[]review.Verdict{review.Clear, review.Clear, review.Clear},
		[]string{code1, code1, code1}, []string{allPass, allPass, allPass})
	FinalizeReview(cross(cur), id)
	urequire.True(t, IsCleared(path))
	return getRecord(path).Clearers
}

func jury(cur realm, t *testing.T, cid uint64, v review.Verdict) {
	DrawJury(cross(cur), cid)
	c := getChallenge(cid)
	for _, s := range c.Round.Seats {
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		CommitJury(cross(cur), cid, review.JuryCommit(cid, s.Addr, v, salt(s.Addr)))
	}
	for _, s := range c.Round.Seats {
		testing.SetRealm(testing.NewUserRealm(s.Addr))
		RevealJury(cross(cur), cid, v.String(), "", salt(s.Addr))
	}
	FinalizeChallenge(cross(cur), cid)
}

func TestChallengeDismissedPaysClearers(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	path := "gno.land/p/nym-solid123/lib"
	clearers := clear(cur, t, path)
	before := Claimable(clearers[0])
	troll := user("troll")
	testing.SetRealm(testing.NewUserRealm(troll))
	pay(400)
	cid := OpenChallenge(cross(cur), path, "I do not like this package at all.")
	pay(0)
	jury(cur, t, cid, review.Dismiss)
	uassert.True(t, IsCleared(path), "a dismissed challenge restores the clearance")
	// Bond 400: 40 jury fee, 360 split between the three clearers.
	uassert.Equal(t, before+120, Claimable(clearers[0]))
	uassert.Equal(t, int64(0), Claimable(troll))
}

func TestChallengeAfterLiabilityDoesNotSlash(cur realm, t *testing.T) {
	defer books(t)
	setup(cur)
	path := "gno.land/r/nym-old123/app"
	clearers := clear(cur, t, path)
	stake := getReviewer(clearers[0]).Stake
	testing.SkipHeights(24*720 + 1) // past the liability period
	finder := user("finder")
	testing.SetRealm(testing.NewUserRealm(finder))
	pay(200)
	cid := OpenChallenge(cross(cur), path, "A later dependency upgrade broke the payment guard.")
	pay(0)
	jury(cur, t, cid, review.Uphold)
	uassert.Equal(t, "revoked", StatusOf(path))
	uassert.Equal(t, stake, getReviewer(clearers[0]).Stake, "no slash once liability is over")
	uassert.Equal(t, int64(180), Claimable(finder), "bond back less the jury fee")
}
