package gage

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render serves the gnoweb pages:
//
//	""               overview and open claims
//	"claim/<id>"     one claim
//	"author/<addr>"  an author's Standing and claims
//	"breakers"       challengers by GNOT earned
//	"held"           claims that expired unbroken
//	"badge/<id>"     the raw SVG badge
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "held":
		return renderHeld()
	case path == "breakers":
		return renderBreakers()
	case strings.HasPrefix(path, "claim/"):
		return renderClaim(path[len("claim/"):])
	case strings.HasPrefix(path, "author/"):
		return renderAuthor(address(path[len("author/"):]))
	case strings.HasPrefix(path, "badge/"):
		id, _ := strconv.ParseUint(path[len("badge/"):], 10, 64)
		return BadgeSVG(id)
	}
	return "# Not found\n\nThere is no page at `" + md(path) + "`. Go back to the [overview](" + link("") + ").\n"
}

func link(sub string) string {
	p := strings.TrimPrefix(selfPath, runtime.ChainDomain())
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

// md escapes text that came from a claim author before it is placed in
// Markdown, so that it cannot inject links, images or table cells.
func md(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_", "[", "\\[", "]", "\\]",
		"<", "&lt;", ">", "&gt;", "|", "\\|", "#", "\\#", "!", "\\!",
		"\n", " ", "\r", " ",
	)
	return r.Replace(s)
}

func short(a address) string {
	s := a.String()
	if len(s) < 16 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func authorLink(a address) string {
	return "[" + short(a) + "](" + link("author/"+a.String()) + ")"
}

func nav() string {
	return "[Overview](" + link("") + ") · [Held](" + link("held") + ") · [Breakers](" + link("breakers") + ")\n\n"
}

func claimRow(rec *claimRec, h int64) string {
	left := "–"
	if rec.state == Open {
		if rec.expiry > h {
			left = withCommas(rec.expiry-h) + " blocks"
		} else {
			left = "expired"
		}
	}
	return "| [" + u(rec.id) + "](" + link("claim/"+u(rec.id)) + ") | " + md(rec.meta.Title) + " | " +
		rec.displayState(h) + " | " + gnot(rec.pot+rec.payout) + " | " + left + " | " + authorLink(rec.author) + " |\n"
}

const claimHead = "| # | Claim | State | GNOT | Expires in | Author |\n|---|---|---|---|---|---|\n"

func renderHome() string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Gage\n\n")
	b.WriteString("**Stake on your code. The chain pays whoever breaks it.**\n\n")
	b.WriteString("An author locks GNOT behind a claim about their code. Anyone who finds an input that breaks the claim is paid the whole pot by this realm, in the same transaction. Nobody judges.\n\n")
	b.WriteString(nav())
	b.WriteString("| At stake | Open | Broken | Held | Paid to breakers |\n|---|---|---|---|---|\n")
	b.WriteString("| " + gnot(totalLocked) + " GNOT | " + strconv.Itoa(nOpen) + " | " + strconv.Itoa(nBroken) + " | " + strconv.Itoa(nHeld) + " | " + gnot(totalPaidOut) + " GNOT |\n\n")
	b.WriteString("## Open claims\n\n")
	if nOpen == 0 {
		b.WriteString("No claim is open right now. The first one could be yours.\n")
		return b.String()
	}
	b.WriteString(claimHead)
	for k := len(claims) - 1; k >= 0; k-- {
		if claims[k].state == Open {
			b.WriteString(claimRow(claims[k], h))
		}
	}
	return b.String()
}

func renderHeld() string {
	var b strings.Builder
	b.WriteString("# Held claims\n\n" + nav())
	if nHeld == 0 {
		b.WriteString("No claim has reached its expiry unbroken yet.\n")
		return b.String()
	}
	b.WriteString("| # | Claim | GNOT returned | Blocks held | Standing earned | Author |\n|---|---|---|---|---|---|\n")
	for k := len(claims) - 1; k >= 0; k-- {
		rec := claims[k]
		if rec.state != Held {
			continue
		}
		var back int64
		for _, bk := range rec.backers {
			back += bk.amount
		}
		b.WriteString("| [" + u(rec.id) + "](" + link("claim/"+u(rec.id)) + ") | " + md(rec.meta.Title) + " | " + gnot(back) +
			" | " + withCommas(rec.expiry-rec.openedHeight) + " | " + withCommas(rec.standing) + " | " + authorLink(rec.author) + " |\n")
	}
	return b.String()
}

func renderBreakers() string {
	var b strings.Builder
	b.WriteString("# Breakers\n\n" + nav())
	if len(breakIx) == 0 {
		b.WriteString("Nobody has broken a claim yet.\n")
		return b.String()
	}
	idx := sortedBy(len(breakIx), func(x, y int) bool {
		return breakers[breakIx[x]].earned > breakers[breakIx[y]].earned
	})
	b.WriteString("| Rank | Breaker | Claims broken | GNOT earned |\n|---|---|---|---|\n")
	for n, k := range idx {
		br := breakers[breakIx[k]]
		b.WriteString("| " + strconv.Itoa(n+1) + " | " + short(breakIx[k]) + " | " + strconv.Itoa(len(br.breaks)) + " | " + gnot(br.earned) + " |\n")
	}
	return b.String()
}

func renderAuthor(addr address) string {
	var b strings.Builder
	b.WriteString("# Author " + md(short(addr)) + "\n\n" + nav())
	a, ok := authors[addr]
	if !ok {
		b.WriteString("This address has not registered a claim.\n")
		return b.String()
	}
	h := runtime.ChainHeight()
	b.WriteString("**Standing:** " + withCommas(a.standing) + " GNOT·blocks · **Held:** " + strconv.Itoa(a.held) + " · **Broken:** " + strconv.Itoa(a.broken) + "\n\n")
	b.WriteString("Standing is the sum, over this author's Held claims, of GNOT at stake multiplied by the blocks it stayed at stake.\n\n")
	b.WriteString(claimHead)
	for k := len(a.claims) - 1; k >= 0; k-- {
		b.WriteString(claimRow(getClaim(a.claims[k]), h))
	}
	return b.String()
}

func renderClaim(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	if err != nil || id == 0 || id > uint64(len(claims)) {
		return "# Claim not found\n\n" + nav()
	}
	rec := claims[id-1]
	h := runtime.ChainHeight()
	src := strings.TrimPrefix(rec.path, runtime.ChainDomain())
	var b strings.Builder
	b.WriteString("# " + md(rec.meta.Title) + "\n\n")
	b.WriteString(badgeImage(id) + "\n\n" + nav())
	b.WriteString("**The claim is its source code.** Read it before you trust it or try to break it: [" + md(rec.path) + "](" + src + "$source)\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| State | " + rec.displayState(h) + " |\n")
	b.WriteString("| Pot | " + gnot(rec.pot) + " GNOT |\n")
	b.WriteString("| Author | " + authorLink(rec.author) + " |\n")
	b.WriteString("| Code under test | " + md(rec.meta.Target) + " |\n")
	b.WriteString("| Input format | " + md(rec.meta.InputFormat) + " |\n")
	if rec.state != Pending {
		b.WriteString("| Opened at block | " + withCommas(rec.openedHeight) + " |\n")
		b.WriteString("| Expires at block | " + withCommas(rec.expiry) + " |\n")
	}
	b.WriteString("| Backers | " + strconv.Itoa(len(rec.backers)) + " |\n")
	b.WriteString("| Commits / failed reveals | " + strconv.Itoa(len(rec.commits)) + " / " + strconv.Itoa(rec.failedTries) + " |\n")
	if rec.claim.PanicsPass() {
		b.WriteString("| Panics | **do not count as breaks** (the author opted out) |\n")
	} else {
		b.WriteString("| Panics | count as breaks |\n")
	}
	b.WriteString("\n## Property\n\n" + md(rec.meta.Property) + "\n\n")
	b.WriteString("## What would break this?\n\n" + md(rec.meta.WhatBreaks) + "\n\n")
	switch rec.state {
	case Broken:
		b.WriteString("## Broken\n\nBroken at block " + withCommas(rec.brokenHeight) + " by " + short(rec.brokenBy) + ", who was paid **" + gnot(rec.payout) + " GNOT**.\n\n")
		b.WriteString("Counterexample:\n\n```\n" + strings.ReplaceAll(rec.brokenInput, "```", "` ` `") + "\n```\n\n")
		b.WriteString("Reason: " + md(rec.brokenReason) + "\n")
	case Held:
		b.WriteString("## Held\n\nExpired unbroken. Every stake was returned at block " + withCommas(rec.heldHeight) + ". The author earned " + withCommas(rec.standing) + " Standing.\n")
	case Open:
		b.WriteString("## Try it\n\nTesting an input is a free read-only query:\n\n```\ngnokey query vm/qeval -data '" + selfPath + ".Try(" + u(id) + ",\"<input>\")'\n```\n")
	case Pending:
		b.WriteString("## Not staked yet\n\nThe author has registered this claim but has not put GNOT behind it. It cannot be broken for money until they do.\n")
	}
	return b.String()
}
