// Package tavernboard is the Tavern Quest Board realm: an on-chain
// bounty board on Gno.land.
//
// Anyone can post a quest with a GNOT reward, escrowed in the realm.
// Anyone except the poster can claim an open quest. When the work is
// done, the poster confirms completion and the realm pays the reward
// to the claimer. A poster can cancel an unclaimed quest for a full
// refund. All rules live in the pure package
// gno.land/p/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard and
// are unit-tested there; this file only owns coins, callers and views.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"

	questboard "gno.land/p/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard"
)

const pkgPath = "gno.land/r/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard"

// ugnotDenom is the only coin the realm accepts (1 GNOT = 1_000_000 ugnot).
const ugnotDenom = "ugnot"

var board *questboard.Board

func init(cur realm) {
	if cur.Address() != chain.PackageAddress(pkgPath) {
		panic("tavernboard: deployed at a path other than " + pkgPath)
	}
	board = questboard.NewBoard()
}

// Address returns the realm's own address: the escrow holder.
func Address() address {
	return chain.PackageAddress(pkgPath)
}

// RealmBalance returns the ugnot currently held in escrow.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(Address(), ugnotDenom)
}

// payer returns the direct caller of this realm call. The guard is
// cur.Previous().IsUserCall(): only a pure EOA calling via `maketx
// call` passes. IsUser() would also accept user-run ephemeral realms
// (maketx run), which can consume the origin-send envelope before
// calling here and bypass the payment check (see effective-gno.md,
// "Verifying inbound Coin payments"). Paired with sentUgnot below.
func payer(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("tavernboard: must be called directly by a user (maketx call)")
	}
	return prev.Address()
}

// sentUgnot returns the ugnot carried by the call. Any other coin is refused.
// Only valid paired with the IsUserCall guard in payer(): for a direct
// EOA call the -send coins are guaranteed to have landed at this realm.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != ugnotDenom {
			panic("tavernboard: only ugnot is accepted")
		}
	}
	return sent.AmountOf(ugnotDenom)
}

// assertNoSend refuses coins on calls that take none: they would sit
// in the escrow with no quest to pay them out.
func assertNoSend() {
	if sentUgnot() != 0 {
		panic("tavernboard: this call takes no coins")
	}
}

// pay sends ugnot from the realm escrow to an address.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(ugnotDenom, amount)})
}

// PostQuest posts a quest. Send the reward with the call:
//
//	gnokey maketx call -pkgpath <realm> -func PostQuest \
//	  -args "Fetch moonwater" "Bring 3 vials from the Moonwell" \
//	  --send 2000000ugnot -gas-fee 3000ugnot -gas-wanted 5000000 \
//	  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
//
// Returns the new quest id (1-based). Reward must be 1-1,000,000 GNOT.
func PostQuest(cur realm, title, description string) int64 {
	who := payer(cur)
	reward := sentUgnot()
	id, err := board.Post(who, title, description, reward, time.Now().Unix())
	if err != nil {
		panic(err)
	}
	return id
}

// ClaimQuest claims an open quest so you can work on it.
// The poster cannot claim their own quest.
func ClaimQuest(cur realm, id int64) {
	who := payer(cur)
	assertNoSend()
	if err := board.Claim(who, id); err != nil {
		panic(err)
	}
}

// UnclaimQuest releases a quest you claimed back to open.
func UnclaimQuest(cur realm, id int64) {
	who := payer(cur)
	assertNoSend()
	if err := board.Unclaim(who, id); err != nil {
		panic(err)
	}
}

// CompleteQuest confirms the work is done and pays the escrowed
// reward to the claimer. Only the poster can confirm.
func CompleteQuest(cur realm, id int64) {
	who := payer(cur)
	assertNoSend()
	claimer, reward, err := board.Complete(who, id, time.Now().Unix())
	if err != nil {
		panic(err)
	}
	pay(cur, claimer, reward)
}

// CancelQuest cancels an open quest and refunds the full reward.
// Only the poster can cancel, and only while nobody has claimed it.
func CancelQuest(cur realm, id int64) {
	who := payer(cur)
	assertNoSend()
	refund, err := board.Cancel(who, id)
	if err != nil {
		panic(err)
	}
	pay(cur, who, refund)
}

// Counts is the board totals, for queries and Render.
type Counts struct {
	Total     int64
	Open      int64
	Claimed   int64
	Done      int64
	Cancelled int64
}

// Stats is one address' track record, for queries.
type Stats struct {
	Completed int64
	// Earned is total ugnot earned from completed quests.
	Earned int64
}

// GetQuest returns one quest by id (1-based).
func GetQuest(id int64) questboard.Quest {
	q, err := board.Get(id)
	if err != nil {
		panic(err)
	}
	return q
}

// ListQuests returns all quests, oldest first.
func ListQuests() []questboard.Quest {
	return board.List()
}

// OpenQuests returns quests waiting for a claimer.
func OpenQuests() []questboard.Quest {
	return board.Open()
}

// Leaderboard returns quest-completers ranked by completed quests,
// then earned reward.
func Leaderboard() []questboard.Scorer {
	return board.Leaderboard()
}

// BoardCounts returns the board totals.
func BoardCounts() Counts {
	total, open, claimed, done, cancelled := board.Counts()
	return Counts{
		Total:     total,
		Open:      open,
		Claimed:   claimed,
		Done:      done,
		Cancelled: cancelled,
	}
}

// MyStats returns the track record of an address.
func MyStats(addr address) Stats {
	completed, earned := board.Stats(addr)
	return Stats{Completed: completed, Earned: earned}
}
