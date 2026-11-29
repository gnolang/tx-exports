// Package tavern_dice implements Tavern Dice, a small on-chain dice game
// for Gno.land (testnet only).
//
// How it works:
//   - Anyone funds the house bankroll with Fund() (native ugnot, testnet only).
//   - A player bets with PlaceBet() (pick under 7, over 7, or exactly 7).
//     The bet is sent with the transaction (-send <amount>ugnot); winnings
//     are paid out in the same transaction.
//   - The roll is two dice (2d6), derived deterministically from public
//     chain data (block height, roll sequence, caller address, and the
//     previous roll's hash) hashed with SHA-256. It is unpredictable to a
//     player before their transaction lands, but a block proposer could
//     theoretically influence it. This is demo-grade randomness for
//     testnet play money, not for real stakes.
//   - The worst-case payout of any single bet is capped at a quarter of
//     the bankroll, so the house can always pay.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Every function that takes payment guards with
//     cur.Previous().IsUserCall() AND checks unsafe.OriginSend() —
//     the pair, never one alone.
//   - Bankroll is tracked in state; balances are read with
//     banker.GetCoin (single denom), never GetCoins().AmountOf on a
//     caller-supplied address.
//   - No user-supplied free text is ever rendered; only bech32
//     addresses and numbers appear in Render output.
//   - No realm values are stored; only addresses (as address values)
//     and numbers live in state.
//   - Getters return values/copies, never pointers to internal state.
package tavern_dice

import (
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Bet limits, in ugnot (1 GNOT = 1_000_000 ugnot).
const (
	minBet   = int64(1000)    // 0.001 GNOT
	maxBet   = int64(100000)  // 0.1 GNOT
	minFund  = int64(10000)   // 0.01 GNOT
	reserve  = int64(1000000) // 1 GNOT the house always keeps
	maxRolls = 20
	maxBoard = 10
)

// Predictions for PlaceBet.
const (
	PredUnder = 0 // sum 2-6 wins, pays 1.9x
	PredOver  = 1 // sum 8-12 wins, pays 1.9x
	PredSeven = 2 // sum exactly 7 wins, pays 5x
)

// Roll is one settled bet. Values only; no pointers escape the realm.
type Roll struct {
	Player     address
	Die1       int
	Die2       int
	Sum        int
	Prediction int
	Bet        int64
	Payout     int64
	Height     int64
}

// PlayerStats is one player's lifetime record.
type PlayerStats struct {
	Bets    int64
	Wagered int64
	PaidOut int64
	Wins    int64
}

// Leader is one row of the profit leaderboard.
type Leader struct {
	Player address
	Profit int64
	Bets   int64
}

var (
	owner      address
	bankroll   int64
	rollSeq    int64
	prevHash   [32]byte
	totalBets  int64
	totalWager int64
	totalPaid  int64
	totalWins  int64
	rolls      []Roll
	players    map[address]PlayerStats
	leaders    []Leader
)

func init() {
	players = make(map[address]PlayerStats)
	rolls = []Roll{}
	leaders = []Leader{}
}

// deriveDice turns public entropy into two faces in [1,6]. It is
// deterministic: the same (height, seq, caller, prevHash) always yields
// the same dice, so any observer can recompute and verify a roll.
func deriveDice(height, seq int64, caller address, prev [32]byte) (int, int, [32]byte) {
	// Gno's sha256 package only exposes Sum256 over one slice, so the
	// entropy is assembled first, then hashed in one call.
	var buf [8 + 8 + 32]byte
	binary.LittleEndian.PutUint64(buf[0:8], uint64(height))
	binary.LittleEndian.PutUint64(buf[8:16], uint64(seq))
	copy(buf[16:48], prev[:])
	data := append(buf[:], []byte(caller.String())...)
	sum := sha256.Sum256(data)
	d1 := int(sum[0]%6) + 1
	d2 := int(sum[1]%6) + 1
	return d1, d2, sum
}

// settlePayout computes the win flag and total return for a rolled sum.
// totalReturn includes the stake: a winning under/over bet returns
// 1.9x the stake, a winning seven returns 5x.
func settlePayout(prediction, sum int, bet int64) (bool, int64) {
	switch prediction {
	case PredUnder:
		if sum < 7 {
			return true, bet * 19 / 10
		}
	case PredOver:
		if sum > 7 {
			return true, bet * 19 / 10
		}
	case PredSeven:
		if sum == 7 {
			return true, bet * 5
		}
	}
	return false, 0
}

// maxPayout returns the worst-case total return for a bet, used to
// check the house can pay before accepting it.
func maxPayout(prediction int, bet int64) int64 {
	if prediction == PredSeven {
		return bet * 5
	}
	return bet * 19 / 10
}

// Fund adds testnet ugnot to the house bankroll. The first funder
// becomes the keeper (owner) of the tavern.
func Fund(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Fund must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if amount < minFund {
		panic("fund at least 10000 ugnot (0.01 GNOT)")
	}
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	if owner == address("") {
		owner = cur.Previous().Address()
	}
	bankroll += amount
	return bankroll
}

// Withdraw lets the keeper take excess bankroll, always leaving the
// reserve behind so the house can keep paying winners.
func Withdraw(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Withdraw must be called directly by a user")
	}
	if cur.Previous().Address() != owner {
		panic("only the keeper can withdraw")
	}
	if amount <= 0 {
		panic("withdraw a positive amount")
	}
	if bankroll-amount < reserve {
		panic("withdrawal would breach the house reserve")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkgAddr := cur.Address()
	banker_.SendCoins(pkgAddr, owner, chain.Coins{chain.NewCoin("ugnot", amount)})
	bankroll -= amount
	return bankroll
}

// PlaceBet wagers sent ugnot on a prediction and settles in the same
// transaction. The bet amount comes from -send, not from a parameter.
func PlaceBet(cur realm, prediction int) Roll {
	if !cur.Previous().IsUserCall() {
		panic("PlaceBet must be called directly by a user")
	}
	if prediction != PredUnder && prediction != PredOver && prediction != PredSeven {
		panic("prediction must be 0 (under 7), 1 (over 7) or 2 (seven)")
	}
	sent := unsafe.OriginSend()
	bet := sent.AmountOf("ugnot")
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	if bet < minBet {
		panic("minimum bet is 1000 ugnot (0.001 GNOT)")
	}
	if bet > maxBet {
		panic("maximum bet is 100000 ugnot (0.1 GNOT)")
	}
	// The house must be able to pay the worst case.
	if maxPayout(prediction, bet) > bankroll/4 {
		panic("bet too large for the current bankroll")
	}
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	rollSeq++
	d1, d2, next := deriveDice(height, rollSeq, caller, prevHash)
	prevHash = next
	sum := d1 + d2
	win, payout := settlePayout(prediction, sum, bet)
	if win {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		pkgAddr := cur.Address()
		banker_.SendCoins(pkgAddr, caller, chain.Coins{chain.NewCoin("ugnot", payout)})
	}
	// The bet landed in the bankroll when the tx was sent; the payout
	// leaves it now.
	bankroll += bet - payout
	totalBets++
	totalWager += bet
	totalPaid += payout
	if win {
		totalWins++
	}
	roll := Roll{
		Player:     caller,
		Die1:       d1,
		Die2:       d2,
		Sum:        sum,
		Prediction: prediction,
		Bet:        bet,
		Payout:     payout,
		Height:     height,
	}
	rolls = append(rolls, roll)
	if len(rolls) > maxRolls {
		rolls = rolls[len(rolls)-maxRolls:]
	}
	st := players[caller]
	st.Bets++
	st.Wagered += bet
	st.PaidOut += payout
	if win {
		st.Wins++
	}
	players[caller] = st
	refreshLeader(caller, st)
	return roll
}

// refreshLeader keeps the top-10 profit leaderboard sorted, best first.
// Ties break by address string so the order is deterministic.
func refreshLeader(player address, st PlayerStats) {
	profit := st.PaidOut - st.Wagered
	// Remove any existing row for this player.
	kept := leaders[:0]
	for _, l := range leaders {
		if l.Player != player {
			kept = append(kept, l)
		}
	}
	leaders = kept
	entry := Leader{Player: player, Profit: profit, Bets: st.Bets}
	pos := len(leaders)
	for i, l := range leaders {
		if profit > l.Profit || (profit == l.Profit && player.String() < l.Player.String()) {
			pos = i
			break
		}
	}
	if pos >= maxBoard && len(leaders) >= maxBoard {
		return
	}
	leaders = append(leaders, entry)
	for i := len(leaders) - 1; i > pos; i-- {
		leaders[i] = leaders[i-1]
	}
	leaders[pos] = entry
	if len(leaders) > maxBoard {
		leaders = leaders[:maxBoard]
	}
}

// Bankroll returns the tracked house bankroll in ugnot.
func Bankroll() int64 { return bankroll }

// Keeper returns the keeper (owner) address, or empty before funding.
func Keeper() address { return owner }

// Stats returns (bets, wagered, paidOut, wins) lifetime totals.
func Stats() (bets, wagered, paidOut, wins int64) {
	return totalBets, totalWager, totalPaid, totalWins
}

// RecentRolls returns the most recent rolls, newest last. Values only.
func RecentRolls() []Roll {
	out := make([]Roll, len(rolls))
	copy(out, rolls)
	return out
}

// Leaderboard returns the top-10 profit leaderboard, best first.
func Leaderboard() []Leader {
	out := make([]Leader, len(leaders))
	copy(out, leaders)
	return out
}

// PlayerStatsOf returns one player's lifetime record (zeroes if unknown).
func PlayerStatsOf(player address) PlayerStats {
	return players[player]
}

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Dice\n\n")
	b.WriteString("A small on-chain dice game. Testnet play money only — ")
	b.WriteString("no real stakes, no promises.\n\n")
	b.WriteString("House bankroll: " + strconv.FormatInt(bankroll, 10) + " ugnot\n\n")
	bets, wagered, paid, wins := Stats()
	b.WriteString("Bets: " + strconv.FormatInt(bets, 10))
	b.WriteString(" · Wagered: " + strconv.FormatInt(wagered, 10) + " ugnot")
	b.WriteString(" · Paid out: " + strconv.FormatInt(paid, 10) + " ugnot")
	b.WriteString(" · Wins: " + strconv.FormatInt(wins, 10) + "\n\n")
	b.WriteString("## How to play\n\n")
	b.WriteString("- `Fund()` — add ugnot to the house bankroll (min 10000 ugnot).\n")
	b.WriteString("- `PlaceBet(prediction)` with `-send` — 0 = under 7 (pays 1.9x), ")
	b.WriteString("1 = over 7 (pays 1.9x), 2 = exactly 7 (pays 5x). ")
	b.WriteString("Min bet 1000 ugnot, max 100000 ugnot.\n\n")
	b.WriteString("## Recent rolls\n\n")
	if len(rolls) == 0 {
		b.WriteString("No rolls yet. The dice are waiting.\n")
	} else {
		for _, r := range rolls {
			b.WriteString("- " + r.Player.String() + " rolled " +
				strconv.Itoa(r.Die1) + "+" + strconv.Itoa(r.Die2) + "=" +
				strconv.Itoa(r.Sum) + " (pred " + strconv.Itoa(r.Prediction) +
				") bet " + strconv.FormatInt(r.Bet, 10) + " paid " +
				strconv.FormatInt(r.Payout, 10) + "\n")
		}
	}
	b.WriteString("\n## Leaderboard (profit)\n\n")
	if len(leaders) == 0 {
		b.WriteString("No players yet.\n")
	} else {
		for i, l := range leaders {
			b.WriteString(strconv.Itoa(i+1) + ". " + l.Player.String() +
				" profit " + strconv.FormatInt(l.Profit, 10) +
				" ugnot over " + strconv.FormatInt(l.Bets, 10) + " bets\n")
		}
	}
	return b.String()
}
