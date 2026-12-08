// Package court exposes a reusable conflict-aware commit/reveal court.
package court

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/jury/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/sys/users"
)

const (
	JurorStake         int64 = 1_000_000
	UnregisterCooldown int64 = 600
	SlashBps           int64 = 2000
	MaxConflicts             = 259
)

type jurorRecord struct {
	registered, leaving, stake int64
	pending                    int
}

type courtCase struct {
	title, rulesHash, opener, domain string
	cutoff, commitEnd, revealEnd     int64
	quorum                           int
	conflicts                        avl.Tree
	ballot                           *jury.Case
	finalized                        bool
	finalizedAt                      int64
}

var registry avl.Tree
var cases avl.Tree
var caseCount uint64

func named(a address) bool { return users.ResolveAddress(a) != nil }

func lookupJuror(a address) *jurorRecord {
	record, _ := registry.Get(string(a)).(*jurorRecord)
	return record
}

func Register(cur realm) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("registration requires a direct call")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount != JurorStake {
		panic("exact juror stake required")
	}
	a := caller.Address()
	if !named(a) || lookupJuror(a) != nil {
		panic("a named, unregistered account is required")
	}
	registry.Set(string(a), &jurorRecord{registered: time.Now().Unix(), stake: JurorStake})
}

func Unregister(cur realm) {
	requireNoPayment(cur)
	record := lookupJuror(cur.Previous().Address())
	if record == nil || record.leaving != 0 || record.pending != 0 {
		panic("juror cannot leave")
	}
	record.leaving = time.Now().Unix()
}

func Withdraw(cur realm) {
	requireNoPayment(cur)
	a := cur.Previous().Address()
	record := lookupJuror(a)
	if record == nil || record.leaving == 0 || time.Now().Unix() < record.leaving+UnregisterCooldown || record.pending != 0 {
		panic("withdrawal unavailable")
	}
	registry.Remove(string(a))
	pay(cur, a, record.stake)
}

func caseKey(id uint64) string { return strconv.FormatUint(id, 10) }

func getCase(id uint64) *courtCase {
	value, _ := cases.Get(caseKey(id)).(*courtCase)
	if value == nil {
		panic("case not found")
	}
	return value
}

func OpenCase(cur realm, title, rulesHash string, conflicted []address, cutoff, commitSecs, revealSecs int64, quorum int) uint64 {
	requireNoPayment(cur)
	now := time.Now().Unix()
	if strings.TrimSpace(title) == "" || len(title) > 240 || len(rulesHash) != 64 || cutoff > now ||
		commitSecs < 60 || revealSecs < 60 || commitSecs > 30*86400 || revealSecs > 30*86400 ||
		len(conflicted) > MaxConflicts {
		panic("invalid case terms")
	}
	caseCount++
	caller := cur.Previous()
	opener := caller.PkgPath()
	if caller.IsUserCall() {
		opener = string(caller.Address())
	}
	c := &courtCase{
		title: title, rulesHash: rulesHash, opener: opener, cutoff: cutoff,
		domain:    cur.PkgPath() + "#" + caseKey(caseCount),
		commitEnd: now + commitSecs, revealEnd: now + commitSecs + revealSecs,
		quorum: quorum,
	}
	c.ballot = jury.NewCase(c.commitEnd, c.revealEnd, quorum)
	for _, a := range conflicted {
		c.conflicts.Set(string(a), true)
	}
	cases.Set(caseKey(caseCount), c)
	return caseCount
}

func Eligible(id uint64, a address) (bool, string) {
	c := getCase(id)
	record := lookupJuror(a)
	switch {
	case c.conflicts.Has(string(a)):
		return false, "conflicted"
	case record == nil:
		return false, "not registered"
	case record.registered >= c.cutoff:
		return false, "registered after cutoff"
	case record.leaving != 0:
		return false, "leaving"
	case record.stake < JurorStake:
		return false, "stake too low"
	case !named(a):
		return false, "name unavailable"
	}
	return true, ""
}

func Commit(cur realm, id uint64, hash string) {
	requireNoPayment(cur)
	a := cur.Previous().Address()
	if ok, reason := Eligible(id, a); !ok {
		panic(reason)
	}
	getCase(id).ballot.Commit(a, hash, time.Now().Unix())
	lookupJuror(a).pending++
}

func Reveal(cur realm, id uint64, vote int, reason, salt string) {
	requireNoPayment(cur)
	c := getCase(id)
	c.ballot.Reveal(c.domain, cur.Previous().Address(), vote, reason, salt, time.Now().Unix())
}

func Finalize(cur realm, id uint64) {
	requireNoPayment(cur)
	c := getCase(id)
	if c.finalized {
		return
	}
	now := time.Now().Unix()
	result := c.ballot.Tally(now)
	if !result.Done {
		panic("reveal window open")
	}
	c.finalized = true
	c.finalizedAt = now
	for _, vote := range result.Votes {
		lookupJuror(vote.Juror).pending--
	}
	var slashed int64
	for _, a := range result.NonRevealers {
		record := lookupJuror(a)
		record.pending--
		penalty := record.stake * SlashBps / 10_000
		record.stake -= penalty
		slashed += penalty
	}
	if result.Decisive {
		count := int64(len(result.Majority))
		for i, a := range result.Majority {
			amount := slashed / count
			if int64(i) < slashed%count {
				amount++
			}
			pay(cur, a, amount)
		}
	}
}

func Result(id uint64) (bool, bool, int, []address) {
	c := getCase(id)
	if !c.finalized {
		return false, false, 0, nil
	}
	result := c.ballot.Tally(c.revealEnd)
	return true, result.Decisive, result.Ruling, result.Majority
}

func FinalizedAt(id uint64) int64 { return getCase(id).finalizedAt }

func CommitDomain(id uint64) string { return getCase(id).domain }

func CommitHashFor(id uint64, a address, vote int, reason, salt string) string {
	return jury.CommitHash(CommitDomain(id), a, vote, reason, salt)
}

// Only the origin MsgCall carries this realm's received coins. Cross-realm
// callers can open and finalize cases even if their own message carried funds.
func requireNoPayment(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
}

func pay(cur realm, to address, amount int64) {
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
	}
}
