// Realm roulette is a European roulette table that runs by itself. A player lays chips, a public random number decides where
// the ball lands, and the contract pays. Nobody runs a program for it, and nobody has a secret. It can be sold as a whole. TEST TOKENS ONLY.
//
// This is the fourth version. In the third, a program of the house had to answer every spin, and its owner knew
// the numbers. Here the owner owns a bankroll and nothing else.
//
// # A spin
//
// The wheel has the numbers 0 to 36. A spin lays chips on any of 157 places, written as "place:chips" with a comma between, see the
// package roulette. A place that covers n numbers pays 36/n times its chips, those included. So the house keeps 1/37 on every place alike.
//
// # Where the ball lands
//
// Independent organisations together publish a random number every three seconds, with a signature that proves it: the
// network "evmnet" of drand. [Spin] writes down which of these draws will decide: the first one that is published more
// than [Wait] seconds after the clock of the chain. So nobody can know it when the spin is recorded, and nobody can change
// which one counts. Once it is published,
//
//	value  = sha256(signature of the draw)
//	pocket = the first unbiased number below 37 from value and "cosmicbull/roulette|" path "|" number of the spin
//
// See the package cards for the second step.
//
// # Settling
//
// [Settle] takes the signature, which anybody can read from drand, checks it, and settles every spin that waits
// for that draw. Anybody may call it. The coins always go to the player. [Spin] can bring a signature as well, and settles with it before
// it places the new bet. So whoever goes on playing settles their last bet with the next one, and a player who has lost and gone leaves nothing
// behind that the next player cannot settle.
//
// # Money
//
//	NetTreasury = Held - Reserved
//
// Reserved is what the bets on the table bring if they all win. The owner can withdraw only the rest. It is reported to deeds, so a
// marketplace can see it.
//
// # A sale
//
// Ownership lives in r/deeds. While the deed is consigned to a marketplace the game goes on as usual, and nothing can be
// withdrawn and no term changed. NetTreasury moves with the game, so a buyer should name the least they accept: the marketplace nile/v2
// refuses the purchase below it. The seller knows nothing that others do not. When the deed passes on the game goes on, for the new owner, with the terms and
// the floor that it had, and closed if it was closed.
//
// # Limits to know
//
// THE GAME TRUSTS DRAND. If enough of its organisations worked together they could know the numbers early and win. If
// it stopped for good, bets of the last hour could not be settled, and after 30 days they would be lost: see [Expire]. Later ones are refused,
// because a spin needs a number not older than an hour.
//
// IT TRUSTS THE CLOCK OF THE CHAIN to be less than [Wait] seconds late. The clock of a block is that of the block before it. So in the first block
// after the whole chain has stood still, as it does for an upgrade, whoever gets a spin in may know the number. No contract can notice that
// at once. So each such block takes on no more than one spin may cost, 1/25 of the bankroll, and settles nothing that it has recorded itself: that is
// what it can cost the house. The owner can call [Close] before an upgrade that has been announced, and [Open] after it.
//
// SETTLE A WIN WITHIN 30 DAYS. Afterwards anybody can end it for the house.
package roulette

import (
	"chain"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	rules "gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/roulette"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// Chip is the smallest chip in ugnot. Layouts count chips.
	Chip = int64(10_000)

	keepLast = 20
)

type bet struct {
	id     int64
	player address
	round  int64 // the draw that decides
	stake  int64
	bets   string
	aside  int64 // the most it can bring, or its stake if that is more
	pocket int64 // -1 until it is settled, and if it never was
	payout int64
	how    string // "" while it waits, then "settled" or "expired"
}

var last string // the last numbers in two digits each, newest first

func init(cur realm) {
	path = cur.PkgPath()
	self = cur.Address()
	initPlaces()
	owner := unsafe.OriginCaller()
	if owner == "" {
		// Only under `gno test`: on chain a deployment always has a creator.
		owner = chain.PackageAddress(path + "#unowned")
	}
	deeds.Register(cross(cur), owner)
}

// Spin lays the attached coins as bets and returns the spin's number.
//
// round and signature are a public random number: 0 and "" for none. If there are spins that wait for it, they are settled first. One
// is needed if the contract has seen none of the last hour. The spin's own number is published about [Wait] seconds later.
func Spin(cur realm, bets string, round int64, signature string) int64 {
	player, stake := coinio.Receive(0, cur, Denom)
	if signature != "" || round != 0 {
		resolve(0, cur, round, prove(round, signature))
	}
	assertFresh()
	if !open {
		panic(shut)
	}
	if stake < minBet || stake%Chip != 0 {
		panic("a spin is at least " + itoa(minBet) + Denom + ", in chips of " + itoa(Chip))
	}
	best := rules.Best(rules.Parse(bets, stake/Chip)) * Chip
	if most := room(Held() - stake); best-stake > most {
		panic("one more spin may win at most " + itoa(positive(most)) + Denom + " now")
	}
	take(best-stake, Held()-stake)
	if stake > best { // it covers almost every number and cannot win
		best = stake
	}
	b := &bet{id: nextID, player: player, round: nextRound(), stake: stake, bets: bets, aside: best, pocket: -1}
	nextID++
	reserved += best
	theirs += stake
	b.save(free(), isWaits)
	deeds.Report(cross(cur), reserved)
	chain.Emit("Spun", "spin", itoa(b.id), "player", player.String(), "stake", itoa(stake), "bets", bets, "round", itoa(b.round))
	return b.id
}

// Settle settles every spin that waits for a draw and returns how many those were. Anybody may call it. If somebody else was faster it
// changes nothing, and is no error.
func Settle(cur realm, round int64, signature string) int {
	return resolve(0, cur, round, prove(round, signature))
}

// resolve pays the spins that wait for a draw whose value is known.
func resolve(_ int, rlm realm, round int64, value [32]byte) int {
	assertCurrent(0, rlm)
	due := waitingFor(round)
	won := []*bet{}
	for _, i := range due {
		b := load(i)
		b.pocket = Pocket(value, b.id)
		if b.payout = rules.Payout(rules.Parse(b.bets, b.stake/Chip), int(b.pocket)) * Chip; b.payout > 0 {
			won = append(won, b)
		}
		if last = pad(b.pocket)[17:] + last; len(last) > 2*keepLast {
			last = last[:2*keepLast]
		}
		b.finish(i, "settled")
	}
	if len(due) > 0 {
		deeds.Report(cross(rlm), reserved)
	}
	for _, b := range won {
		coinio.Payout(0, rlm, b.player, Denom, b.payout)
	}
	return len(due)
}

// Pocket returns where the ball lands from the value of the spin's draw.
func Pocket(value [32]byte, id int64) int64 {
	return int64(cards.NewRandom(value, "cosmicbull/roulette|"+path+"|"+itoa(id)).Below(rules.Pockets))
}

// Expire ends a bet that nobody has settled within 30 days of its draw, for the house. Its player could have done it, and so could
// anybody else. Without an end, the coins of a bet whose number never comes would be locked forever. Anybody may call it.
func Expire(cur realm, id int64) {
	i := find(id)
	b := load(i)
	if now() < timeOf(b.round)+Expiry {
		panic("this spin can still be settled")
	}
	b.finish(i, "expired")
	deeds.Report(cross(cur), reserved)
}

// finish takes a bet off the table and the books.
func (b *bet) finish(i int, how string) {
	b.how = how
	reserved -= b.aside
	theirs -= b.stake
	staked += b.stake
	paid += b.payout
	results++
	b.save(i, isOver)
	chain.Emit("Landed", "spin", itoa(b.id), "player", b.player.String(), "pocket", itoa(b.pocket), "bets", b.bets,
		"round", itoa(b.round), "stake", itoa(b.stake), "payout", itoa(b.payout), "how", how)
}

func least() int64 { return minBet }

func (b *bet) save(i int, state string) {
	order := b.round
	if state == isOver {
		order = results
	}
	write(i, state, order, b.id, strings.Join([]string{
		b.player.String(), itoa(b.round), itoa(b.stake), b.bets, itoa(b.aside), itoa(b.pocket), itoa(b.payout), b.how,
	}, "|"))
}

func load(i int) *bet {
	f := strings.Split(places[i].v, "|")
	return &bet{id: idAt(i), player: address(f[0]), round: num(f[1]), stake: num(f[2]), bets: f[3], aside: num(f[4]), pocket: num(f[5]), payout: num(f[6]), how: f[7]}
}

// JSON returns the table's state as a JSON object, for clients. closed says why a bet would be refused now; room is what one
// more bet may win. last has the last numbers, two digits each, newest first. proven is when the
// newest number that the contract has seen was published, and time is the chain's clock.
func JSON() string {
	return "{" + common() + `,"chip":` + itoa(Chip) + `,"last":"` + last + `"}`
}

// SpinsJSON returns the spins on the table and the latest that are over, as a JSON list. how is "" while a bet waits for its round;
// pocket is -1 until it is settled.
func SpinsJSON() string {
	out := []string{}
	for i, p := range places {
		if p.v == "" {
			continue
		}
		b := load(i)
		out = append(out, `{"id":`+itoa(b.id)+`,"player":"`+b.player.String()+`","round":`+itoa(b.round)+`,"stake":`+itoa(b.stake)+
			`,"bets":"`+b.bets+`","aside":`+itoa(b.aside)+`,"pocket":`+itoa(b.pocket)+`,"payout":`+itoa(b.payout)+`,"how":"`+b.how+`"}`)
	}
	return "[" + strings.Join(out, ",") + "]"
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	return "# roulette\n\n**Test tokens only.** European, with a single zero. " + commonText()
}
