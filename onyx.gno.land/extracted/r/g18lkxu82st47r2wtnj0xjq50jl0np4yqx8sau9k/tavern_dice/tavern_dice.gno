// Package tavern_dice is a small on-chain tavern dice game for Gno.land.
//
// How it works (all amounts in ugnot, 1 GNOT = 1_000_000 ugnot):
//   - The tavern keeper (the deployer) funds the house with FundHouse.
//     The house must hold at least 50 GNOT before anyone can play, so the
//     maximum bet (house funds / 50) is never below the 1 GNOT minimum bet.
//   - A player deposits testnet GNOT with Deposit, then calls Roll with a
//     bet and a guess from 1 to 6.
//   - A six-sided die is drawn from a deterministic mix of the block time,
//     an incrementing nonce and the caller's address. Matching the guess
//     pays 5x the bet (stake included); otherwise the bet goes to the house.
//     Expected return per bet is 5/6, i.e. a ~16.7% house edge, which keeps
//     the house solvent while the game stays fun.
//   - Winnings stay as an internal balance; Withdraw sends them back to the
//     player's own address. The keeper can withdraw house funds only.
//   - Every roll is recorded (last 20) and per-player stats feed a
//     top-10 leaderboard by total winnings.
//
// Security notes:
//   - Only direct user calls may move funds (cur.Previous().IsUserCall()).
//     Another realm cannot spend a player's deposit on their behalf.
//   - The maximum bet is capped so a single win can never take more than
//     10% of the house bankroll.
//   - The die is pseudo-random (block time + nonce + caller), honest for a
//     testnet tavern game, but NOT suitable for high-stakes play.
package tavern_dice

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom         = "ugnot"
	gnotUnit      = 1000000 // 1 GNOT = 1_000_000 ugnot
	minBet        = 1 * gnotUnit
	winMultiplier = 5  // a matching guess pays 5x the bet (stake included)
	maxBetDivisor = 50 // max bet = house funds / 50, so one win <= 10% of house
	maxRecent     = 20
	maxLeaders    = 10
)

// PlayerStats tracks one player's lifetime record at the tavern table.
type PlayerStats struct {
	Games   int64
	Wins    int64
	Wagered int64
	Won     int64
}

// Roll is one recorded throw of the die.
type RollRecord struct {
	Player string
	Bet    int64
	Guess  int
	Dice   int
	Payout int64
	Time   int64
}

// LeaderEntry is one row of the leaderboard, ranked by total winnings.
type LeaderEntry struct {
	Player  string
	Games   int64
	Wins    int64
	Wagered int64
	Won     int64
	Net     int64 // Won - Wagered (negative means the player is down)
}

var (
	owner        address
	houseFunds   int64
	rollNonce    uint64
	balances     map[address]int64
	stats        map[address]*PlayerStats
	recentRolls  []RollRecord
	totalGames   int64
	totalWagered int64
	totalPaidOut int64
)

func init(cur realm) {
	owner = unsafe.OriginCaller()
	balances = make(map[address]int64)
	stats = make(map[address]*PlayerStats)
	recentRolls = make([]RollRecord, 0, maxRecent)
}

// mustUserCall rejects calls that do not come directly from a user's wallet.
// This stops another realm — or a user-run ephemeral realm (maketx run) —
// from spending a player's deposit for them. The IsUserCall check is paired
// with the OriginSend amount check in sentUgnot: either check alone would
// let an attacker bypass payment (see effective-gno.md, "Verifying inbound
// Coin payments").
func mustUserCall(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("tavern-dice: call directly as a user (gnokey maketx call / wallet), not via another realm")
	}
	return caller.Address()
}

// sentUgnot returns the ugnot attached to this call, or panics unless
// exactly one coin type (ugnot) with a positive amount was sent.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("tavern-dice: send exactly one coin type (ugnot) with amount > 0")
	}
	return sent[0].Amount
}

// sendCoins moves ugnot from this realm to the given address.
func sendCoins(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// playerStats returns the stats record for a player, creating it if needed.
func playerStats(p address) *PlayerStats {
	st, ok := stats[p]
	if !ok {
		st = &PlayerStats{}
		stats[p] = st
	}
	return st
}

// hashAddr is a small FNV-1a hash used to mix the caller into the die draw.
func hashAddr(a address) uint64 {
	s := a.String()
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

// drawDice throws a six-sided die (1..6) from block time, the roll nonce
// and the caller's address. The nonce guarantees consecutive rolls differ
// even inside the same block.
func drawDice(caller address) int {
	rollNonce++
	seed := uint64(time.Now().Unix())*2654435761 ^ rollNonce*40503 ^ hashAddr(caller)
	return int(seed%6) + 1
}

// pushRoll records a roll, keeping only the most recent maxRecent throws.
func pushRoll(r RollRecord) {
	recentRolls = append(recentRolls, r)
	if len(recentRolls) > maxRecent {
		recentRolls = recentRolls[len(recentRolls)-maxRecent:]
	}
}

// --- keeper (owner) functions ---

// FundHouse adds the sent testnet GNOT to the house bankroll. Anyone may
// fund the house; only the keeper may withdraw from it.
func FundHouse(cur realm) {
	mustUserCall(cur)
	houseFunds += sentUgnot()
}

// WithdrawHouse sends house funds back to the keeper. Only the keeper.
func WithdrawHouse(cur realm, amount int64) {
	caller := mustUserCall(cur)
	if caller != owner {
		panic("tavern-dice: only the tavern keeper can withdraw house funds")
	}
	if amount <= 0 {
		amount = houseFunds
	}
	if amount > houseFunds {
		panic("tavern-dice: insufficient house funds")
	}
	houseFunds -= amount
	sendCoins(cur, caller, amount)
}

// --- player functions ---

// Deposit credits the sent testnet GNOT to the caller's tavern balance.
func Deposit(cur realm) {
	caller := mustUserCall(cur)
	balances[caller] += sentUgnot()
}

// Roll bets `bet` ugnot from the caller's tavern balance on `guess` (1..6)
// and returns the die result and the payout (0 when the guess misses).
func Roll(cur realm, bet int64, guess int) (dice int, payout int64) {
	caller := mustUserCall(cur)
	if guess < 1 || guess > 6 {
		panic("tavern-dice: guess must be between 1 and 6")
	}
	if bet < minBet {
		panic("tavern-dice: bet below the 1 GNOT minimum")
	}
	if bet > MaxBet() {
		panic("tavern-dice: bet above the maximum for the current house funds")
	}
	if balances[caller] < bet {
		panic("tavern-dice: insufficient balance, deposit first")
	}
	dice = drawDice(caller)
	balances[caller] -= bet
	totalGames++
	totalWagered += bet
	st := playerStats(caller)
	st.Games++
	st.Wagered += bet
	if dice == guess {
		payout = bet * winMultiplier
		if payout > houseFunds {
			panic("tavern-dice: house cannot cover this payout")
		}
		houseFunds -= payout
		balances[caller] += payout
		totalPaidOut += payout
		st.Wins++
		st.Won += payout
	} else {
		houseFunds += bet
	}
	pushRoll(RollRecord{
		Player: caller.String(),
		Bet:    bet,
		Guess:  guess,
		Dice:   dice,
		Payout: payout,
		Time:   time.Now().Unix(),
	})
	return dice, payout
}

// Withdraw sends `amount` ugnot from the caller's tavern balance back to
// their own address. Amount <= 0 withdraws the whole balance.
func Withdraw(cur realm, amount int64) {
	caller := mustUserCall(cur)
	if amount <= 0 {
		amount = balances[caller]
	}
	if amount <= 0 {
		panic("tavern-dice: nothing to withdraw")
	}
	if balances[caller] < amount {
		panic("tavern-dice: insufficient balance")
	}
	balances[caller] -= amount
	sendCoins(cur, caller, amount)
}

// --- views ---

// Balance returns a player's tavern balance in ugnot.
func Balance(addr address) int64 {
	return balances[addr]
}

// HouseFunds returns the house bankroll in ugnot.
func HouseFunds() int64 {
	return houseFunds
}

// Owner returns the tavern keeper's address (the deployer).
func Owner() address {
	return owner
}

// MinBet returns the minimum bet in ugnot (1 GNOT).
func MinBet() int64 {
	return minBet
}

// MaxBet returns the maximum bet allowed right now in ugnot
// (house funds / 50, or 0 while the house is underfunded).
func MaxBet() int64 {
	mb := houseFunds / maxBetDivisor
	if mb < minBet {
		return 0
	}
	return mb
}

// Stats returns a player's lifetime record at the table.
func Stats(addr address) PlayerStats {
	if st, ok := stats[addr]; ok {
		return *st
	}
	return PlayerStats{}
}

// RecentRolls returns the most recent throws, oldest first.
func RecentRolls() []RollRecord {
	return recentRolls
}

// Leaderboard returns the top players by total winnings, best first.
func Leaderboard() []LeaderEntry {
	rows := make([]LeaderEntry, 0, len(stats))
	for addr, st := range stats {
		rows = append(rows, LeaderEntry{
			Player:  addr.String(),
			Games:   st.Games,
			Wins:    st.Wins,
			Wagered: st.Wagered,
			Won:     st.Won,
			Net:     st.Won - st.Wagered,
		})
	}
	// Insertion sort: most winnings first, ties broken by player address
	// so the order is deterministic.
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0; j-- {
			a, b := rows[j], rows[j-1]
			if a.Won > b.Won || (a.Won == b.Won && a.Player < b.Player) {
				rows[j], rows[j-1] = rows[j-1], rows[j]
			} else {
				break
			}
		}
	}
	if len(rows) > maxLeaders {
		rows = rows[:maxLeaders]
	}
	return rows
}

// Totals returns (games played, total wagered, total paid out) in ugnot.
func Totals() (games int64, wagered int64, paidOut int64) {
	return totalGames, totalWagered, totalPaidOut
}

// Render shows the tavern table on gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🎲 Tavern Dice\n\n")
	b.WriteString("A tavern dice game on Gno.land. Deposit testnet GNOT, guess the die (1-6), match it and win **5x your bet**.\n\n")
	b.WriteString("| Table | |\n|---|---|\n")
	b.WriteString("| House funds | " + formatGnot(houseFunds) + " |\n")
	b.WriteString("| Min bet | " + formatGnot(minBet) + " |\n")
	b.WriteString("| Max bet | " + formatGnot(MaxBet()) + " |\n")
	b.WriteString("| Games played | " + strconv.FormatInt(totalGames, 10) + " |\n")
	b.WriteString("| Total wagered | " + formatGnot(totalWagered) + " |\n")
	b.WriteString("| Total paid out | " + formatGnot(totalPaidOut) + " |\n")
	b.WriteString("\n## Recent rolls\n\n")
	if len(recentRolls) == 0 {
		b.WriteString("No rolls yet — the table is waiting.\n")
	} else {
		for _, r := range recentRolls {
			out := "lost"
			if r.Payout > 0 {
				out = "won " + formatGnot(r.Payout)
			}
			b.WriteString("- `" + r.Player + "` bet " + formatGnot(r.Bet) +
				" on " + strconv.Itoa(r.Guess) + ", die showed " +
				strconv.Itoa(r.Dice) + " — " + out + "\n")
		}
	}
	b.WriteString("\n## Leaderboard (by total winnings)\n\n")
	leaders := Leaderboard()
	if len(leaders) == 0 {
		b.WriteString("No players yet.\n")
	} else {
		for i, l := range leaders {
			b.WriteString(strconv.Itoa(i+1) + ". `" + l.Player + "` — won " +
				formatGnot(l.Won) + " over " + strconv.FormatInt(l.Games, 10) +
				" games (net " + formatGnot(l.Net) + ")\n")
		}
	}
	return b.String()
}

// formatGnot renders ugnot as "X.XXXXXX GNOT".
func formatGnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / gnotUnit
	frac := ugnot % gnotUnit
	s := strconv.FormatInt(whole, 10) + "." + pad6(frac) + " GNOT"
	if neg {
		return "-" + s
	}
	return s
}

// pad6 renders a 0..999999 fraction as exactly 6 digits.
func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}
