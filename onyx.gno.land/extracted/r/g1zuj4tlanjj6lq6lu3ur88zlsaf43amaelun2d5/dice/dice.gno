// Package dice is the Pigfox Dice demo on the Gno testnet: roll-under on a d100 and the
// classic 1-6 die, with play credits that have no value. No real money, no prizes, not a
// gambling service.
//
// NOT PROVABLY FAIR. Gno gives a realm no verifiable randomness (no VRF, no block hash), so
// each roll hashes the previous roll's state with the block height, block time, caller and a
// counter. Validators, and anyone who can simulate the next block, can predict or influence it.
// The Sepolia version uses Chainlink VRF and is provably fair; this one is a demo of the game
// logic, wagering and limits on Gno.
package dice

import (
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"strings"
	"time"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

const (
	bps          = 10000
	edgeBps      = 100    // 1% house edge, 99% RTP
	startCredits = 100000 // 1,000.00 play credits, in hundredths
	minBet       = 10     // 0.10
	maxBet       = 10000  // 100.00
	maxPayout    = 200000 // 2,000.00
	lossLimit    = 30000  // 300.00 play credits lost per 24h window
	window       = 24 * 60 * 60
	ledgerSize   = 50
	maxExclusion = 365
)

type player struct {
	balance       int64
	windowStart   int64
	windowLoss    int64
	excludedUntil int64
	bets          int
}

type bet struct {
	id      int
	player  address
	game    string
	target  int64
	roll    int64
	won     bool
	stake   int64
	payout  int64
	balance int64
	height  int64
}

var (
	players  avl.Tree // address -> *player
	ledger   []bet
	state    [32]byte // hash chain of every roll
	counter  int
	bankroll int64 = 100000000 // 1,000,000.00 play credits
	wagered  int64
	paid     int64
	wins     int
)

func getPlayer(addr address) *player {
	if v := players.Get(addr.String()); v != nil {
		return v.(*player)
	}
	p := &player{balance: startCredits}
	players.Set(addr.String(), p)
	return p
}

// nextRandom advances the hash chain. Predictable by validators: not provably fair.
func nextRandom(caller address) uint64 {
	counter++
	buf := make([]byte, 0, 96)
	buf = append(buf, state[:]...)
	buf = binary.BigEndian.AppendUint64(buf, uint64(runtime.ChainHeight()))
	buf = binary.BigEndian.AppendUint64(buf, uint64(time.Now().UnixNano()))
	buf = binary.BigEndian.AppendUint64(buf, uint64(counter))
	buf = append(buf, []byte(caller.String())...)
	state = sha256.Sum256(buf)
	return binary.BigEndian.Uint64(state[:8])
}

// payoutFor returns what a win pays (stake included). game "under": target 2-98, roll 0-99,
// win when roll < target. game "die": target 1-6, win on a match.
func payoutFor(game string, target, stake int64) int64 {
	switch game {
	case "under":
		if target < 2 || target > 98 {
			panic("roll-under target must be 2-98")
		}
		return stake * (bps - edgeBps) / (target * 100)
	case "die":
		if target < 1 || target > 6 {
			panic("die target must be 1-6")
		}
		return stake * 6 * (bps - edgeBps) / bps
	}
	panic("game must be under or die")
}

// Roll places one bet of `stake` hundredths of a play credit and settles it at once.
func Roll(cur realm, game string, target int64, stake int64) string {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	p := getPlayer(caller)
	if now < p.excludedUntil {
		panic("self-excluded until " + time.Unix(p.excludedUntil, 0).UTC().Format(time.RFC3339))
	}
	if now-p.windowStart >= window {
		p.windowStart, p.windowLoss = now, 0
	}
	if stake < minBet || stake > maxBet {
		panic("stake must be 0.10-100.00 credits (10-10000)")
	}
	if stake > p.balance {
		panic("not enough play credits")
	}
	if p.windowLoss+stake > lossLimit {
		panic("24h loss limit of 300.00 credits reached")
	}
	payout := payoutFor(game, target, stake)
	if payout > maxPayout {
		panic("payout above the 2,000.00 max payout")
	}
	if payout-stake > bankroll {
		panic("bankroll cannot cover this payout")
	}

	r := nextRandom(caller)
	var roll int64
	won := false
	if game == "die" {
		roll = int64(r%6) + 1
		won = roll == target
	} else {
		roll = int64(r % 100)
		won = roll < target
	}
	got := int64(0)
	if won {
		got = payout
		wins++
	}
	p.balance += got - stake
	p.windowLoss += stake - got
	p.bets++
	bankroll += stake - got
	wagered += stake
	paid += got

	b := bet{id: len(ledger) + 1, player: caller, game: game, target: target, roll: roll, won: won,
		stake: stake, payout: got, balance: p.balance, height: runtime.ChainHeight()}
	if len(ledger) >= ledgerSize {
		b.id = ledger[len(ledger)-1].id + 1
		ledger = append(ledger[1:], b)
	} else {
		ledger = append(ledger, b)
	}
	result := "lose"
	if won {
		result = "win"
	}
	return result + " roll=" + strconv.FormatInt(roll, 10) + " payout=" + credits(got) + " balance=" + credits(p.balance)
}

// SelfExclude blocks the caller's bets for `days` (1-365). It can only be extended.
func SelfExclude(cur realm, days int64) {
	if days < 1 || days > maxExclusion {
		panic("days must be 1-365")
	}
	p := getPlayer(cur.Previous().Address())
	until := time.Now().Unix() + days*24*60*60
	if until > p.excludedUntil {
		p.excludedUntil = until
	}
}

// Balance returns an address's play-credit balance in hundredths (new players start at 1,000.00).
func Balance(addr address) int64 {
	v := players.Get(addr.String())
	if v == nil {
		return startCredits
	}
	return v.(*player).balance
}

func credits(v int64) string {
	sign := ""
	if v < 0 {
		sign, v = "-", -v
	}
	c := v % 100
	pad := ""
	if c < 10 {
		pad = "0"
	}
	return sign + strconv.FormatInt(v/100, 10) + "." + pad + strconv.FormatInt(c, 10)
}

// Render shows the house totals and the latest bets; "player/<address>" shows one balance.
func Render(path string) string {
	if strings.HasPrefix(path, "player/") {
		addr := address(strings.TrimPrefix(path, "player/"))
		return "# Pigfox Dice player\n\n" + addr.String() + ": " + credits(Balance(addr)) + " play credits\n"
	}
	var sb strings.Builder
	sb.WriteString("# Pigfox Dice (Gno testnet demo)\n\n")
	sb.WriteString("Testnet demo, no real money, no prizes, not a gambling service. ")
	sb.WriteString("**Not provably fair**: rolls come from a hash chain of block height, time and caller, which validators can predict. ")
	sb.WriteString("The Sepolia version uses Chainlink VRF and is provably fair.\n\n")
	sb.WriteString("House edge 1.00%, RTP 99.00%. Bets ")
	sb.WriteString(strconv.Itoa(len(ledger)))
	sb.WriteString(" shown of " + strconv.Itoa(totalBets()) + "; wagered " + credits(wagered) + ", paid " + credits(paid))
	sb.WriteString(", GGR " + credits(wagered-paid))
	if wagered > 0 {
		sb.WriteString(", observed RTP " + credits(paid*10000/wagered) + "%")
	}
	sb.WriteString(".\n\n| # | player | game | target | roll | result | stake | payout | balance | height |\n|---|---|---|---|---|---|---|---|---|---|\n")
	for i := len(ledger) - 1; i >= 0; i-- {
		b := ledger[i]
		res := "lose"
		if b.won {
			res = "win"
		}
		a := b.player.String()
		sb.WriteString("| " + strconv.Itoa(b.id) + " | " + a[:10] + "… | " + b.game + " | " + strconv.FormatInt(b.target, 10) +
			" | " + strconv.FormatInt(b.roll, 10) + " | " + res + " | " + credits(b.stake) + " | " + credits(b.payout) +
			" | " + credits(b.balance) + " | " + strconv.FormatInt(b.height, 10) + " |\n")
	}
	return sb.String()
}

func totalBets() int {
	if len(ledger) == 0 {
		return 0
	}
	return ledger[len(ledger)-1].id
}
