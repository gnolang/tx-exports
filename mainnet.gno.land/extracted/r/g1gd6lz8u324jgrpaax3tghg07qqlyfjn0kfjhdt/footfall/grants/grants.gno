// Package grants pays builder prizes only to realms whose usage Footfall
// backs. It is the reference consumer of footfall.IsEligible: a round sets
// minimums for organic monthly actives and week-1 retention, the admin enters
// realms with the wallet each one is paid to, and a claim pays only if, at
// the moment of the claim, the realm's latest attested snapshot was published
// after the round opened, meets the minimums, carries a wallets root and has
// no dispute from an attestor or proven on-chain.
//
// Footfall decides; this realm holds GNOT and asks. Anyone can send ugnot to
// this realm's package address; the admin then reserves part of it for a
// round with Fund. Each round pays only from its own reserve, and Withdraw
// can only take what no round reserved.
package grants

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	"gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/v5"
)

const (
	EventRoundOpened = "GrantsRoundOpened"
	EventRoundClosed = "GrantsRoundClosed"
	EventEntered     = "GrantsEntered"
	EventPaid        = "GrantsPaid"
	EventWithdrawn   = "GrantsWithdrawn"
	EventFunded      = "GrantsFunded"
)

// Round is one prize program with its own bar and prize.
type Round struct {
	ID                   int
	Name                 string
	MinOrganicMAU        int64
	MinRetentionPermille int64
	Prize                int64 // ugnot paid to each realm that qualifies
	Budget               int64 // ugnot reserved for this round and not paid yet
	OpenedAt             int64 // block height; only snapshots published after it count
	Open                 bool
	Entries              avl.Tree // "network:path" -> *Entry
}

// Entry is a realm entered in a round and the wallet its prize goes to.
type Entry struct {
	Network  string
	Path     string
	Payout   address
	Paid     bool
	PaidAt   int64  // block height of the payment
	PaidWith string // what Footfall said when it paid
}

var (
	rounds   avl.Tree // zero-padded id -> *Round
	nextID   = 1
	reserved int64 // sum of every round's Budget
	admin    = ownable.NewWithAddress(footfall.Admin)
)

func roundKey(id int) string {
	s := strconv.Itoa(id)
	if len(s) < 6 {
		s = strings.Repeat("0", 6-len(s)) + s
	}
	return s
}

func mustRound(id int) *Round {
	v := rounds.Get(roundKey(id))
	if v == nil {
		panic("no round " + strconv.Itoa(id))
	}
	return v.(*Round)
}

func safeText(s string) bool {
	return !strings.ContainsAny(s, "|<>`[]()*\\\n\r")
}

// OpenRound starts a round and returns its id. A minimum of 0 skips that
// check. Admin only.
func OpenRound(cur realm, name string, minOrganicMAU, minRetentionPermille, prize int64) int {
	admin.AssertOwnedBy(cur.Previous().Address())
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 80 || !safeText(name) {
		panic("name must be 1 to 80 characters, no markdown")
	}
	if minOrganicMAU < 0 || minRetentionPermille < 0 || minRetentionPermille > 1000 {
		panic("minimums are a count and a permille, 0 to 1000")
	}
	if prize <= 0 {
		panic("prize must be positive")
	}
	id := nextID
	nextID++
	rounds.Set(roundKey(id), &Round{
		ID: id, Name: name, MinOrganicMAU: minOrganicMAU,
		MinRetentionPermille: minRetentionPermille, Prize: prize, Open: true,
		OpenedAt: runtime.ChainHeight(),
	})
	chain.Emit(EventRoundOpened, "round", strconv.Itoa(id), "prize", strconv.FormatInt(prize, 10))
	return id
}

// Fund reserves amount ugnot of this realm's free balance for a round.
// Admin only. Send the GNOT to this realm's package address first.
func Fund(cur realm, id int, amount int64) {
	admin.AssertOwnedBy(cur.Previous().Address())
	r := mustRound(id)
	if !r.Open {
		panic("round is closed")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > free(cur) {
		panic("not enough unreserved GNOT in the grants realm: send ugnot to its address first")
	}
	r.Budget += amount
	reserved += amount
	chain.Emit(EventFunded, "round", strconv.Itoa(id), "ugnot", strconv.FormatInt(amount, 10))
}

// free is the realm's ugnot balance that no round has reserved.
func free(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoins(cur.Address()).AmountOf("ugnot") - reserved
}

// CloseRound stops claims in a round and releases what is left of its
// reserve. Admin only.
func CloseRound(cur realm, id int) {
	admin.AssertOwnedBy(cur.Previous().Address())
	r := mustRound(id)
	r.Open = false
	reserved -= r.Budget
	r.Budget = 0
	chain.Emit(EventRoundClosed, "round", strconv.Itoa(id))
}

// fresh tells whether a snapshot measures usage after a round opened. On this
// chain the snapshot's own range must end after the opening block; heights of
// another network cannot be compared, so there it must have been published
// after the round opened.
func fresh(s footfall.Snapshot, network string, openedAt int64) bool {
	if network == footfall.HomeNetwork {
		return s.ToHeight > openedAt
	}
	return s.AttestedAt > openedAt
}

// TransferAdmin hands the grants admin role to another address. Admin only.
func TransferAdmin(cur realm, newAdmin address) {
	if err := admin.TransferOwnership(0, cur, newAdmin); err != nil {
		panic(err)
	}
}

// Enter adds a realm to a round with the wallet its prize goes to. The realm
// must be registered on Footfall. Admin only.
func Enter(cur realm, id int, network, path string, payout address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	r := mustRound(id)
	if !r.Open {
		panic("round is closed")
	}
	if !footfall.IsRegistered(network, path) {
		panic("not registered on Footfall: " + network + ":" + path)
	}
	if !payout.IsValid() {
		panic("invalid payout address")
	}
	k := network + ":" + path
	if r.Entries.Has(k) {
		panic("already entered: " + k)
	}
	r.Entries.Set(k, &Entry{Network: network, Path: path, Payout: payout})
	chain.Emit(EventEntered, "round", strconv.Itoa(id), "key", k, "payout", payout.String())
}

// Check reports whether a realm in a round would be paid right now, and why.
func Check(id int, network, path string) (bool, string) {
	r := mustRound(id)
	v := r.Entries.Get(network + ":" + path)
	if v == nil {
		return false, "not entered in this round"
	}
	if v.(*Entry).Paid {
		return false, "already paid"
	}
	if !r.Open {
		return false, "round is closed"
	}
	if s, ok := footfall.LatestAttested(network, path); ok && !fresh(s, network, r.OpenedAt) {
		return false, "the latest attested snapshot is older than this round, which opened at block " +
			strconv.FormatInt(r.OpenedAt, 10) + ": wait for a new measurement"
	}
	return footfall.IsEligible(network, path, r.MinOrganicMAU, r.MinRetentionPermille)
}

// Claim pays a realm's prize to its payout wallet. Only the payout wallet,
// or the realm itself calling from its own code, can claim. When the realm
// does not qualify the claim aborts with Footfall's reason, so a disputed or
// unmeasured realm is not paid until the dispute is settled.
func Claim(cur realm, id int, network, path string) {
	r := mustRound(id)
	k := network + ":" + path
	v := r.Entries.Get(k)
	if v == nil {
		panic("not entered in this round")
	}
	e := v.(*Entry)
	prev := cur.Previous()
	if prev.Address() != e.Payout && !(prev.PkgPath() != "" && prev.PkgPath() == path) {
		panic("only the payout wallet or the realm itself can claim")
	}
	ok, why := Check(id, network, path)
	if !ok {
		panic("not eligible: " + why)
	}
	if r.Budget < r.Prize {
		panic("this round's reserve is used up: the admin funds it with Fund")
	}
	e.Paid = true
	e.PaidAt = runtime.ChainHeight()
	e.PaidWith = why
	r.Budget -= r.Prize
	reserved -= r.Prize
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), e.Payout, chain.Coins{{"ugnot", r.Prize}})
	chain.Emit(EventPaid, "round", strconv.Itoa(id), "key", k, "to", e.Payout.String(),
		"ugnot", strconv.FormatInt(r.Prize, 10))
}

// Withdraw sends GNOT that no round reserved back to the admin. Prize money
// promised to an open round stays put. Admin only.
func Withdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	admin.AssertOwnedBy(caller)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > free(cur) {
		panic("that would take GNOT reserved for a round")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), caller, chain.Coins{{"ugnot", amount}})
	chain.Emit(EventWithdrawn, "ugnot", strconv.FormatInt(amount, 10))
}

// Render lists the rounds, or a round's entries at "round/<id>".
func Render(path string) string {
	var b strings.Builder
	if strings.HasPrefix(path, "round/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "round/"))
		if err != nil {
			return "No such round."
		}
		v := rounds.Get(roundKey(id))
		if v == nil {
			return "No such round."
		}
		renderRound(&b, v.(*Round))
		return b.String()
	}
	b.WriteString("# Footfall grants\n\n")
	b.WriteString("Builder prizes paid only to realms whose usage Footfall backs: an attestor measured them after the round opened, ")
	b.WriteString("organic users clear the bar, the counted wallets are committed on-chain, and no attestor or on-chain proof disputes the numbers. ")
	b.WriteString("Each round pays only from its own reserve.\n\n")
	if rounds.Size() == 0 {
		b.WriteString("No rounds yet.\n")
		return b.String()
	}
	b.WriteString("| Round | Name | Min organic monthly active | Min week-1 retention | Prize (ugnot) | Reserve left (ugnot) | Open |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	rounds.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Round)
		id := strconv.Itoa(r.ID)
		b.WriteString("| [" + id + "](:round/" + id + ") | " + r.Name + " | " +
			strconv.FormatInt(r.MinOrganicMAU, 10) + " | " + strconv.FormatInt(r.MinRetentionPermille, 10) +
			" permille | " + strconv.FormatInt(r.Prize, 10) + " | " + strconv.FormatInt(r.Budget, 10) + " | " + strconv.FormatBool(r.Open) + " |\n")
		return false
	})
	return b.String()
}

func renderRound(b *strings.Builder, r *Round) {
	b.WriteString("# Round " + strconv.Itoa(r.ID) + ": " + r.Name + "\n\n")
	if r.Entries.Size() == 0 {
		b.WriteString("No realms entered yet.\n")
		return
	}
	b.WriteString("| Realm | Network | Paid | Footfall says now |\n|---|---|---|---|\n")
	r.Entries.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		paid := "no"
		if e.Paid {
			paid = "at block " + strconv.FormatInt(e.PaidAt, 10)
		}
		var why string
		if e.Paid {
			_, why = footfall.IsEligible(e.Network, e.Path, r.MinOrganicMAU, r.MinRetentionPermille)
		} else {
			_, why = Check(r.ID, e.Network, e.Path)
		}
		b.WriteString("| `" + e.Path + "` | " + e.Network + " | " + paid + " | " + why + " |\n")
		return false
	})
}
