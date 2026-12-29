// Realm dice is a dice game that runs by itself. A player bets, a public random number decides, and the contract
// pays. Nobody runs a program for it, and nobody has a secret. It can be sold as a whole. TEST TOKENS ONLY.
//
// This is the fifth version. In the fourth, a program of the house had to answer every bet, and its owner knew
// the numbers. Here the owner owns a bankroll and nothing else.
//
// # A bet
//
// The player picks a target from 2 to 95 and stakes coins. The roll is 0 to 99, and the player wins if it is below the target:
//
//	a win pays  stake * 100/target * back        back is 98% if the owner has not changed it, see [Payout]
//
// # Where a roll comes from
//
// Independent organisations together publish a random number every three seconds, with a signature that proves it: the
// network "evmnet" of drand. [Bet] writes down which of these draws will decide: the first one that is published more
// than [Wait] seconds after the clock of the chain. So nobody can know it when the bet is recorded, and nobody can change
// which one counts. Once it is published,
//
//	value = sha256(signature of the draw)
//	roll  = the first unbiased number below 100 from value and "cosmicbull/dice|" path "|" number of the bet
//
// See the package cards for the second step.
//
// # Settling
//
// [Settle] takes the signature, which anybody can read from drand, checks it, and settles every bet that waits
// for that draw. Anybody may call it. The coins always go to the player. [Bet] can bring a signature as well, and settles with it before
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
// because a bet needs a number not older than an hour.
//
// IT TRUSTS THE CLOCK OF THE CHAIN to be less than [Wait] seconds late. The clock of a block is that of the block before it. So in the first block
// after the whole chain has stood still, as it does for an upgrade, whoever gets a bet in may know the roll. No contract can notice that
// at once. So each such block takes on no more than one bet may cost, 1/40 of the bankroll, and settles nothing that it has recorded itself: that is
// what it can cost the house. The owner can call [Close] before an upgrade that has been announced, and [Open] after it.
//
// SETTLE A WIN WITHIN 30 DAYS. Afterwards anybody can end it for the house.
package dice

import (
	"chain"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/cards"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	// A roll is 0 to 99. A bet wins if the roll is below its target.
	Sides     = 100
	MinTarget = int64(2)
	MaxTarget = int64(95)

	// MostStake bounds a bet, so that no payout can overflow.
	MostStake = int64(1_000_000_000_000)

	keepLast = 20
)

type bet struct {
	id     int64
	player address
	round  int64 // the draw that decides
	stake  int64
	target int64
	aside  int64 // what it brings if it wins
	roll   int64 // -1 until it is settled, and if it never was
	payout int64
	how    string // "" while it waits, then "settled" or "expired"
}

var last string // the last rolls in two digits each, newest first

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

// Bet stakes the attached coins on a roll below target and returns the bet's number. leastBack is what the odds gave back when
// the player looked: if they are worse now, the bet is refused.
//
// round and signature are a public random number: 0 and "" for none. If there are bets that wait for it, they are settled first. One
// is needed if the contract has seen none of the last hour. The bet's own number is published about [Wait] seconds later.
func Bet(cur realm, target, leastBack, round int64, signature string) int64 {
	player, stake := coinio.Receive(0, cur, Denom)
	if signature != "" || round != 0 {
		resolve(0, cur, round, prove(round, signature))
	}
	assertFresh()
	if !open {
		panic(shut)
	}
	if back < leastBack {
		panic("the odds give back " + itoa(back) + " of 10000 now; look at them again")
	}
	if stake < minBet || stake > MostStake {
		panic("a bet is " + itoa(minBet) + ".." + itoa(MostStake) + Denom)
	}
	best := Payout(target, stake, back)
	if most := room(Held() - stake); best-stake > most {
		panic("one more bet may win at most " + itoa(positive(most)) + Denom + " now")
	}
	take(best-stake, Held()-stake)
	b := &bet{id: nextID, player: player, round: nextRound(), stake: stake, target: target, aside: best, roll: -1}
	nextID++
	reserved += best
	theirs += stake
	b.save(free(), isWaits)
	deeds.Report(cross(cur), reserved)
	chain.Emit("BetPlaced", "bet", itoa(b.id), "player", player.String(), "stake", itoa(stake), "target", itoa(target), "round", itoa(b.round))
	return b.id
}

// Payout returns what a bet of stake on a roll below target pays if it wins, stake included. back is what the odds give
// back on average, in basis points: 9800 is 98%. Fractions are cut off, for the house.
func Payout(target, stake, back int64) int64 {
	if target < MinTarget || target > MaxTarget {
		panic("the target must be " + itoa(MinTarget) + ".." + itoa(MaxTarget))
	}
	return stake * (Sides * bps / target * back / bps) / bps
}

// Settle settles every bet that waits for a draw and returns how many those were. Anybody may call it. If somebody else was faster it
// changes nothing, and is no error.
func Settle(cur realm, round int64, signature string) int {
	return resolve(0, cur, round, prove(round, signature))
}

// resolve pays the bets that wait for a draw whose value is known.
func resolve(_ int, rlm realm, round int64, value [32]byte) int {
	assertCurrent(0, rlm)
	due := waitingFor(round)
	won := []*bet{}
	for _, i := range due {
		b := load(i)
		b.roll = Roll(value, b.id)
		if b.roll < b.target {
			b.payout = b.aside
			won = append(won, b)
		}
		if last = pad(b.roll)[17:] + last; len(last) > 2*keepLast {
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

// Roll returns the roll of a bet from the value of its draw.
func Roll(value [32]byte, id int64) int64 {
	return int64(cards.NewRandom(value, "cosmicbull/dice|"+path+"|"+itoa(id)).Below(Sides))
}

// Expire ends a bet that nobody has settled within 30 days of its draw, for the house. Its player could have done it, and so could
// anybody else. Without an end, the coins of a bet whose number never comes would be locked forever. Anybody may call it.
func Expire(cur realm, id int64) {
	i := find(id)
	b := load(i)
	if now() < timeOf(b.round)+Expiry {
		panic("this bet can still be settled")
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
	chain.Emit("Rolled", "bet", itoa(b.id), "player", b.player.String(), "roll", itoa(b.roll), "target", itoa(b.target),
		"round", itoa(b.round), "stake", itoa(b.stake), "payout", itoa(b.payout), "how", how)
}

func least() int64 { return minBet }

func (b *bet) save(i int, state string) {
	order := b.round
	if state == isOver {
		order = results
	}
	write(i, state, order, b.id, strings.Join([]string{
		b.player.String(), itoa(b.round), itoa(b.stake), itoa(b.target), itoa(b.aside), itoa(b.roll), itoa(b.payout), b.how,
	}, "|"))
}

func load(i int) *bet {
	f := strings.Split(places[i].v, "|")
	return &bet{id: idAt(i), player: address(f[0]), round: num(f[1]), stake: num(f[2]), target: num(f[3]), aside: num(f[4]), roll: num(f[5]), payout: num(f[6]), how: f[7]}
}

// JSON returns the table's state as a JSON object, for clients. closed says why a bet would be refused now; room is what one
// more bet may win. back is what the odds give back, in basis points. last has the last rolls, two digits each, newest first. proven is when the
// newest number that the contract has seen was published, and time is the chain's clock.
func JSON() string {
	return "{" + common() + `,"back":` + itoa(back) + `,"last":"` + last + `"}`
}

// BetsJSON returns the bets on the table and the latest that are over, as a JSON list. how is "" while a bet waits for its round;
// roll is -1 until it is settled.
func BetsJSON() string {
	out := []string{}
	for i, p := range places {
		if p.v == "" {
			continue
		}
		b := load(i)
		out = append(out, `{"id":`+itoa(b.id)+`,"player":"`+b.player.String()+`","round":`+itoa(b.round)+`,"stake":`+itoa(b.stake)+
			`,"target":`+itoa(b.target)+`,"aside":`+itoa(b.aside)+`,"roll":`+itoa(b.roll)+`,"payout":`+itoa(b.payout)+`,"how":"`+b.how+`"}`)
	}
	return "[" + strings.Join(out, ",") + "]"
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	return "# dice\n\n**Test tokens only.** Bet that a roll from 0 to 99 is below your target. " + commonText() + "- the odds give back " + itoa(back) + " of 10000\n"
}
