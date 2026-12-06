// Package tape is a tamper-proof trading journal: commit your
// setup before the candle moves, reveal it after, and your public
// track record proves every call. No more fake PnL screenshots,
// no more deleted bad calls.
//
// How a trade works:
//
//   - Commit: before entering a trade, the trader submits only a
//     sha256 hash of the setup (pair + direction + entry + SL +
//     TP + salt). The realm stores the trader, the hash, the
//     block height, and the block time. Nobody can see the setup
//     yet, so nobody can front-run or copy it.
//   - Reveal: once the trade closes, the trader reveals the
//     plaintext setup plus the exit price. The realm re-hashes
//     the canonical string and rejects any mismatch, then derives
//     the result from the revealed numbers: R in basis points,
//     integer math, no floats. The trader supplies only the exit
//     price, never a self-declared win/loss.
//   - Share: Render() outputs a clean public scorecard per
//     trader (win rate, total R, commit-to-reveal ratio, full
//     immutable history) and a global leaderboard.
//
// Deviation from the brief (deliberate, correctness-critical):
// the brief's Commit signature listed the plaintext setup
// (pair, direction, entry, stopLoss, takeProfit) alongside the
// hash. Transaction arguments are public on-chain, so submitting
// plaintext in the commit would publish the setup and defeat
// the sealing entirely. Commit therefore takes ONLY the hash.
// The setup is validated at reveal time (ordering, direction,
// positive prices) and at commit time by the frontend before
// hashing, so a trader cannot commit a setup they cannot later
// reveal. The realm stores no plaintext setup until the reveal.
//
// What Tape proves, and what it does not (see README.md):
//   - It PROVES the call's timing: the commit hash + block
//     height prove the setup existed before the move.
//   - It does NOT verify PnL: the exit price is self-reported
//     on reveal. A trader can lie about where they exited. What
//     they cannot do is fabricate the timing, hide a bad call
//     without the commit-to-reveal ratio showing it, or edit
//     history. There is no price oracle on Gno.
//
// Design choices (all documented in README.md):
//   - No money, no escrow, no stakes, no payouts, no
//     copy-trading in the MVP. Scores and history only.
//   - Prices are int64 scaled by 1,000,000 (6 decimals): BTC at
//     97,450.50 is stored as 97450500000. The frontend handles
//     the scaling; the realm only ever sees integers.
//   - The canonical hash string is
//     pair|direction|entry|stopLoss|takeProfit|salt, prices as
//     decimal integers. One format everywhere: the realm, the
//     demo frontend (WebCrypto), and DEMO.md's CLI steps all use
//     it identically, or reveals will never match.
//   - The reveal must come at least 10 blocks after the commit
//     (MinRevealGap), so a commit and its reveal can never land
//     in the same block. Block height comes from
//     runtime.ChainHeight(): the realm interface has no Height()
//     method in gno v1.8.0, so the brief's cur.Height() is
//     spelled runtime.ChainHeight() here.
//   - All public functions take scalar arguments only. gno
//     v1.8.0's MsgCall converter supports primitives and []byte
//     only and aborts other slices ("unexpected slice type in
//     contract arg"), so no function takes a slice.
//   - Render output is ASCII-only from day one (lesson from the
//     Pip mojibake): no emoji, no Unicode arrows, no smart
//     quotes anywhere. A browser decoding the page as Latin-1
//     still reads it correctly.
//
// Caller authentication follows the HeirRealm / Pip / AfterVote
// / TavernMind pattern: mutating functions require
// cur.Previous().IsUserCall(), so only direct wallet calls can
// commit or reveal.
package tape

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Directions.
const (
	DirLong  = "long"
	DirShort = "short"
)

// MinRevealGap is the minimum number of blocks between a commit
// and its reveal.
const MinRevealGap = 10

// LeaderboardMinTrades is the minimum number of revealed trades
// a trader needs to qualify for the leaderboard.
const LeaderboardMinTrades = 5

// PriceScale is the fixed-point scale for prices: 6 decimals.
const PriceScale = 1000000

// RbpScale converts R to basis points: 10000 bp = 1R.
const RbpScale = 10000

var (
	commits    avl.Tree // commit ID (string) -> *Trade
	nextCommit int64
)

// Trade is one committed (and maybe revealed) trade. The realm
// stores only the commit hash until the reveal; the setup fields
// are filled in on a successful reveal, and the result is
// derived by the realm, never self-declared.
type Trade struct {
	ID           int64
	Trader       address
	Pair         string // "" until revealed
	Direction    string // "" until revealed
	Entry        int64  // 0 until revealed
	StopLoss     int64  // 0 until revealed
	TakeProfit   int64  // 0 until revealed
	CommitHash   string // hex sha256 of the canonical setup string
	CommitHeight int64
	CommitTime   int64
	Revealed     bool
	Salt         string // "" until revealed
	ExitPrice    int64  // 0 until revealed
	Rbp          int64  // R in basis points: 10000 = 1R
	Result       string // "win", "loss", "breakeven" ("" until revealed)
	RevealHeight int64
	RevealTime   int64
}

// canonicalString is the exact string that gets hashed for a
// commit: pair|direction|entry|stopLoss|takeProfit|salt, prices
// as decimal integers. The demo frontend and DEMO.md's CLI steps
// build this same string, character for character.
func canonicalString(pair, direction string, entry, stopLoss, takeProfit int64, salt string) string {
	return pair + "|" + direction + "|" +
		strconv.FormatInt(entry, 10) + "|" +
		strconv.FormatInt(stopLoss, 10) + "|" +
		strconv.FormatInt(takeProfit, 10) + "|" + salt
}

// commitHash is the sealed-setup fingerprint: hex sha256 of the
// canonical string. Traders compute the same string off-chain
// (see demo/index.html) and submit it as the commit.
func commitHash(pair, direction string, entry, stopLoss, takeProfit int64, salt string) string {
	sum := sha256.Sum256([]byte(canonicalString(pair, direction, entry, stopLoss, takeProfit, salt)))
	return hex.EncodeToString(sum[:])
}

// getTrade loads a trade or panics with a readable message when
// the ID does not exist.
func getTrade(id int64) *Trade {
	v := commits.Get(strconv.FormatInt(id, 10))
	if v == nil {
		panic("no trade with that id")
	}
	return v.(*Trade)
}

// saveTrade writes a trade back to storage.
func saveTrade(t *Trade) {
	commits.Set(strconv.FormatInt(t.ID, 10), t)
}

// validateSetup checks a setup's shape and price ordering. It
// runs at reveal time (the commit carries only a hash, so there
// is nothing to validate then); the frontend validates the same
// rules before hashing so a trader cannot commit a setup they
// cannot later reveal.
func validateSetup(pair, direction string, entry, stopLoss, takeProfit int64) {
	if pair == "" {
		panic("pair must not be empty")
	}
	if direction != DirLong && direction != DirShort {
		panic("direction must be \"long\" or \"short\"")
	}
	if entry <= 0 || stopLoss <= 0 || takeProfit <= 0 {
		panic("entry, stop loss and take profit must be positive")
	}
	if direction == DirLong {
		if stopLoss >= entry {
			panic("for a long, stop loss must be below entry")
		}
		if takeProfit <= entry {
			panic("for a long, take profit must be above entry")
		}
	} else {
		if takeProfit >= entry {
			panic("for a short, take profit must be below entry")
		}
		if stopLoss <= entry {
			panic("for a short, stop loss must be above entry")
		}
	}
}

// validateHash checks a commit hash is a 64-character hex sha256.
func validateHash(hash string) {
	if len(hash) != 64 {
		panic("commit hash must be a 64-character hex sha256 hash")
	}
	for i := 0; i < len(hash); i++ {
		c := hash[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			panic("commit hash must be a 64-character hex sha256 hash")
		}
	}
}

// Commit seals one trade setup on-chain. ONLY the hash is
// submitted - the setup itself never touches the chain until
// the reveal, so nobody can front-run or copy the call. Returns
// the new trade (commit) ID.
func Commit(cur realm, hash string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only a direct wallet call can commit a trade")
	}
	validateHash(hash)
	nextCommit++
	t := &Trade{
		ID:           nextCommit,
		Trader:       cur.Previous().Address(),
		CommitHash:   hash,
		CommitHeight: runtime.ChainHeight(),
		CommitTime:   time.Now().Unix(),
	}
	commits.Set(strconv.FormatInt(t.ID, 10), t)
	return t.ID
}

// CommitCount returns how many trades have been committed.
func CommitCount() int64 {
	return nextCommit
}

// computeRbp derives R in basis points from the revealed
// numbers, integer math only. Long: risk = entry - stopLoss,
// reward = exit - entry. Short: risk = stopLoss - entry,
// reward = entry - exit. Rbp = reward * 10000 / risk.
func computeRbp(direction string, entry, stopLoss, exitPrice int64) int64 {
	var risk, reward int64
	if direction == DirLong {
		risk = entry - stopLoss
		reward = exitPrice - entry
	} else {
		risk = stopLoss - entry
		reward = entry - exitPrice
	}
	return reward * RbpScale / risk
}

// resultFor maps an R value to win / loss / breakeven.
func resultFor(rbp int64) string {
	if rbp > 0 {
		return "win"
	}
	if rbp < 0 {
		return "loss"
	}
	return "breakeven"
}

// Reveal reveals one committed setup plus the exit price. The
// realm re-hashes the canonical string and rejects any mismatch,
// then derives R from the revealed numbers. Only the original
// committer can reveal, only once, and only at least
// MinRevealGap blocks after the commit. Returns the trade's R in
// basis points.
func Reveal(cur realm, commitID int64, pair, direction string, entry, stopLoss, takeProfit int64, salt string, exitPrice int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only a direct wallet call can reveal a trade")
	}
	t := getTrade(commitID)
	caller := cur.Previous().Address()
	if caller != t.Trader {
		panic("only the trader who committed this trade can reveal it")
	}
	if t.Revealed {
		panic("this trade has already been revealed")
	}
	if runtime.ChainHeight() <= t.CommitHeight+MinRevealGap {
		panic("reveal is too early: wait at least 10 blocks after the commit")
	}
	validateSetup(pair, direction, entry, stopLoss, takeProfit)
	if exitPrice <= 0 {
		panic("exit price must be positive")
	}
	if commitHash(pair, direction, entry, stopLoss, takeProfit, salt) != t.CommitHash {
		panic("reveal does not match the commit")
	}
	t.Pair = pair
	t.Direction = direction
	t.Entry = entry
	t.StopLoss = stopLoss
	t.TakeProfit = takeProfit
	t.Salt = salt
	t.ExitPrice = exitPrice
	t.Rbp = computeRbp(direction, entry, stopLoss, exitPrice)
	t.Result = resultFor(t.Rbp)
	t.Revealed = true
	t.RevealHeight = runtime.ChainHeight()
	t.RevealTime = time.Now().Unix()
	saveTrade(t)
	return t.Rbp
}

// VerifyTrade re-checks one revealed trade's hash and returns
// true when the stored setup + salt hash to the stored commit.
// It returns false for an unrevealed trade, a mismatched reveal,
// or an unknown trade - it never panics on bad input.
func VerifyTrade(commitID int64) bool {
	v := commits.Get(strconv.FormatInt(commitID, 10))
	if v == nil {
		return false
	}
	t := v.(*Trade)
	if !t.Revealed {
		return false
	}
	return commitHash(t.Pair, t.Direction, t.Entry, t.StopLoss, t.TakeProfit, t.Salt) == t.CommitHash
}

// TraderStats is one trader's scorecard, computed from their
// revealed trades on read, so it can never drift from the
// trades themselves. Streak is +n for n consecutive wins, -n
// for n consecutive losses, 0 when there is no current streak
// (no revealed trades, or the newest revealed trade broke even).
type TraderStats struct {
	Trader    address
	Commits   int64
	Reveals   int64
	Wins      int64
	Losses    int64
	Breakeven int64
	TotalRbp  int64
	BestRbp   int64
	WorstRbp  int64
	Streak    int64
}

// WinRatePct is the win rate as a whole percent (0 with no reveals).
func (s TraderStats) WinRatePct() int64 {
	if s.Reveals == 0 {
		return 0
	}
	return s.Wins * 100 / s.Reveals
}

// RevealRatioPct is the commit-to-reveal ratio as a whole percent
// (0 with no commits). This is the anti-hide-losses stat: a
// trader who never reveals bad calls shows a low ratio.
func (s TraderStats) RevealRatioPct() int64 {
	if s.Commits == 0 {
		return 0
	}
	return s.Reveals * 100 / s.Commits
}

// AvgRbp is the average R per revealed trade, in basis points
// (0 with no reveals).
func (s TraderStats) AvgRbp() int64 {
	if s.Reveals == 0 {
		return 0
	}
	return s.TotalRbp / s.Reveals
}

// computeTraderStats derives one trader's scorecard from the
// stored trades.
func computeTraderStats(addr address) TraderStats {
	s := TraderStats{Trader: addr}
	first := true
	for id := int64(1); id <= nextCommit; id++ {
		t := getTrade(id)
		if t.Trader != addr {
			continue
		}
		s.Commits++
		if !t.Revealed {
			continue
		}
		s.Reveals++
		s.TotalRbp += t.Rbp
		if t.Result == "win" {
			s.Wins++
		} else if t.Result == "loss" {
			s.Losses++
		} else {
			s.Breakeven++
		}
		if first {
			s.BestRbp = t.Rbp
			s.WorstRbp = t.Rbp
			first = false
		} else {
			if t.Rbp > s.BestRbp {
				s.BestRbp = t.Rbp
			}
			if t.Rbp < s.WorstRbp {
				s.WorstRbp = t.Rbp
			}
		}
	}
	// Current streak from the newest revealed trade backwards
	// (ordered by RevealHeight desc, tie-break ID desc).
	revealed := make([]*Trade, 0, s.Reveals)
	for id := int64(1); id <= nextCommit; id++ {
		t := getTrade(id)
		if t.Trader != addr || !t.Revealed {
			continue
		}
		revealed = append(revealed, t)
	}
	for i := 1; i < len(revealed); i++ {
		for j := i; j > 0; j-- {
			a, b := revealed[j], revealed[j-1]
			newer := a.RevealHeight > b.RevealHeight ||
				(a.RevealHeight == b.RevealHeight && a.ID > b.ID)
			if !newer {
				break
			}
			revealed[j], revealed[j-1] = revealed[j-1], revealed[j]
		}
	}
	for _, t := range revealed {
		if t.Result == "win" {
			if s.Streak < 0 {
				break
			}
			s.Streak++
		} else if t.Result == "loss" {
			if s.Streak > 0 {
				break
			}
			s.Streak--
		} else {
			break
		}
	}
	return s
}

// formatR renders R in basis points as R units with 2 decimals:
// 15000 -> "1.50R", -5000 -> "-0.50R", 0 -> "0.00R".
func formatR(rbp int64) string {
	if rbp == 0 {
		return "0.00R"
	}
	neg := rbp < 0
	abs := rbp
	if neg {
		abs = -rbp
	}
	whole := abs / RbpScale
	frac := (abs % RbpScale) / 100
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	s := strconv.FormatInt(whole, 10) + "." + fracStr + "R"
	if neg {
		return "-" + s
	}
	return s
}

// formatPrice renders a scaled price (6 decimals) as a decimal:
// 97450500000 -> "97450.500000".
func formatPrice(p int64) string {
	if p == 0 {
		return "0.000000"
	}
	neg := p < 0
	abs := p
	if neg {
		abs = -p
	}
	whole := abs / PriceScale
	frac := abs % PriceScale
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	s := strconv.FormatInt(whole, 10) + "." + fracStr
	if neg {
		return "-" + s
	}
	return s
}

// formatStreak renders the current streak: "+3", "-2", "0".
func formatStreak(streak int64) string {
	if streak > 0 {
		return "+" + strconv.FormatInt(streak, 10)
	}
	return strconv.FormatInt(streak, 10)
}

// GetTraderStats returns one trader's scorecard as a typed
// TraderStats value, so another realm importing Tape can use the
// numbers directly in its own logic (gating, ranking, payouts)
// instead of parsing GetTrader's formatted string. All struct
// fields are exported, and WinRatePct, RevealRatioPct, and
// AvgRbp are methods on the struct. GetTrader stays unchanged
// for frontends and scripts that want the pipe-delimited form.
func GetTraderStats(addr address) TraderStats {
	return computeTraderStats(addr)
}

// GetTrader returns one trader's scorecard, pipe-delimited:
// address|commits|reveals|revealRatioPct|wins|losses|breakeven|
// winRatePct|totalRbp|avgRbp|bestRbp|worstRbp|streak
func GetTrader(addr address) string {
	s := computeTraderStats(addr)
	return ufmt.Sprintf("%s|%d|%d|%d|%d|%d|%d|%d|%d|%d|%d|%d|%d",
		s.Trader, s.Commits, s.Reveals, s.RevealRatioPct(),
		s.Wins, s.Losses, s.Breakeven, s.WinRatePct(),
		s.TotalRbp, s.AvgRbp(), s.BestRbp, s.WorstRbp, s.Streak)
}

// GetTrade returns one trade as a multi-line key|value receipt.
// The setup fields (pair, direction, prices, salt, exit, R,
// result) are only shown once the trade is revealed; an
// unrevealed trade shows only its id, trader, commit hash, and
// commit height/time.
func GetTrade(commitID int64) string {
	t := getTrade(commitID)
	out := ufmt.Sprintf("id|%d\n", t.ID)
	out += ufmt.Sprintf("trader|%s\n", t.Trader)
	out += ufmt.Sprintf("commitHash|%s\n", t.CommitHash)
	out += ufmt.Sprintf("commitHeight|%d\n", t.CommitHeight)
	out += ufmt.Sprintf("commitTime|%d\n", t.CommitTime)
	out += ufmt.Sprintf("revealed|%t\n", t.Revealed)
	if t.Revealed {
		out += ufmt.Sprintf("pair|%s\n", t.Pair)
		out += ufmt.Sprintf("direction|%s\n", t.Direction)
		out += ufmt.Sprintf("entry|%d\n", t.Entry)
		out += ufmt.Sprintf("stopLoss|%d\n", t.StopLoss)
		out += ufmt.Sprintf("takeProfit|%d\n", t.TakeProfit)
		out += ufmt.Sprintf("salt|%s\n", t.Salt)
		out += ufmt.Sprintf("exitPrice|%d\n", t.ExitPrice)
		out += ufmt.Sprintf("rbp|%d\n", t.Rbp)
		out += ufmt.Sprintf("result|%s\n", t.Result)
		out += ufmt.Sprintf("revealHeight|%d\n", t.RevealHeight)
		out += ufmt.Sprintf("revealTime|%d\n", t.RevealTime)
	}
	return out
}

// tradeLine is one revealed trade as a pipe-delimited line for
// list views: id|trader|pair|direction|entry|exit|rbp|result|
// commitHeight|revealHeight.
func tradeLine(t *Trade) string {
	return ufmt.Sprintf("%d|%s|%s|%s|%d|%d|%d|%s|%d|%d",
		t.ID, t.Trader, t.Pair, t.Direction, t.Entry, t.ExitPrice,
		t.Rbp, t.Result, t.CommitHeight, t.RevealHeight)
}

// RecentTrades returns the newest revealed trades first, one
// line each (see tradeLine). n <= 0 defaults to 10; the list is
// capped at 50 lines.
func RecentTrades(n int64) string {
	if n <= 0 {
		n = 10
	}
	if n > 50 {
		n = 50
	}
	lines := make([]string, 0, n)
	for id := nextCommit; id >= 1 && int64(len(lines)) < n; id-- {
		t := getTrade(id)
		if !t.Revealed {
			continue
		}
		lines = append(lines, tradeLine(t))
	}
	return strings.Join(lines, "\n")
}

// GhostedCommits returns one trader's unrevealed commits, newest
// first, one line each: id|height|time. The setup is never shown
// (it is sealed until reveal); the ID, height, and time are the
// public fingerprint of a call the trader never revealed. A
// revealed commit never appears here, and one trader's ghosts
// never appear for another trader. Empty when the trader has no
// unrevealed commits. Capped at 50 lines.
func GhostedCommits(addr address) string {
	lines := make([]string, 0)
	for id := nextCommit; id >= 1 && int64(len(lines)) < 50; id-- {
		t := getTrade(id)
		if t.Trader != addr || t.Revealed {
			continue
		}
		lines = append(lines, ufmt.Sprintf("%d|%d|%d", t.ID, t.CommitHeight, t.CommitTime))
	}
	return strings.Join(lines, "\n")
}

// TraderHistory returns one trader's revealed trades, newest
// first, one line each (see tradeLine). Empty when the trader
// has no revealed trades.
func TraderHistory(addr address) string {
	lines := make([]string, 0)
	for id := nextCommit; id >= 1; id-- {
		t := getTrade(id)
		if t.Trader != addr || !t.Revealed {
			continue
		}
		lines = append(lines, tradeLine(t))
	}
	return strings.Join(lines, "\n")
}

// sortLeaderboard orders scorecards by total R desc, then win
// rate desc, then address asc (deterministic).
func sortLeaderboard(s []TraderStats) {
	for i := 1; i < len(s); i++ {
		for j := i; j > 0; j-- {
			a, b := s[j], s[j-1]
			better := a.TotalRbp > b.TotalRbp ||
				(a.TotalRbp == b.TotalRbp && a.WinRatePct() > b.WinRatePct()) ||
				(a.TotalRbp == b.TotalRbp && a.WinRatePct() == b.WinRatePct() && string(a.Trader) < string(b.Trader))
			if !better {
				break
			}
			s[j], s[j-1] = s[j-1], s[j]
		}
	}
}

// Leaderboard returns the ranked traders, one per line:
// rank|address|totalRbp|wins|losses|winRatePct|reveals. Only
// traders with at least LeaderboardMinTrades revealed trades
// qualify.
func Leaderboard() string {
	seen := make(map[address]bool)
	stats := make([]TraderStats, 0)
	for id := int64(1); id <= nextCommit; id++ {
		t := getTrade(id)
		if seen[t.Trader] {
			continue
		}
		seen[t.Trader] = true
		s := computeTraderStats(t.Trader)
		if s.Reveals >= LeaderboardMinTrades {
			stats = append(stats, s)
		}
	}
	sortLeaderboard(stats)
	lines := make([]string, 0, len(stats))
	for i, s := range stats {
		lines = append(lines, ufmt.Sprintf("%d|%s|%d|%d|%d|%d|%d",
			i+1, s.Trader, s.TotalRbp, s.Wins, s.Losses, s.WinRatePct(), s.Reveals))
	}
	return strings.Join(lines, "\n")
}
