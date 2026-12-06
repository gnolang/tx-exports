package tape

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render is the gnoweb dashboard for the realm. It IS the
// product's public face: the leaderboard, the recent revealed
// trades, every trader's scorecard, every trade's receipt - all
// rendered from the realm itself, with no separate frontend.
//
// ASCII-ONLY: every string below is plain ASCII (no emoji, no
// Unicode arrows, no smart quotes). A browser that decodes the
// page as Latin-1 still reads it correctly.
//
// Routes:
//
//	""                  - dashboard: leaderboard + recent reveals + how it works
//	"trader/<address>"  - one trader's scorecard + full history
//	"trade/<id>"        - one trade's receipt (commit hash, heights, R)
func Render(path string) string {
	if strings.HasPrefix(path, "trader/") {
		addr := strings.TrimPrefix(path, "trader/")
		if addr == "" {
			return "# Tape\n\nUnknown trader."
		}
		return renderTraderPage(address(addr))
	}
	if strings.HasPrefix(path, "trade/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "trade/"))
		if err != nil {
			return "# Tape\n\nUnknown trade."
		}
		v := commits.Get(strconv.FormatInt(int64(id), 10))
		if v == nil {
			return "# Tape\n\nUnknown trade."
		}
		return renderTradePage(v.(*Trade))
	}
	if path != "" {
		return "# Tape\n\nUnknown page. Try the dashboard, `trader/<address>`, or `trade/<id>`."
	}
	return renderDashboard()
}

// renderDashboard is the front page: what Tape is, the
// leaderboard, and the newest revealed trades.
func renderDashboard() string {
	out := "# Tape - proof, not screenshots\n\n"
	out += "Commit your setup before the candle moves, reveal it "
	out += "after, and your public track record proves every call. "
	out += "A commit is only a hash, so nobody can front-run or "
	out += "copy your setup. The realm proves the call's timing; "
	out += "the exit price is self-reported, so it never claims "
	out += "to verify PnL.\n\n"
	out += "## Leaderboard (min 5 revealed trades)\n\n"
	lb := Leaderboard()
	if lb == "" {
		out += "No trader has 5 revealed trades yet.\n"
	} else {
		out += "Rank | Trader | Total R | Wins | Losses | Win rate | Revealed\n"
		out += "--- | --- | --- | --- | --- | --- | ---\n"
		for _, line := range strings.Split(lb, "\n") {
			cols := strings.Split(line, "|")
			if len(cols) < 7 {
				continue
			}
			rbp, _ := strconv.Atoi(cols[2])
			out += ufmt.Sprintf("%s | %s | %s | %s | %s | %s%% | %s\n",
				cols[0], truncAddr(address(cols[1])), formatR(int64(rbp)),
				cols[3], cols[4], cols[5], cols[6])
		}
	}
	out += "\n## Recent revealed trades\n\n"
	recent := RecentTrades(10)
	if recent == "" {
		out += "No revealed trades yet. Commit a setup with `Commit(hash)` and reveal it after 10 blocks with `Reveal(id, pair, direction, entry, stopLoss, takeProfit, salt, exitPrice)`.\n"
	} else {
		out += "ID | Trader | Pair | Dir | Entry | Exit | R | Result\n"
		out += "--- | --- | --- | --- | --- | --- | --- | ---\n"
		for _, line := range strings.Split(recent, "\n") {
			cols := strings.Split(line, "|")
			if len(cols) < 10 {
				continue
			}
			entry, _ := strconv.Atoi(cols[4])
			exit, _ := strconv.Atoi(cols[5])
			rbp, _ := strconv.Atoi(cols[6])
			out += ufmt.Sprintf("%s | %s | %s | %s | %s | %s | %s | %s\n",
				cols[0], truncAddr(address(cols[1])), cols[2], cols[3],
				formatPrice(int64(entry)), formatPrice(int64(exit)),
				formatR(int64(rbp)), cols[7])
		}
	}
	out += "\n"
	out += renderHowItWorks()
	return out
}

// renderHowItWorks explains the loop, the hash format, and the
// honest limits, so a first-time reader can use the realm
// without the README.
func renderHowItWorks() string {
	out := "## How it works\n\n"
	out += "1. Hash your setup off-chain. The canonical string is `pair|direction|entry|stopLoss|takeProfit|salt`, prices as integers scaled by 1,000,000 (BTC 97,450.50 = 97450500000). Hash it with sha256 and take the hex. The demo page at demo/index.html does this for you in the browser.\n"
	out += "2. `Commit(hash)` - submit ONLY the hash. The realm stores your address, the hash, the block height and the block time. Your setup stays secret.\n"
	out += "3. Wait at least 10 blocks, then `Reveal(id, pair, direction, entry, stopLoss, takeProfit, salt, exitPrice)` - the realm re-hashes and rejects any mismatch, then derives R from the numbers: long risk = entry - stopLoss, short risk = stopLoss - entry, R in basis points = reward * 10000 / risk. Only you can reveal your own commit, and only once.\n"
	out += "4. Your scorecard at `trader/<your address>` shows commits, reveals, the commit-to-reveal ratio, wins, losses, win rate, total R, average R, best and worst trade, and your current streak. The ratio is the anti-hide-losses stat: unrevealed commits count against you, and each one is listed under Ghosted calls with its ID, height, time, and commit hash - the setup itself stays sealed, so a ghosted call is visible but unreadable.\n"
	out += "5. `VerifyTrade(id)` re-checks any revealed trade's hash on demand. Anyone can verify any call.\n"
	out += "6. Honest limits - the realm proves the call's timing, not the PnL: the exit price is self-reported, and Gno has no price oracle. A trader can lie about where they exited, but they cannot fabricate the timing, hide a bad call without the ratio showing it, or edit history.\n"
	out += "7. No money in the MVP: no stakes, no escrow, no payouts, no copy-trading. Scores and history only.\n"
	return out
}

// renderTraderPage is one trader's public scorecard.
func renderTraderPage(addr address) string {
	s := computeTraderStats(addr)
	out := "# Tape - trader " + truncAddr(addr) + "\n\n"
	out += "Address: " + string(addr) + "\n\n"
	out += "## Scorecard\n\n"
	out += ufmt.Sprintf("Commits: %d\n\n", s.Commits)
	out += ufmt.Sprintf("Reveals: %d\n\n", s.Reveals)
	out += ufmt.Sprintf("Commit-to-reveal ratio: %d/%d (%d%%)\n\n",
		s.Reveals, s.Commits, s.RevealRatioPct())
	out += ufmt.Sprintf("Wins: %d\n\n", s.Wins)
	out += ufmt.Sprintf("Losses: %d\n\n", s.Losses)
	out += ufmt.Sprintf("Breakeven: %d\n\n", s.Breakeven)
	out += ufmt.Sprintf("Win rate: %d%%\n\n", s.WinRatePct())
	out += ufmt.Sprintf("Total R: %s\n\n", formatR(s.TotalRbp))
	out += ufmt.Sprintf("Average R: %s\n\n", formatR(s.AvgRbp()))
	if s.Reveals > 0 {
		out += ufmt.Sprintf("Best trade: %s\n\n", formatR(s.BestRbp))
		out += ufmt.Sprintf("Worst trade: %s\n\n", formatR(s.WorstRbp))
	}
	out += ufmt.Sprintf("Current streak: %s\n\n", formatStreak(s.Streak))
	out += "## Ghosted calls (committed, never revealed)\n\n"
	ghosts := GhostedCommits(addr)
	if ghosts == "" {
		out += "None - every commit was revealed.\n\n"
	} else {
		out += "ID | Commit height | Commit time (unix) | Commit hash\n"
		out += "--- | --- | --- | ---\n"
		for _, line := range strings.Split(ghosts, "\n") {
			cols := strings.Split(line, "|")
			if len(cols) < 3 {
				continue
			}
			id, _ := strconv.Atoi(cols[0])
			t := getTrade(int64(id))
			out += ufmt.Sprintf("%s | %s | %s | `%s`\n", cols[0], cols[1], cols[2], t.CommitHash)
		}
		out += "\n"
	}
	out += "## History (newest first)\n\n"
	hist := TraderHistory(addr)
	if hist == "" {
		out += "No revealed trades yet.\n"
		return out
	}
	out += "ID | Pair | Dir | Entry | Exit | R | Result | Commit height | Reveal height\n"
	out += "--- | --- | --- | --- | --- | --- | --- | --- | ---\n"
	for _, line := range strings.Split(hist, "\n") {
		cols := strings.Split(line, "|")
		if len(cols) < 10 {
			continue
		}
		entry, _ := strconv.Atoi(cols[4])
		exit, _ := strconv.Atoi(cols[5])
		rbp, _ := strconv.Atoi(cols[6])
		out += ufmt.Sprintf("%s | %s | %s | %s | %s | %s | %s | %s | %s\n",
			cols[0], cols[2], cols[3], formatPrice(int64(entry)),
			formatPrice(int64(exit)), formatR(int64(rbp)), cols[7],
			cols[8], cols[9])
	}
	return out
}

// renderTradePage is one trade's receipt.
func renderTradePage(t *Trade) string {
	out := ufmt.Sprintf("# Tape - trade #%d\n\n", t.ID)
	out += "Trader: " + string(t.Trader) + " - `trader/" + string(t.Trader) + "`\n\n"
	out += "Commit hash: `" + t.CommitHash + "`\n\n"
	out += ufmt.Sprintf("Committed at height %d (unix %d)\n\n", t.CommitHeight, t.CommitTime)
	if !t.Revealed {
		out += "Status: [COMMITTED, NOT REVEALED] - the setup is still sealed. Only the trader can reveal it, at least 10 blocks after the commit.\n"
		return out
	}
	out += "Status: [REVEALED]\n\n"
	out += "Pair: " + t.Pair + "\n\n"
	out += "Direction: " + t.Direction + "\n\n"
	out += "Entry: " + formatPrice(t.Entry) + "\n\n"
	out += "Stop loss: " + formatPrice(t.StopLoss) + "\n\n"
	out += "Take profit: " + formatPrice(t.TakeProfit) + "\n\n"
	out += "Exit: " + formatPrice(t.ExitPrice) + "\n\n"
	out += "R: " + formatR(t.Rbp) + " (" + t.Result + ")\n\n"
	out += ufmt.Sprintf("Revealed at height %d (unix %d)\n\n", t.RevealHeight, t.RevealTime)
	if VerifyTrade(t.ID) {
		out += "Verification: [VERIFIED] - the revealed setup hashes to the stored commit.\n"
	} else {
		out += "Verification: [FAILED] - the revealed setup does not hash to the stored commit.\n"
	}
	return out
}

// truncAddr shortens an address for display: first 8 and last 6
// characters.
func truncAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-6:]
}
