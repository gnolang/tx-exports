package gage

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Register records a claim. It must be called by a deployed realm, normally
// from that realm's init: the calling realm's package path becomes the
// claim's source of truth. author is the address that will stake behind the
// claim; the claim stays Pending, and invisible to challengers, until that
// address calls Stake.
func Register(cur realm, c pg.Claim, author address) uint64 {
	assertIdle()
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		panic("gage: Register must be called by a deployed claim realm")
	}
	path := prev.PkgPath()
	if strings.Contains(path, "#") {
		panic("gage: sub-realms cannot register claims")
	}
	if _, dup := byPath[path]; dup {
		panic("gage: this realm already registered a claim")
	}
	if !c.Valid() {
		panic("gage: claim was not built with gage.NewClaim")
	}
	if !author.IsValid() {
		panic("gage: invalid author address")
	}
	meta := c.Meta()
	if err := meta.Validate(); err != nil {
		panic("gage: " + err.Error())
	}

	id := uint64(len(claims) + 1)
	rec := &claimRec{
		id:            id,
		path:          path,
		author:        author,
		claim:         c,
		meta:          meta,
		state:         Pending,
		createdHeight: runtime.ChainHeight(),
	}
	claims = append(claims, rec)
	byPath[path] = id
	a := authorOf(author)
	a.claims = append(a.claims, id)

	log("register", id, author, 0, path)
	chain.Emit("GageRegister", "claim", u(id), "path", path, "author", author.String())
	return id
}

// Stake opens a Pending claim. Only the claim's author can call it, with
// at least MinStake ugnot attached. expiry is a block height.
//
// The stake cannot be withdrawn early. It comes back in Settle after expiry,
// or goes to whoever breaks the claim first.
func Stake(cur realm, id uint64, expiry int64) {
	assertIdle()
	who, amount := payer(cur)
	rec := getClaim(id)
	if rec.state != Pending {
		panic("gage: claim is already staked")
	}
	if who != rec.author {
		panic("gage: only the author named by the claim realm can open it")
	}
	h := runtime.ChainHeight()
	if expiry < h+MinDuration {
		panic("gage: expiry must be at least " + i(MinDuration) + " blocks ahead")
	}
	if expiry > h+MaxDuration {
		panic("gage: expiry is too far ahead")
	}

	rec.state = Open
	rec.pot = amount
	rec.openedHeight = h
	rec.openedTime = time.Now().Unix()
	rec.expiry = expiry
	rec.accruedAt = h
	rec.backers = []backer{{addr: who, amount: amount}}
	backings[who] = append(backings[who], id)
	totalLocked += amount
	nOpen++

	log("stake", id, who, amount, "expiry "+i(expiry))
	chain.Emit("GageStake", "claim", u(id), "from", who.String(), "amount", i(amount), "expiry", i(expiry))
}

// TopUp adds to the pot of an Open claim. Anyone can sponsor a claim. The
// same rules apply as for the author's stake: locked until expiry, returned
// in full if the claim holds, lost in full if it is broken.
func TopUp(cur realm, id uint64) {
	assertIdle()
	who, amount := payer(cur)
	rec := getClaim(id)
	h := runtime.ChainHeight()
	if rec.state != Open || h >= rec.expiry {
		panic("gage: claim is not open for top-ups")
	}
	rec.accrue(h)

	found := false
	for k := range rec.backers {
		if rec.backers[k].addr == who {
			rec.backers[k].amount += amount
			found = true
			break
		}
	}
	if !found {
		if len(rec.backers) >= MaxBackers {
			panic("gage: this claim has the maximum number of backers")
		}
		rec.backers = append(rec.backers, backer{addr: who, amount: amount})
		backings[who] = append(backings[who], id)
	}
	rec.pot += amount
	totalLocked += amount

	log("topup", id, who, amount, "")
	chain.Emit("GageTopUp", "claim", u(id), "from", who.String(), "amount", i(amount), "pot", i(rec.pot))
}

// ExtendExpiry moves the expiry later. Only the author, only while the
// claim is still Open and unexpired, and never earlier.
func ExtendExpiry(cur realm, id uint64, newExpiry int64) {
	assertIdle()
	who := cur.Previous().Address()
	rec := getClaim(id)
	h := runtime.ChainHeight()
	if who != rec.author {
		panic("gage: only the author can extend the expiry")
	}
	if rec.state != Open || h >= rec.expiry {
		panic("gage: claim is not open")
	}
	if newExpiry <= rec.expiry {
		panic("gage: expiry can only move later")
	}
	if newExpiry > h+MaxDuration {
		panic("gage: expiry is too far ahead")
	}
	old := rec.expiry
	rec.expiry = newExpiry
	log("extend", id, who, 0, i(old)+" -> "+i(newExpiry))
	chain.Emit("GageExtend", "claim", u(id), "from", i(old), "to", i(newExpiry))
}

// Commit records the hash of an input the caller intends to reveal.
// The hash is gage.CommitHash(input, salt, caller, id). It costs nothing
// but gas, and reveals nothing about the input.
func Commit(cur realm, id uint64, hash string) {
	assertIdle()
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("gage: commits must come from a user account")
	}
	who := prev.Address()
	rec := getClaim(id)
	h := runtime.ChainHeight()
	if rec.state != Open || h >= rec.expiry {
		panic("gage: claim is not open")
	}
	if !pg.ValidHash(hash) {
		panic("gage: hash must be 64 lowercase hex characters")
	}
	live := 0
	for k := range rec.commits {
		c := &rec.commits[k]
		if c.hash == hash {
			panic("gage: this hash is already committed")
		}
		if c.challenger == who && c.status == commitLive && h <= revealDeadline(c.height) {
			live++
		}
	}
	if live >= MaxLiveCommits {
		panic("gage: too many pending commits on this claim; reveal or let them expire")
	}

	rec.commits = append(rec.commits, commit{challenger: who, hash: hash, height: h})
	rec.commitUntil = revealDeadline(h)
	pendings[who] = append(pendings[who], commitRef{claim: id, index: len(rec.commits) - 1})

	log("commit", id, who, 0, "")
	chain.Emit("GageCommit", "claim", u(id), "challenger", who.String(), "hash", hash,
		"revealFrom", i(h+RevealDelay), "revealUntil", i(revealDeadline(h)))
}

// Reveal opens a commit. The registry recomputes the hash from input, salt,
// the caller and the claim id, finds the caller's matching commit, and runs
// the claim on input. If the claim fails, the whole pot is sent to the
// caller before this function returns, and the claim becomes Broken.
//
// It returns "broken" or "holds". A reveal that holds is recorded as a
// failed attempt and costs only gas.
func Reveal(cur realm, id uint64, input, salt string) string {
	assertIdle()
	who := cur.Previous().Address()
	rec := getClaim(id)
	if rec.state != Open {
		panic("gage: claim is not open")
	}
	if len(salt) < pg.MinSaltLen {
		panic("gage: salt is too short")
	}
	if len(input) > pg.MaxInput {
		panic("gage: input is too large")
	}
	hash := pg.CommitHash(input, salt, who, id)
	var c *commit
	for k := range rec.commits {
		if rec.commits[k].hash == hash && rec.commits[k].challenger == who {
			c = &rec.commits[k]
			break
		}
	}
	if c == nil {
		panic("gage: no commit of yours matches this input and salt")
	}
	if c.status != commitLive {
		panic("gage: this commit was already revealed")
	}
	h := runtime.ChainHeight()
	if h < c.height+RevealDelay {
		panic("gage: too early, reveal opens in " + i(c.height+RevealDelay-h) + " blocks")
	}
	if h > revealDeadline(c.height) {
		panic("gage: reveal window closed " + i(h-revealDeadline(c.height)) + " blocks ago")
	}

	running = true
	res := rec.claim.Check(input)
	running = false

	c.revealHeight = h
	if !res.Broken {
		c.status = commitFailed
		rec.failedTries++
		// This commit no longer holds Settle back; find the latest one that does.
		rec.commitUntil = 0
		for k := range rec.commits {
			if rec.commits[k].status == commitLive && revealDeadline(rec.commits[k].height) > rec.commitUntil {
				rec.commitUntil = revealDeadline(rec.commits[k].height)
			}
		}
		log("attempt", id, who, 0, "")
		chain.Emit("GageReveal", "claim", u(id), "challenger", who.String(), "result", "holds")
		return "holds"
	}

	// Broken: effects first, then the single transfer.
	c.status = commitWon
	amount := rec.pot
	rec.state = Broken
	rec.pot = 0
	rec.brokenBy = who
	rec.brokenHeight = h
	rec.brokenInput = input
	rec.brokenReason = res.Reason
	rec.brokenPanic = res.Panicked
	rec.payout = amount
	totalLocked -= amount
	totalPaidOut += amount
	nOpen--
	nBroken++
	authorOf(rec.author).broken++
	b := breakerOf(who)
	b.breaks = append(b.breaks, breakRec{claim: id, height: h, amount: amount})
	b.earned += amount

	send(cur, who, amount)

	log("break", id, who, amount, res.Reason)
	chain.Emit("GageBreak", "claim", u(id), "challenger", who.String(), "amount", i(amount), "reason", res.Reason)
	return "broken"
}

// Settle closes an expired, unbroken claim: every backer gets exactly what
// they put in, and the claim becomes Held. Anyone can call it.
//
// It is possible once the expiry has passed and the last commit made before
// expiry has had its full reveal window.
func Settle(cur realm, id uint64) {
	assertIdle()
	rec := getClaim(id)
	if rec.state != Open {
		panic("gage: claim is not open")
	}
	h := runtime.ChainHeight()
	if at := rec.settleableAt(); h < at {
		panic("gage: not settleable for another " + i(at-h) + " blocks")
	}
	rec.accrue(rec.expiry)

	total := rec.pot
	rec.state = Held
	rec.pot = 0
	rec.heldHeight = h
	rec.standing = rec.accrued
	totalLocked -= total
	totalReturned += total
	nOpen--
	nHeld++
	a := authorOf(rec.author)
	a.held++
	a.standing += rec.standing

	var sent int64
	for _, bk := range rec.backers {
		send(cur, bk.addr, bk.amount)
		sent += bk.amount
		log("withdraw", id, bk.addr, bk.amount, "")
		chain.Emit("GageWithdraw", "claim", u(id), "to", bk.addr.String(), "amount", i(bk.amount))
	}
	if sent != total {
		panic("gage: accounting error, refunds do not equal the pot")
	}

	log("held", id, rec.author, total, "standing +"+i(rec.standing))
	chain.Emit("GageHeld", "claim", u(id), "author", rec.author.String(), "returned", i(total), "standing", i(rec.standing))
}

// ---- helpers ----

// payer authenticates a paying caller and returns who paid and how much.
// The caller must be a plain user call (not a script or another realm), so
// that the coins attached to the transaction really arrived at this realm.
func payer(cur realm) (address, int64) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("gage: staking must be a direct call from a user account")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("gage: send ugnot only")
	}
	amount := sent[0].Amount
	if amount < MinStake {
		panic("gage: minimum is " + i(MinStake) + " ugnot")
	}
	return prev.Address(), amount
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

func revealDeadline(commitHeight int64) int64 {
	return commitHeight + RevealDelay + RevealWindow
}

// settleableAt is the first height at which Settle succeeds.
func (rec *claimRec) settleableAt() int64 {
	at := rec.expiry
	if rec.commitUntil+1 > at {
		at = rec.commitUntil + 1
	}
	return at
}

// accrue adds pot × elapsed blocks, in whole GNOT·blocks, up to height `to`
// (never past the expiry). The split multiplication cannot overflow int64.
func (rec *claimRec) accrue(to int64) {
	if to > rec.expiry {
		to = rec.expiry
	}
	d := to - rec.accruedAt
	if d <= 0 {
		return
	}
	rec.accrued += stakeBlocks(rec.pot, d)
	rec.accruedAt = to
}

// stakeBlocks is floor(ugnot × blocks / 1e6) without overflow.
func stakeBlocks(ugnot, blocks int64) int64 {
	return (ugnot/1_000_000)*blocks + (ugnot%1_000_000)*blocks/1_000_000
}

func authorOf(addr address) *authorRec {
	a, ok := authors[addr]
	if !ok {
		a = &authorRec{}
		authors[addr] = a
		authorIx = append(authorIx, addr)
	}
	return a
}

func breakerOf(addr address) *breakerRec {
	b, ok := breakers[addr]
	if !ok {
		b = &breakerRec{}
		breakers[addr] = b
		breakIx = append(breakIx, addr)
	}
	return b
}

func log(kind string, id uint64, actor address, amount int64, note string) {
	feed = append(feed, activity{
		height: runtime.ChainHeight(),
		time:   time.Now().Unix(),
		kind:   kind,
		claim:  id,
		actor:  actor,
		amount: amount,
		note:   note,
	})
}

func i(n int64) string  { return strconv.FormatInt(n, 10) }
func u(n uint64) string { return strconv.FormatUint(n, 10) }
