package hearthside

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render is the gnoweb entry point. Routes:
//
//	""            the tavern board: open rounds, guestbook wall, top tippers
//	"rounds"      latest rounds
//	"round/<id>"  one round, with contributors and actions
//	"guestbook"   latest guestbook entries
//	"entry/<id>"  one guestbook entry
//	"help"        how to play, with gnokey examples
//
// Render never panics: unknown paths and ids render a friendly
// not-found page. Every user-supplied string passes through the
// markdown sanitizer before it reaches the page.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "rounds":
		return renderRounds()
	case path == "guestbook":
		return renderGuestbook()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "round/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "round/"))
		if err != nil {
			return renderNotFound("round")
		}
		return renderRound(id)
	case strings.HasPrefix(path, "entry/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "entry/"))
		if err != nil {
			return renderNotFound("entry")
		}
		return renderEntry(id)
	default:
		return renderNotFound("page")
	}
}

// basePath returns the realm's gnoweb path ("/r/<namespace>/hearthside")
// derived from the package path captured at deploy time. It returns ""
// before init, in which case links degrade to plain text.
func basePath() string {
	if pkgPath == "" {
		return ""
	}
	i := strings.Index(pkgPath, "/")
	if i < 0 {
		return ""
	}
	return pkgPath[i:]
}

// link renders a markdown link to a render subpath, or plain text if
// the realm path is not known yet.
func link(text, subpath string) string {
	base := basePath()
	if base == "" {
		return text
	}
	return "[" + text + "](" + base + ":" + subpath + ")"
}

// actionLink renders a gnoweb action link that opens the realm's
// Actions form for a function, optionally prefilled with safe values
// (ids and numbers only — never user text).
func actionLink(text, fn, params string) string {
	base := basePath()
	if base == "" {
		return text
	}
	u := base + "$help&func=" + fn
	if params != "" {
		u += "&" + params
	}
	return "[" + text + "](" + u + ")"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:9] + "…" + s[len(s)-4:]
}

// gnot renders an ugnot amount as a GNOT decimal string.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fracStr := ufmt.Sprintf("%d", frac)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, fracStr)
}

// progressBar renders a 20-cell funding bar.
func progressBar(funded, target int64) string {
	if target <= 0 {
		return ""
	}
	pct := funded * 100 / target
	filled := int(pct) / 5
	if filled > 20 {
		filled = 20
	}
	return strings.Repeat("▓", filled) + strings.Repeat("░", 20-filled) +
		ufmt.Sprintf(" %d%%", pct)
}

func renderNotFound(what string) string {
	return "# Hearthside\n\nThat " + what + " is not on the board. " +
		link("Back to the tavern", "") + "\n"
}

func renderHome() string {
	height := runtime.ChainHeight()
	var b strings.Builder

	b.WriteString("# Hearthside — the on-chain tavern\n\n")
	b.WriteString("Rounds with escrow, a guestbook wall, and a tip jar for the keeper. ")
	b.WriteString("Everything below is chain state, readable with no wallet.\n\n")

	b.WriteString(ufmt.Sprintf("**Rounds opened:** %d · **Guestbook entries:** %d · **Tips:** %s in %d tips\n\n",
		nextRoundID, nextEntryID, gnot(totalTips), tipCount))
	b.WriteString(ufmt.Sprintf("**Escrow held for rounds:** %s · **Tips held:** %s · **Realm bank balance:** %s\n\n",
		gnot(heldUgnot), gnot(heldTips), gnot(RealmBalance())))
	if keeper != "" {
		b.WriteString(ufmt.Sprintf("**Keeper:** `%s`\n\n", keeper.String()))
	} else {
		b.WriteString("**Keeper:** not set yet — tips are held by the realm until the deployer sets one.\n\n")
	}

	b.WriteString("## Open rounds\n\n")
	open := collectRounds(10, func(r *Round) bool {
		return r.status == statusOpen && height <= r.deadline
	})
	if len(open) == 0 {
		b.WriteString("No rounds are open right now. " +
			actionLink("Open the first round", "OpenRound", "") + "\n\n")
	} else {
		b.WriteString("| Round | Title | Funded | Target | Closes at height |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for _, r := range open {
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %d |\n",
				link("#"+strconv.Itoa(r.id), "round/"+strconv.Itoa(r.id)),
				sanitize.TableCell(r.title),
				gnot(r.funded), gnot(r.target), r.deadline))
		}
		b.WriteString("\n")
	}
	b.WriteString(link("All rounds", "rounds") + " · " +
		actionLink("Open a round", "OpenRound", "") + "\n\n")

	b.WriteString("## Latest from the guestbook\n\n")
	latest := collectEntries(5)
	if len(latest) == 0 {
		b.WriteString("The wall is blank. " +
			actionLink("Sign the guestbook", "SignGuestbook", "") + "\n\n")
	} else {
		for _, e := range latest {
			b.WriteString(renderEntryCard(e))
		}
	}
	b.WriteString(link("Full guestbook", "guestbook") + " · " +
		actionLink("Sign the guestbook", "SignGuestbook", "") + "\n\n")

	b.WriteString("## Top tippers\n\n")
	tippers := topTippers(5)
	if len(tippers) == 0 {
		b.WriteString("No tips yet. " + actionLink("Tip the keeper", "TipKeeper", "") + "\n\n")
	} else {
		for i, t := range tippers {
			b.WriteString(ufmt.Sprintf("%d. `%s` — %s\n", i+1, shortAddr(t.who), gnot(t.amount)))
		}
		b.WriteString("\n" + actionLink("Tip the keeper", "TipKeeper", "") + "\n\n")
	}

	b.WriteString("---\n\n" + link("How to play (help)", "help") +
		" · Current height: " + ufmt.Sprintf("%d", height) + "\n")
	return b.String()
}

func renderRounds() string {
	height := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Rounds\n\n")
	rounds25 := collectRounds(25, func(r *Round) bool { return true })
	if len(rounds25) == 0 {
		b.WriteString("No rounds yet. " + actionLink("Open a round", "OpenRound", "") + "\n")
		return b.String()
	}
	b.WriteString("| Round | Title | Status | Funded | Target | Host |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, r := range rounds25 {
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s | `%s` |\n",
			link("#"+strconv.Itoa(r.id), "round/"+strconv.Itoa(r.id)),
			sanitize.TableCell(r.title),
			statusLabel(r, height),
			gnot(r.funded), gnot(r.target), shortAddr(r.host)))
	}
	b.WriteString("\n" + link("Back to the tavern", "") + "\n")
	return b.String()
}

func renderRound(id int) string {
	r, ok := findRound(id)
	if !ok {
		return renderNotFound("round")
	}
	height := runtime.ChainHeight()
	var b strings.Builder

	b.WriteString(ufmt.Sprintf("# Round #%d — %s\n\n", r.id, sanitize.InlineText(r.title)))
	b.WriteString(ufmt.Sprintf("**Status:** %s\n\n", statusLabel(r, height)))
	b.WriteString(ufmt.Sprintf("**Host:** `%s` · **Payee:** `%s`\n\n", r.host.String(), r.payee.String()))
	// funded tracks escrow currently held; a settled round paid its
	// target out, so display the target as the funded amount.
	displayFunded := r.funded
	if r.status == statusSettled {
		displayFunded = r.target
	}
	b.WriteString(ufmt.Sprintf("**Funded:** %s of %s\n\n", gnot(displayFunded), gnot(r.target)))
	b.WriteString(progressBar(displayFunded, r.target) + "\n\n")
	b.WriteString(ufmt.Sprintf("**Chips close at height:** %d (current height %d)\n\n", r.deadline, height))
	if r.status == statusFunded {
		b.WriteString(ufmt.Sprintf("The host may settle until height %d; after that, contributors may refund.\n\n",
			r.deadline+settleGraceBlocks))
	}

	b.WriteString("## Contributors\n\n")
	if len(r.contributors) == 0 {
		b.WriteString("No chips yet.\n\n")
	} else {
		b.WriteString("| Guest | Escrowed |\n| --- | --- |\n")
		for _, who := range r.contributors {
			b.WriteString(ufmt.Sprintf("| `%s` | %s |\n",
				shortAddr(who), gnot(contributionOf(r.id, who))))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Actions\n\n")
	idStr := strconv.Itoa(r.id)
	switch {
	case r.status == statusOpen && height <= r.deadline:
		b.WriteString("- " + actionLink("Chip in", "ChipIn", "roundID="+idStr) +
			" (attach ugnot; anything above the target is refunded)\n")
		b.WriteString("- " + actionLink("Cancel (host only)", "CancelRound", "roundID="+idStr) + "\n")
	case r.status == statusFunded && height <= r.deadline+settleGraceBlocks:
		b.WriteString("- " + actionLink("Settle (host only)", "SettleRound", "roundID="+idStr) +
			" — pays the payee " + gnot(r.target) + "\n")
	case refundable(r, height):
		b.WriteString("- " + actionLink("Refund my chip", "Refund", "roundID="+idStr) +
			" — pulls your own contribution back\n")
	default:
		b.WriteString("This round is closed.\n")
	}
	b.WriteString("\n" + link("All rounds", "rounds") + " · " + link("Back to the tavern", "") + "\n")
	return b.String()
}

func renderEntryCard(e *Entry) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("**%s** · height %d · ♥ %d · %s\n",
		shortAddr(e.author), e.height, e.cheers,
		link("entry #"+strconv.Itoa(e.id), "entry/"+strconv.Itoa(e.id))))
	b.WriteString(sanitize.Block(e.message))
	b.WriteString("\n")
	return b.String()
}

func renderGuestbook() string {
	var b strings.Builder
	b.WriteString("# Guestbook\n\n")
	latest := collectEntries(25)
	if len(latest) == 0 {
		b.WriteString("The wall is blank. " +
			actionLink("Sign the guestbook", "SignGuestbook", "") + "\n")
		return b.String()
	}
	for _, e := range latest {
		b.WriteString(renderEntryCard(e))
	}
	b.WriteString(actionLink("Sign the guestbook", "SignGuestbook", "") +
		" · " + link("Back to the tavern", "") + "\n")
	return b.String()
}

func renderEntry(id int) string {
	e, ok := findEntry(id)
	if !ok {
		return renderNotFound("entry")
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Guestbook entry #%d\n\n", e.id))
	b.WriteString(ufmt.Sprintf("**Author:** `%s` · **Height:** %d · **Cheers:** %d\n\n",
		e.author.String(), e.height, e.cheers))
	b.WriteString(sanitize.Block(e.message))
	b.WriteString("\n" + actionLink("Cheer this entry", "Cheer", "entryID="+strconv.Itoa(e.id)) +
		" (once per guest, never your own)\n\n")
	b.WriteString(link("Full guestbook", "guestbook") + " · " + link("Back to the tavern", "") + "\n")
	return b.String()
}

func renderHelp() string {
	pkg := pkgPath
	if pkg == "" {
		pkg = "gno.land/r/<your-address>/hearthside"
	}
	var b strings.Builder
	b.WriteString("# How to play\n\n")
	b.WriteString("Hearthside is one realm with three features. All amounts are ugnot (1 GNOT = 1,000,000 ugnot). ")
	b.WriteString("Use the Actions tab on this realm's gnoweb page, or `gnokey`:\n\n")

	b.WriteString("## Rounds\n\n")
	b.WriteString("- **OpenRound(title, payee, targetUgnot, durationBlocks)** — open a round; attach a first chip if you like. Overpayments are refunded immediately.\n")
	b.WriteString("- **ChipIn(roundID)** — chip in (attach ugnot). Chips close at the deadline or once funded.\n")
	b.WriteString("- **SettleRound(roundID)** — host only, once funded: the payee receives exactly the target.\n")
	b.WriteString(ufmt.Sprintf("- **CancelRound(roundID)** — host only, while open. Opens refunds.\n"))
	b.WriteString(ufmt.Sprintf("- **Refund(roundID)** — pull your own chip back when refunds are open: after a cancel, after an unfunded deadline, or %d blocks after a funded round's deadline if the host never settled.\n\n", settleGraceBlocks))

	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkg + "\" -func \"OpenRound\" \\\n")
	b.WriteString("  -args \"Friday stew night\" -args \"<payee-g1-address>\" -args 10000000 -args 5000 \\\n")
	b.WriteString("  -send 2000000ugnot -gas-fee 5000ugnot -gas-wanted 5000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkg + "\" -func \"ChipIn\" -args 1 \\\n")
	b.WriteString("  -send 3000000ugnot -gas-fee 5000ugnot -gas-wanted 5000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n")
	b.WriteString("```\n\n")

	b.WriteString("## Guestbook\n\n")
	b.WriteString(ufmt.Sprintf("- **SignGuestbook(message)** — sign the wall (max %d bytes, one signature per address every %d blocks).\n", maxMessageBytes, signCooldownBlocks))
	b.WriteString("- **Cheer(entryID)** — cheer someone else's entry, once each.\n\n")

	b.WriteString("## Tip jar\n\n")
	b.WriteString("- **TipKeeper()** — tip the keeper (attach ugnot). Tips are forwarded immediately once a keeper is set.\n")
	b.WriteString("- **SetKeeper(keeper)** — deployer only.\n")
	b.WriteString("- **WithdrawTips()** — keeper only; withdraws tips held before the keeper was set.\n\n")

	b.WriteString("## Safety rules\n\n")
	b.WriteString("- Every mutator requires a direct user call; payable functions verify the origin send before trusting it.\n")
	b.WriteString("- A round never collects more than its target: excess chips are refunded in the same transaction.\n")
	b.WriteString("- Refunds are pull-only: you can only ever withdraw your own contribution.\n")
	b.WriteString("- The board shows the realm's bank balance next to its accounted escrow, so the books can be checked by anyone.\n\n")
	b.WriteString(link("Back to the tavern", "") + "\n")
	return b.String()
}

// ---------------------------------------------------------------------
// Collection helpers (read-only)
// ---------------------------------------------------------------------

// collectRounds returns up to limit rounds, newest first, matching
// keep. It scans newest-first and stops once limit matches are found.
func collectRounds(limit int, keep func(*Round) bool) []*Round {
	out := []*Round{}
	rounds.ReverseIterate("", "", func(key string, value any) bool {
		r := value.(*Round)
		if keep(r) {
			out = append(out, r)
			if len(out) >= limit {
				return true // stop
			}
		}
		return false
	})
	return out
}

// collectEntries returns up to limit entries, newest first.
func collectEntries(limit int) []*Entry {
	out := []*Entry{}
	entries.ReverseIterate("", "", func(key string, value any) bool {
		out = append(out, value.(*Entry))
		return len(out) >= limit
	})
	return out
}

type tipper struct {
	who    address
	amount int64
}

// topTippers returns the limit highest lifetime tippers. The scan is
// O(n) over tippers, which suits a tavern-sized board; the result is
// insertion-sorted as it is collected.
func topTippers(limit int) []tipper {
	out := []tipper{}
	tipsByAddr.Iterate("", "", func(key string, value any) bool {
		amt := value.(int64)
		pos := len(out)
		for i, t := range out {
			if amt > t.amount {
				pos = i
				break
			}
		}
		if pos < limit {
			out = append(out, tipper{})
			copy(out[pos+1:], out[pos:])
			out[pos] = tipper{who: address(key), amount: amt}
			if len(out) > limit {
				out = out[:limit]
			}
		}
		return false
	})
	return out
}
