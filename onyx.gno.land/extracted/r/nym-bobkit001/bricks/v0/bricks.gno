// Package bricks is the Bob demo: BRICK, a test token with a faucet, whose
// page is built entirely with the Bob UI kit. Claim free BRICK once an
// hour, send it to others, and watch the charts move.
//
// BRICK has no value. It exists to show what a realm page can look like.
package bricks

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-bobkit001/action/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Decimals    = 6
	unit        = int64(1_000_000)
	ClaimAmount = 100 * unit
	Cooldown    = time.Hour
	maxActivity = 100
	historyDays = 30
	maxSpenders = 20 // approved spenders kept per holder, so storage stays bounded
)

var (
	Token      *grc20.Token
	ledger     *grc20.PrivateLedger
	userTeller grc20.Teller
	owner      *ownable.Ownable

	// signer is the signing page the realm's buttons open. The owner can
	// move it (from GitHub Pages to its own host, say) without a redeploy.
	signer string

	pkgPath string // this realm's path, set at deploy

	claimers   avl.Tree // address -> Claimer
	approvals  avl.Tree // owner + "/" + spender -> spender, for listing what a holder approved
	byBalance  avl.Tree // balanceKey(balance, address) -> address
	holderKeys avl.Tree // address -> current byBalance key
	daily      avl.Tree // dayKey -> Day
	activity   avl.Tree // seqKey(id) -> Event, at most maxActivity
	eventSeq   int

	totalClaims    int
	totalTransfers int
	transferVolume int64
)

// Claimer is an address's faucet record.
type Claimer struct {
	Last  int64 // unix seconds of the last claim
	Count int
}

// Day holds one day's counts, for the charts.
type Day struct {
	Claims    int
	Transfers int
	Volume    int64
}

// Event is one entry of the activity feed.
type Event struct {
	ID     int
	Kind   string // "claim" or "transfer"
	From   address
	To     address
	Amount int64
	Time   int64
	Height int64
}

func init(cur realm) {
	Token, ledger = grc20.NewToken("Brick", "BRICK", Decimals, 0, cur)
	userTeller = ledger.CallerTeller()
	owner = ownable.NewWithAddress(cur.Previous().Address())
	pkgPath = cur.PkgPath()
	grc20reg.Register(cross(cur), Token, "")
}

// Claim gives the caller 100 BRICK, once an hour per address. Only a user
// can claim, not another realm, so the faucet cannot be drained by a loop.
func Claim(cur realm) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("bricks: only a user can claim")
	}
	addr := caller.Address()
	now := time.Now().Unix()
	if next := NextClaim(addr); now < next {
		panic("bricks: claim again in " + waitText(next-now))
	}
	checkErr(ledger.Mint(addr, ClaimAmount))
	claimers.Set(addr.String(), Claimer{Last: now, Count: ClaimsOf(addr) + 1})
	totalClaims++
	reindex(addr)
	updateDay(now, func(d *Day) { d.Claims++ })
	record("claim", "", addr, ClaimAmount, now)
}

// Transfer sends amount (in base units, 1 BRICK = 1,000,000) to an address.
func Transfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	checkErr(userTeller.Transfer(0, cur, to, amount))
	afterTransfer(from, to, amount)
}

// Approve lets spender move up to amount of the caller's BRICK.
// An amount of 0 revokes. A holder can keep up to 20 spenders approved.
func Approve(cur realm, spender address, amount int64) {
	o := cur.Previous().Address()
	k := o.String() + "/" + spender.String()
	if amount > 0 && !approvals.Has(k) && len(SpendersOf(o)) >= maxSpenders {
		panic("bricks: too many spenders approved; revoke one first")
	}
	checkErr(userTeller.Approve(0, cur, spender, amount))
	if amount > 0 {
		approvals.Set(k, spender)
	} else {
		approvals.Remove(k)
	}
}

// TransferFrom moves BRICK the owner approved the caller to spend.
func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
	if spender := cur.Previous().Address(); Token.Allowance(from, spender) == 0 {
		approvals.Remove(from.String() + "/" + spender.String())
	}
	afterTransfer(from, to, amount)
}

// SetSigner points the page's sign buttons at another signing page. Owner
// only. An empty URL goes back to Bob's default.
func SetSigner(cur realm, url string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if url != "" && !action.ValidSigner(url) {
		panic("bricks: signer must be an https URL without a query")
	}
	signer = url
}

// Owner is the address that may move the signing page.
func Owner() address { return owner.Owner() }

// TotalSupply is the BRICK in existence, in base units.
func TotalSupply() int64 { return Token.TotalSupply() }

// BalanceOf is an address's BRICK, in base units.
func BalanceOf(addr address) int64 { return Token.BalanceOf(addr) }

// Allowance is what spender may still move of owner's BRICK.
func Allowance(o, spender address) int64 { return Token.Allowance(o, spender) }

// SpendersOf lists the spenders o has approved and not revoked or used up.
func SpendersOf(o address) []address {
	var out []address
	prefix := o.String() + "/"
	approvals.Iterate(prefix, o.String()+"0", func(_ string, v any) bool {
		out = append(out, v.(address))
		return false
	})
	return out
}

// NextClaim is when addr may claim again, in unix seconds (0: now).
func NextClaim(addr address) int64 {
	v := claimers.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(Claimer).Last + int64(Cooldown/time.Second)
}

// ClaimsOf is how many times addr has claimed.
func ClaimsOf(addr address) int {
	v := claimers.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(Claimer).Count
}

// Holders is the number of addresses holding BRICK.
func Holders() int { return byBalance.Size() }

func afterTransfer(from, to address, amount int64) {
	now := time.Now().Unix()
	reindex(from)
	reindex(to)
	totalTransfers++
	transferVolume += amount
	updateDay(now, func(d *Day) {
		d.Transfers++
		d.Volume += amount
	})
	record("transfer", from, to, amount, now)
}

// reindex keeps byBalance ordered by balance: keys sort largest balance
// first, so the holders table pages through the tree without sorting.
func reindex(addr address) {
	k := addr.String()
	if old := holderKeys.Get(k); old != nil {
		byBalance.Remove(old.(string))
		holderKeys.Remove(k)
	}
	bal := Token.BalanceOf(addr)
	if bal <= 0 {
		return
	}
	key := balanceKey(bal, addr)
	byBalance.Set(key, addr)
	holderKeys.Set(k, key)
}

// balanceKey sorts by descending balance, then by address.
func balanceKey(bal int64, addr address) string {
	inv := int64(9_000_000_000_000_000_000) - bal
	return zeroPad(strconv.FormatInt(inv, 10), 19) + ":" + addr.String()
}

// dayOf returns the counts of the day containing unix.
func dayOf(unix int64) Day {
	if v := daily.Get(dayKey(unix)); v != nil {
		return v.(Day)
	}
	return Day{}
}

// updateDay changes one day's counts. Days are stored as values, inside
// the tree's nodes, which keeps each write small.
func updateDay(unix int64, f func(*Day)) {
	d := dayOf(unix)
	f(&d)
	daily.Set(dayKey(unix), d)
	for daily.Size() > historyDays {
		first, _ := daily.GetByIndex(0)
		daily.Remove(first)
	}
}

func dayKey(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}

func record(kind string, from, to address, amount, now int64) {
	eventSeq++
	activity.Set(seqKey(eventSeq), Event{ID: eventSeq, Kind: kind, From: from, To: to, Amount: amount, Time: now, Height: runtime.ChainHeight()})
	if activity.Size() > maxActivity {
		activity.Remove(seqKey(eventSeq - maxActivity))
	}
}

// seqKey orders events by id as strings.
func seqKey(id int) string {
	return zeroPad(strconv.Itoa(id), 12)
}

func zeroPad(s string, n int) string {
	if len(s) >= n {
		return s
	}
	return strings.Repeat("0", n-len(s)) + s
}

// latest returns up to n events, newest first, skipping the first skip.
func latest(skip, n int, keep func(Event) bool) []Event {
	var out []Event
	seen := 0
	activity.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(Event)
		if keep != nil && !keep(e) {
			return false
		}
		if seen >= skip {
			out = append(out, e)
		}
		seen++
		return len(out) >= n
	})
	return out
}

func waitText(sec int64) string {
	m := (sec + 59) / 60
	if m >= 60 {
		return strconv.FormatInt(m/60, 10) + "h " + strconv.FormatInt(m%60, 10) + "m"
	}
	return strconv.FormatInt(m, 10) + "m"
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
