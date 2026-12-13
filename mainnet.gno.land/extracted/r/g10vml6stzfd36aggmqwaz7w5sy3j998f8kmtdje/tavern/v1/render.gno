package tavern

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the secondary interface, shown by gnoweb. Paths:
//
//	""               table, current round, recent rounds
//	"round/<id>"     one round, step-by-step verification
//	"player/<addr>"  a player's balance and bets
//	"stats"          frequency of each number
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "round/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "round/"), 10, 64)
		if err != nil {
			return "# Invalid round\n"
		}
		return renderRound(id)
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	case path == "stats":
		return renderStats()
	case strings.HasPrefix(path, "hand/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "hand/"), 10, 64)
		if err != nil {
			return "# Invalid hand\n"
		}
		return renderHand(id)
	}
	return "# 404\n\n[Back to the table](" + realmLink("") + ")\n"
}

const disclaimer = "> Tech demo: TAV chips have no monetary value and cannot be redeemed.\n\n"

func renderHome() string {
	h := runtime.ChainHeight()
	out := "# Tavern21 · Roulette\n\n" + disclaimer
	out += "Provably fair American roulette (0 and 00): the house commits to its seed before every round " +
		"and each player brings their own. Your number is `sha256(seed ‖ round ‖ player ‖ your seed) mod 38`.\n\n"
	out += "Bank: **" + strconv.FormatInt(bank, 10) + " TAV** (reserved: " +
		strconv.FormatInt(reserved, 10) + ") · Block " + strconv.FormatInt(h, 10) + "\n\n"

	out += "## Current round\n\n"
	r := getRound(currentRound)
	if r == nil {
		out += "No round is open yet.\n\n"
	} else {
		out += "Round **#" + strconv.FormatUint(r.ID, 10) + "** · " + phaseLabel(r.Phase(h))
		if r.Phase(h) == "open" {
			if r.ClosesAt == 0 {
				out += " · the countdown starts with the first bet"
			} else {
				out += " · closes in " + strconv.FormatInt(r.ClosesAt-h, 10) + " blocks"
			}
		}
		out += " · " + strconv.Itoa(len(r.Bets)) + " bets\n\n"
		out += "Commitment: `" + r.Commit + "`\n\n"
		if r.Phase(h) == "open" {
			out += "- [Get chips](" + txlink.NewLink("Faucet").URL() + ")\n"
			out += "- [Bet 10 on red](" + txlink.NewLink("PlaceBet").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10), "clientSeed", "change-me", "wagers", "red:10").URL() + ")\n"
			out += "- [Bet 5 on 00](" + txlink.NewLink("PlaceBet").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10), "clientSeed", "change-me", "wagers", "straight:00:5").URL() + ")\n\n"
		}
	}

	out += "## Recent rounds\n\n| Round | Status | Bets | Verify |\n|---|---|---|---|\n"
	for id, n := currentRound, 0; id > 0 && n < 10; id, n = id-1, n+1 {
		rr := getRound(id)
		if rr == nil {
			break
		}
		out += "| #" + strconv.FormatUint(rr.ID, 10) + " | " + phaseLabel(rr.Phase(h)) + " | " +
			strconv.Itoa(len(rr.Bets)) + " | [view](" + realmLink("round/"+strconv.FormatUint(rr.ID, 10)) + ") |\n"
	}
	out += "\n[Statistics](" + realmLink("stats") + ")\n"
	return out
}

func renderRound(id uint64) string {
	r := getRound(id)
	if r == nil {
		return "# Round #" + strconv.FormatUint(id, 10) + "\n\nIt does not exist, or it is older than the last " +
			strconv.Itoa(RoundSlots) + " rounds the realm keeps.\n"
	}
	h := runtime.ChainHeight()
	out := "# Round #" + strconv.FormatUint(id, 10) + " · " + phaseLabel(r.Phase(h)) + "\n\n"
	out += "- Opened at block " + strconv.FormatInt(r.OpenedAt, 10)
	if r.ClosesAt != 0 {
		out += ", closes at " + strconv.FormatInt(r.ClosesAt, 10) +
			", times out at " + strconv.FormatInt(r.ClosesAt+RevealTimeout, 10)
	} else {
		out += ", no bets yet"
	}
	out += "\n"
	out += "- Commitment `C = " + r.Commit + "`\n"
	if r.Revealed() {
		out += "- Revealed seed `S = " + r.Seed + "`\n"
		seed, _ := fairness.ParseHex32(r.Seed)
		commit, _ := fairness.ParseHex32(r.Commit)
		out += "- Check `sha256(S) == C`: " + checkMark(fairness.VerifyCommit(seed[:], commit)) + "\n"
	} else {
		out += "- Seed: not revealed yet\n"
	}
	out += "\n## Bets\n\n| Player | Player seed | Wagers | Number | Payout | Status |\n|---|---|---|---|---|---|\n"
	for _, b := range r.Bets {
		num := "–"
		if b.Result >= 0 {
			num = numberLabel(b.Result)
		}
		out += "| [" + shortAddr(b.Player) + "](" + realmLink("player/"+b.Player.String()) + ") | " +
			sanitize.InlineCode(b.ClientSeed) + " | " + sanitize.InlineCode(b.Wagers) + " | " +
			num + " | " + strconv.FormatInt(b.Payout, 10) + " | " + b.Status.String() + " |\n"
	}
	if r.Revealed() {
		out += "\n## Verify it yourself\n\n```\n" +
			"input = S (32 bytes) ‖ uint64_be(" + strconv.FormatUint(r.ID, 10) + ") ‖ len(player) (1 byte) ‖ player ‖ player_seed\n" +
			"n     = uint64_be(sha256(input)[0:8]) mod 38      (37 means 00)\n```\n"
	}
	return out
}

func renderPlayer(addr address) string {
	if !addr.IsValid() {
		return "# Invalid address\n"
	}
	h := runtime.ChainHeight()
	out := "# Player " + sanitize.InlineCode(addr.String()) + "\n\n" + disclaimer
	p := getPlayer(addr)
	if p == nil {
		return out + "Has not played yet. [Get chips](" + txlink.NewLink("Faucet").URL() + ")\n"
	}
	out += "Balance: **" + strconv.FormatInt(p.Balance, 10) + " TAV**\n\n"
	out += "| Round | Wagers | Number | Payout | Status |\n|---|---|---|---|---|\n"
	for _, rid := range p.RecentRounds() {
		r := getRound(rid)
		if r == nil {
			continue
		}
		b := r.betOf(addr)
		if b == nil {
			continue
		}
		num := "–"
		if b.Result >= 0 {
			num = numberLabel(b.Result)
		}
		status := b.Status.String()
		if b.Status == BetPending && r.Phase(h) == "expired" {
			status = "[claim timeout](" + txlink.NewLink("ClaimTimeout").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10)).URL() + ")"
		}
		out += "| [#" + strconv.FormatUint(r.ID, 10) + "](" + realmLink("round/"+strconv.FormatUint(r.ID, 10)) + ") | " +
			sanitize.InlineCode(b.Wagers) + " | " + num + " | " +
			strconv.FormatInt(b.Payout, 10) + " | " + status + " |\n"
	}
	return out
}

func renderStats() string {
	out := "# Statistics\n\n"
	out += "Spins: " + strconv.FormatInt(totalSpins, 10) + " · Staked: " + strconv.FormatInt(totalStaked, 10) +
		" · Paid: " + strconv.FormatInt(totalPaid, 10) + "\n\n| Number | Times |\n|---|---|\n"
	for n, c := range numberCounts {
		out += "| " + numberLabel(n) + " | " + strconv.FormatInt(c, 10) + " |\n"
	}
	return out
}

func phaseLabel(p string) string {
	switch p {
	case "open":
		return "🟢 open"
	case "closed":
		return "⏳ closed, waiting for the reveal"
	case "revealed":
		return "✅ revealed"
	}
	return "⌛ expired (timeout)"
}

func numberLabel(n int) string {
	switch {
	case n == 0 || n == DoubleZero:
		return "🟢 " + NumberName(n)
	case IsRed(n):
		return "🔴 " + NumberName(n)
	}
	return "⚫ " + NumberName(n)
}

func checkMark(ok bool) string {
	if ok {
		return "✅"
	}
	return "❌"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// realmLink returns a gnoweb link to a path of this realm, wherever it is
// deployed (development path or the final /v1).
func realmLink(path string) string {
	pkg := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	if path == "" {
		return pkg
	}
	return pkg + ":" + path
}

func renderHand(id uint64) string {
	h := getHand(id)
	if h == nil {
		return "# Hand #" + strconv.FormatUint(id, 10) + "\n\nIt does not exist or has been pruned.\n"
	}
	cards := func(cs []int) string {
		if len(cs) == 0 {
			return "–"
		}
		names := make([]string, len(cs))
		for i, c := range cs {
			names[i] = CardName(c)
		}
		return strings.Join(names, " ")
	}
	pt, _ := HandValue(h.PCards)
	dt, _ := HandValue(h.DCards)
	out := "# Twenty-One · hand #" + strconv.FormatUint(id, 10) + "\n\n" + disclaimer
	out += "- Player: [" + shortAddr(h.Player) + "](" + realmLink("player/"+h.Player.String()) + ") · seed " +
		sanitize.InlineCode(h.ClientSeed) + " · bet " + strconv.FormatInt(h.Bet, 10) + " TAV\n"
	out += "- Player cards: **" + cards(h.PCards) + "** (" + strconv.Itoa(pt) + ")\n"
	out += "- Dealer cards: **" + cards(h.DCards) + "** (" + strconv.Itoa(dt) + ")\n"
	out += "- Phase: " + h.Phase
	if h.Outcome != "" {
		out += " · " + h.Outcome + " · paid " + strconv.FormatInt(h.Payout, 10) + " TAV"
	}
	out += "\n\n## Verify it yourself\n\nChain " + strconv.FormatUint(h.ChainID, 10) + ", committed before the hand: `s0 = " + h.Anchor + "`\n\n"
	out += "| # | Link s_k | sha256(s_k) == s_(k-1) |\n|---|---|---|\n"
	prev := h.Anchor
	for i, l := range h.Links {
		link, _ := fairness.ParseHex32(l)
		p, _ := fairness.ParseHex32(prev)
		out += "| " + strconv.Itoa(i+1) + " | `" + l + "` | " + checkMark(fairness.VerifyChainLink(link[:], p)) + " |\n"
		prev = l
	}
	out += "\nCard k = `uint64_be(sha256(s_k ‖ uint64_be(hand) ‖ len(player) ‖ player ‖ player_seed)[0:8]) mod 52`; " +
		"rank = card mod 13 (0 = A), suit = card / 13 (♠ ♥ ♦ ♣). Cards are dealt player, dealer, player, then in order.\n"
	return out
}
