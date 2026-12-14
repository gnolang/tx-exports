package breakit

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/rule"
)

const pageSize = 10

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac < 0 {
		frac = -frac
	}
	s := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return s + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return s + "." + f + " GNOT"
}

func realmBalance() int64 {
	coins := banker.NewReadonlyBanker().GetCoins(chain.PackageAddress(HubPath))
	return coins.AmountOf(Denom)
}

func solvencyLine() string {
	bal := realmBalance()
	state := "OK"
	if bal < totalHeld {
		state = "SHORT"
	}
	line := "**Solvency: " + state + "**, " + gnot(bal) + " held, " + gnot(totalHeld) + " owed to bounties"
	if bal > totalHeld {
		line += " (" + gnot(bal-totalHeld) + " sent straight to the realm, never paid out)"
	}
	return line
}

func actionLink(fn string, args string) string {
	l := "/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1$help&func=" + fn
	if args != "" {
		l += "&" + args
	}
	return l
}

// Render serves the gnoweb pages: "" (home), "bounty/<id>", "hall",
// "how" and "security". Pages never loop over seals.
func Render(path string) string {
	page := 1
	if i := strings.Index(path, "?page="); i >= 0 {
		if n, err := strconv.Atoi(path[i+6:]); err == nil && n > 0 && n < 100000 {
			page = n
		}
		path = path[:i]
	}
	switch {
	case path == "":
		return renderHome(page)
	case strings.HasPrefix(path, "bounty/"):
		id, err := strconv.ParseUint(path[len("bounty/"):], 10, 64)
		if err != nil {
			return "# Not found\n\nBad bounty id."
		}
		v := bounties.Get(padID(id))
		if v == nil {
			return "# Not found\n\nNo bounty with that id."
		}
		return renderBounty(v.(*bounty))
	case path == "hall":
		return renderHall(page)
	case path == "how":
		return howText
	case path == "security":
		return securityText
	}
	return "# Not found"
}

func nav() string {
	return "[Bounties](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1) · [Hall of fame](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:hall) · [How it works](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:how) · [Security](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:security)\n\n"
}

func renderHome(page int) string {
	var sb strings.Builder
	sb.WriteString("# BreakIt\n\n**Bug bounties the chain pays out by itself.** Break the rule, prove it on chain, get paid. No judge, no admin key.\n\n")
	sb.WriteString(nav())
	sb.WriteString(solvencyLine() + "\n\n")
	sb.WriteString("Bounties: " + strconv.Itoa(bounties.Size()) + " · Broken and paid: " + strconv.Itoa(brokenCount) + " · Total paid: " + gnot(totalPaid) + "\n\n")
	sb.WriteString("## Bounties\n\n| # | Rule | Pot | Status |\n|---|---|---|---|\n")
	offset := (page - 1) * pageSize
	bounties.ReverseIterateByOffset(offset, pageSize, func(_ string, v any) bool {
		b := v.(*bounty)
		sb.WriteString("| " + utoa(b.id) + " | [" + rule.EscapeMarkdown(b.title) + "](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:bounty/" + utoa(b.id) + ") | " + gnot(b.pot) + " | " + b.status + " |\n")
		return false
	})
	if bounties.Size() > offset+pageSize {
		sb.WriteString("\n[Next page](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:?page=" + strconv.Itoa(page+1) + ")\n")
	}
	return sb.String()
}

func renderBounty(b *bounty) string {
	var sb strings.Builder
	id := utoa(b.id)
	sb.WriteString("# " + rule.EscapeMarkdown(b.title) + "\n\n")
	sb.WriteString(nav())
	sb.WriteString("> " + rule.EscapeMarkdown(b.ruleText) + "\n\n")
	sb.WriteString("| | |\n|---|---|\n")
	sb.WriteString("| Status | **" + b.status + "** |\n")
	sb.WriteString("| Pot | " + gnot(b.pot) + " |\n")
	sb.WriteString("| Funders | " + strconv.Itoa(b.contributions.Size()) + " |\n")
	sb.WriteString("| Open seals | " + strconv.Itoa(b.sealCount) + " |\n")
	sb.WriteString("| Reveals that held | " + strconv.Itoa(b.heldCount) + " |\n")
	crash := "no, a crash counts as the rule holding"
	if b.crashCounts {
		crash = "yes, a crash in the check counts as a break"
	}
	sb.WriteString("| Crash counts | " + crash + " |\n")
	sb.WriteString("| Max input | " + strconv.Itoa(b.maxInput) + " bytes |\n")
	sb.WriteString("| Withdraw notice | " + itoa(b.noticeBlocks) + " blocks |\n")
	sb.WriteString("| Registered by | [" + rule.EscapeMarkdown(b.registrar) + "](/" + strings.TrimPrefix(b.registrar, "gno.land/") + "$source) |\n")
	if b.sourceRef != "" {
		sb.WriteString("| Check | " + rule.EscapeMarkdown(b.sourceRef) + " |\n")
	}
	sb.WriteString("| Created at block | " + itoa(b.createdHeight) + " |\n\n")
	sb.WriteString("**Read the check before you hunt.** The registrar's source above shows exactly which function the chain runs.\n\n")
	switch b.status {
	case StatusOpen:
		sb.WriteString("## Hunt\n\n1. Make a seal locally in BreakIt Studio (it never leaves your browser).\n2. [Commit](" + actionLink("Commit", "id="+id) + ") the seal.\n3. In a later block, [Reveal](" + actionLink("Reveal", "id="+id) + ") your input and salt.\n\n")
		sb.WriteString("[Fund this bounty](" + actionLink("Fund", "id="+id) + ") (attach ugnot with -send, at least 0.1 GNOT).\n")
	case StatusSettling:
		p := b.provisional
		sb.WriteString("## Broken, settling\n\nA reveal broke the rule. Any strictly earlier seal can still take priority until block " + itoa(b.settleAt) + ".\n\n")
		sb.WriteString("Provisional finder: " + p.hunter.String() + ", sealed at block " + itoa(p.sealHeight) + "\n\n")
		sb.WriteString(rule.Fence(p.input) + "\n\nHex: " + rule.HexView(p.input) + "\n\n")
		sb.WriteString("[Settle](" + actionLink("Settle", "id="+id) + ") once block " + itoa(b.settleAt) + " is reached. Anyone can call it.\n")
	case StatusBroken:
		w := b.winner
		sb.WriteString("## Broken and paid\n\nPaid " + gnot(b.paid) + " to " + w.hunter.String() + " at block " + itoa(b.paidHeight) + ". Sealed at block " + itoa(w.sealHeight) + ", revealed at block " + itoa(w.revealHeight) + ".")
		if w.crashed {
			sb.WriteString(" The check crashed on this input.")
		}
		sb.WriteString("\n\nThe input that broke the rule:\n\n" + rule.Fence(w.input) + "\n\nHex: " + rule.HexView(w.input) + "\n")
	}
	return sb.String()
}

func renderHall(page int) string {
	var sb strings.Builder
	sb.WriteString("# Hall of fame\n\n" + nav() + "Rules that broke, and who proved it.\n\n| # | Rule | Paid | Finder | Block |\n|---|---|---|---|---|\n")
	// The hall is a filtered view of bounties; with a page size it stays bounded.
	skipped, shown := 0, 0
	offset := (page - 1) * pageSize
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*bounty)
		if b.status != StatusBroken {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		sb.WriteString("| " + utoa(b.id) + " | [" + rule.EscapeMarkdown(b.title) + "](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:bounty/" + utoa(b.id) + ") | " + gnot(b.paid) + " | " + b.winner.hunter.String() + " | " + itoa(b.paidHeight) + " |\n")
		shown++
		return shown >= pageSize
	})
	if shown == 0 {
		sb.WriteString("\nNo rule has broken yet.\n")
	}
	return sb.String()
}

const howText = "# How BreakIt works\n\n" +
	"1. **An author writes a check.** A small pure function in a /p/ package that returns true when an input breaks a public rule, like \"decoding what you encoded gives back the same thing\".\n" +
	"2. **A code realm registers it** with the hub. Its source is public on gnoweb, so anyone can read exactly what will run.\n" +
	"3. **Anyone funds it** with GNOT.\n" +
	"4. **A hunter seals an input** first: a SHA-256 hash of the input, a 32-byte random salt, the hunter's address and the bounty id. Nobody can read or reuse it.\n" +
	"5. **In a later block the hunter reveals** the input and salt. The chain runs the check.\n" +
	"6. **If the rule broke**, a 30-block window opens where any strictly earlier seal takes priority. Then anyone calls Settle and the earliest sealed finder gets the whole pot. The input stays on the page for good.\n" +
	"7. **If it held**, nothing moves.\n\n" +
	"Money leaves only two ways: to a proven break, or back to the funder who put it in, after a public notice period (about 24 hours or more) during which it can still be won.\n"

const securityText = "# Security notes\n\n" +
	"- **No admin.** No owner, no pause, no upgrade. Code paths that move coins: Settle and Withdraw only.\n" +
	"- **Seals can't be copied.** Each seal binds the hunter address, bounty id, chain id and hub path.\n" +
	"- **Leaked inputs are worthless.** Earliest seal wins, and new seals are refused while a break settles.\n" +
	"- **No rug.** Funders must request a withdraw and wait the notice; the money stays winnable, and no withdraw is allowed while settling.\n" +
	"- **Fund is direct only.** It requires a direct user call, so a script can't spend the attached coins first.\n" +
	"- **State before transfer.** Status and pot change before coins move.\n" +
	"- **Read the check.** BreakIt guarantees where money can go, not that an author's check is honest or deterministic.\n" +
	"- **Not audited.** Only fund what you can afford to lose. Hunting costs gas.\n"
