package balablu

// Public functions that change state. They are "crossing" functions (their
// first parameter is a realm), so gnoweb lists them in the Actions tab and
// wallets/gnokey can call them. Each reads the caller and the block time,
// then hands off to the plain functions in the other files.

import (
	"chain/runtime/unsafe"
	"time"
)

// caller is whoever called the crossing function: a user, or another realm.
func caller(cur realm) address { return cur.Previous().Address() }

func now() int64 { return time.Now().Unix() }

func init() {
	// Whoever deploys the realm is the first council member. Start-up stays
	// small; the starter encyclopedia is written by Seed in its own
	// transaction.
	me := unsafe.OriginCaller()
	if me == "" {
		return // no deployer (unit tests): tests set up their own state
	}
	check(addCouncil(me, me))
}

var didSeed bool

// Seed (council, once) writes the starter crypto encyclopedia.
func Seed(cur realm) {
	who := caller(cur)
	if !council[who] {
		panic("council only")
	}
	if didSeed {
		panic("already seeded")
	}
	didSeed = true
	seed(who, now())
}

// ---- playing ----

// Join gives you 1000 free practice points (once). They have no money value.
func Join(cur realm) { check(join(caller(cur))) }

// Daily pays your daily bonus: 100 points, +10 for each day of your streak.
func Daily(cur realm) int64 {
	n, err := daily(caller(cur), now())
	check(err)
	return n
}

// Bet spends points on FACT (fact=true) or BALABLU (fact=false).
// Returns the shares you got; each winning share pays 1 point.
func Bet(cur realm, claimID int, fact bool, points int64) int64 {
	n, err := bet(caller(cur), claimID, fact, points, now())
	check(err)
	return n
}

// Sell cashes out shares early at today's odds. Returns the points you got.
func Sell(cur realm, claimID int, fact bool, shares int64) int64 {
	n, err := sell(caller(cur), claimID, fact, shares, now())
	check(err)
	return n
}

// Collect pays out your shares once a claim is settled (or refunds a voided one).
func Collect(cur realm, claimID int) int64 {
	n, err := collect(caller(cur), claimID, now())
	check(err)
	return n
}

// ---- contributing ----

// Propose adds a claim. rule says how it is judged ("FACT if …"). slug links
// it to a page (or ""). prior is your starting guess, 1-99 percent. For a
// forecast, settles is a unix time and settleBy names the deciding source;
// use 0 and "" for a plain fact.
func Propose(cur realm, text, rule, slug string, prior, settles int64, settleBy string) int {
	id, err := propose(caller(cur), text, rule, slug, prior, settles, settleBy, now())
	check(err)
	return id
}

// AddSource attaches evidence (an https link and a short quote) to a claim.
func AddSource(cur realm, claimID int, url, quote string) {
	check(addSource(caller(cur), claimID, url, quote))
}

// ProposeProject opens a project page with the standard due-diligence
// checklist (6 claims). Costs 100 points; wallets only.
func ProposeProject(cur realm, slug, title, category, about string) {
	check(proposeProject(caller(cur), slug, title, category, about, now()))
}

// ---- rulings ----

// Challenge starts a ruling: say FACT or BALABLU, give a source and a quote,
// and post a 50-point bond. For BALABLU you may give the corrected sentence,
// which opens as a new claim if you win.
func Challenge(cur realm, claimID int, fact bool, url, quote, correction string) {
	check(challenge(caller(cur), claimID, fact, url, quote, correction, now()))
}

// Object flips a running ruling by posting double the last bond, with a
// source. The third objection sends it to the council.
func Object(cur realm, claimID int, url, quote, correction string) {
	check(object(caller(cur), claimID, url, quote, correction, now()))
}

// Finalize settles a ruling whose objection window has passed. Anyone may call it.
func Finalize(cur realm, claimID int) { check(finalize(claimID, now())) }

// ---- council ----

// Vote (council): on an escalated ruling, a majority decides. On an open
// claim, starts a ruling without a bond that anyone can object to.
func Vote(cur realm, claimID int, fact bool) { check(vote(caller(cur), claimID, fact, now())) }

// Void (council) withdraws a broken claim and refunds every stake.
func Void(cur realm, claimID int) { check(void(caller(cur), claimID, now())) }

// JoinCouncil takes a council seat on merit: 10+ settled calls and a truth
// score of 70+.
func JoinCouncil(cur realm) { check(joinCouncil(caller(cur))) }

// AddCouncil (council) adds a member.
func AddCouncil(cur realm, member address) { check(addCouncil(caller(cur), member)) }

// SetPage (council) creates or edits a page. kind is "topic" or "project".
func SetPage(cur realm, slug, title, body, kind, category string) {
	check(setPage(caller(cur), slug, title, body, kind, category, now()))
}

// SetRelayer (council) sets the server key that may act for guests.
func SetRelayer(cur realm, r address) { check(setRelayer(caller(cur), r)) }

// ---- guest play: the BalaBlu server signs for visitors without a wallet ----

func asGuest(cur realm, guest string) address {
	if relayer == "" || caller(cur) != relayer {
		panic("relayer only")
	}
	a, err := guestAddr(guest)
	check(err)
	if !joined[a] {
		check(join(a))
	}
	return a
}

// GuestJoin (relayer only) gives a guest their free points.
func GuestJoin(cur realm, guest string) { asGuest(cur, guest) }

// GuestDaily (relayer only) pays a guest's daily bonus.
func GuestDaily(cur realm, guest string) int64 {
	n, err := daily(asGuest(cur, guest), now())
	check(err)
	return n
}

// GuestBet (relayer only) places a bet for a guest.
func GuestBet(cur realm, guest string, claimID int, fact bool, points int64) int64 {
	n, err := bet(asGuest(cur, guest), claimID, fact, points, now())
	check(err)
	return n
}

// GuestSell (relayer only) cashes out for a guest.
func GuestSell(cur realm, guest string, claimID int, fact bool, shares int64) int64 {
	n, err := sell(asGuest(cur, guest), claimID, fact, shares, now())
	check(err)
	return n
}

// GuestCollect (relayer only) collects for a guest.
func GuestCollect(cur realm, guest string, claimID int) int64 {
	n, err := collect(asGuest(cur, guest), claimID, now())
	check(err)
	return n
}

// GuestChallenge (relayer only) starts a ruling for a guest.
func GuestChallenge(cur realm, guest string, claimID int, fact bool, url, quote, correction string) {
	check(challenge(asGuest(cur, guest), claimID, fact, url, quote, correction, now()))
}

// GuestObject (relayer only) objects to a ruling for a guest.
func GuestObject(cur realm, guest string, claimID int, url, quote, correction string) {
	check(object(asGuest(cur, guest), claimID, url, quote, correction, now()))
}
