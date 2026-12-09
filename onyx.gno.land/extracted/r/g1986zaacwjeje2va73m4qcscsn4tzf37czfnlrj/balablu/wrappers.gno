package balablu

// Public functions that change state. They are "crossing" functions (their
// first parameter is a realm), so gnoweb lists them in the Actions tab and
// wallets/gnokey can call them. Each reads the caller, then hands off to
// logic.gno.

import "chain/runtime/unsafe"

// caller is whoever called the crossing function: a user, or another realm.
func caller(cur realm) address { return cur.Previous().Address() }

func init() {
	// Whoever deploys the realm is the first council member and seeds the
	// starter encyclopedia.
	me := unsafe.OriginCaller()
	if me == "" {
		return // no deployer (unit tests): tests set up their own state
	}
	check(addCouncil(me, me))
	seed(me)
}

// Join gives you 1000 free practice points (once). They have no money value.
func Join(cur realm) { check(join(caller(cur))) }

// Propose adds a claim. rule says how it will be judged ("FACT if …").
// slug links it to an encyclopedia page (or ""), prior is your starting
// guess, 1-99 percent.
func Propose(cur realm, text, rule, slug string, prior int64) int {
	id, err := propose(caller(cur), text, rule, slug, prior)
	check(err)
	return id
}

// Bet spends points on FACT (fact=true) or BALABLU (fact=false).
// Returns the shares you got; each winning share pays 1 point.
func Bet(cur realm, claimID int, fact bool, points int64) int64 {
	n, err := bet(caller(cur), claimID, fact, points)
	check(err)
	return n
}

// Sell cashes out shares early at today's odds. Returns the points you got.
func Sell(cur realm, claimID int, fact bool, shares int64) int64 {
	n, err := sell(caller(cur), claimID, fact, shares)
	check(err)
	return n
}

// AddSource attaches evidence (an https link and a short quote) to a claim.
func AddSource(cur realm, claimID int, url, quote string) {
	check(addSource(caller(cur), claimID, url, quote))
}

// Collect pays out your winning shares once the council settles a claim.
func Collect(cur realm, claimID int) int64 {
	n, err := collect(caller(cur), claimID)
	check(err)
	return n
}

// Vote (council only): fact=true if the claim is true, false if it is bla-bla.
// A majority of the council settles it.
func Vote(cur realm, claimID int, fact bool) { check(vote(caller(cur), claimID, fact)) }

// AddCouncil (council only) adds a member.
func AddCouncil(cur realm, member address) { check(addCouncil(caller(cur), member)) }

// SetPage (council only) creates or edits an encyclopedia page.
func SetPage(cur realm, slug, title, body string) { check(setPage(caller(cur), slug, title, body)) }

// SetRelayer (council only) sets the server key that may act for guests.
func SetRelayer(cur realm, r address) { check(setRelayer(caller(cur), r)) }

// ---- Guest play: the BalaBlu server signs for visitors without a wallet. ----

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

// GuestBet (relayer only) places a bet for a guest.
func GuestBet(cur realm, guest string, claimID int, fact bool, points int64) int64 {
	n, err := bet(asGuest(cur, guest), claimID, fact, points)
	check(err)
	return n
}

// GuestSell (relayer only) cashes out for a guest.
func GuestSell(cur realm, guest string, claimID int, fact bool, shares int64) int64 {
	n, err := sell(asGuest(cur, guest), claimID, fact, shares)
	check(err)
	return n
}

// GuestCollect (relayer only) collects a guest's winnings.
func GuestCollect(cur realm, guest string, claimID int) int64 {
	n, err := collect(asGuest(cur, guest), claimID)
	check(err)
	return n
}
