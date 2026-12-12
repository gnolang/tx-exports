package sidequest

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used when the realm is rendered outside a realm frame, such as
// from a unit test helper. On chain the path comes from the frame.
const fallbackPath = "gno.land/r/simsue/bounty"

func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

// Render is the board: "" lists the bounties, "bounty/<id>" is one bounty.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case strings.HasPrefix(path, "bounty/"):
		id, ok := parseID(strings.TrimPrefix(path, "bounty/"))
		if !ok || id > len(bounties) {
			return "# Not found\n\nNo bounty lives at this path.\n"
		}
		return renderBounty(bounties[id-1])
	}
	return "# Not found\n\nNo page lives at this path.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Sidequest\n\n")
	b.WriteString("A bounty board where the reward is already on the chain. Anyone posts one by attaching ")
	b.WriteString("the GNOT; anyone claims it with a note and a hash of what they delivered; the poster or ")
	b.WriteString("the reviewer named at posting accepts one claim and the payment is that same transaction.\n\n")
	b.WriteString("Post with `Post(title, memo, reviewer)` and the reward attached; claim with ")
	b.WriteString("`ClaimBounty(id, sha256, note)`; award with `Award(id, claimIndex, note)`; cancel with ")
	b.WriteString("`Cancel(id, reason)`.\n\n")
	if len(bounties) == 0 {
		b.WriteString("_No bounties yet._\n")
		return b.String()
	}
	b.WriteString("## Bounties\n\n")
	b.WriteString("| id | reward (GNOT) | state | claims | poster | title |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, x := range bounties {
		b.WriteString("| [" + itoa(x.ID) + "](" + selfLink() + ":bounty/" + itoa(x.ID) + ") | ")
		b.WriteString(amountText(x.Amount) + " | " + x.State + " | ")
		b.WriteString(itoa(len(x.Claims)) + " | " + short(x.Poster) + " | " + x.Title + " |\n")
	}
	return b.String()
}

func renderBounty(x *Bounty) string {
	var b strings.Builder
	b.WriteString("# Bounty " + itoa(x.ID) + " - " + x.State + "\n\n")
	b.WriteString("**Reward:** " + amountText(x.Amount) + " GNOT\n\n")
	b.WriteString("**Title:** " + x.Title + "\n\n")
	if x.Memo != "" {
		b.WriteString("**Detail:** " + x.Memo + "\n\n")
	}
	b.WriteString("| role | address |\n| --- | --- |\n")
	b.WriteString("| poster | `" + x.Poster.String() + "` |\n")
	b.WriteString("| reviewer | `" + x.Reviewer.String() + "` |\n\n")
	b.WriteString("**Posted:** " + x.OpenedAt.UTC().Format("2006-01-02 15:04 UTC") + "\n\n")
	if len(x.Claims) == 0 {
		b.WriteString("_No claims yet._\n\n")
	} else {
		b.WriteString("## Claims\n\n")
		b.WriteString("| # | worker | delivered | hash |\n| --- | --- | --- | --- |\n")
		for i, c := range x.Claims {
			b.WriteString("| " + itoa(i+1) + " | " + short(c.Worker) + " | " + c.Note + " | `" + c.Hash + "` |\n")
		}
		b.WriteString("\n")
	}
	if x.State == Open {
		b.WriteString("Claim: `ClaimBounty(" + itoa(x.ID) + ", sha256, note)`. ")
		b.WriteString("Award: `Award(" + itoa(x.ID) + ", n, note)` - poster or reviewer. ")
		b.WriteString("Cancel: `Cancel(" + itoa(x.ID) + ", reason)`.\n")
		return b.String()
	}
	b.WriteString("**Closed:** " + x.ClosedAt.UTC().Format("2006-01-02 15:04 UTC") + "\n\n")
	if x.State == Awarded {
		b.WriteString("**Paid to:** `" + x.Awarded.String() + "`\n\n")
	}
	if x.Reason != "" {
		b.WriteString("**Note:** " + x.Reason + "\n\n")
	}
	return b.String()
}

// amountText writes ugnot as GNOT with at least two decimals.
func amountText(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracText := strconv.FormatInt(frac, 10)
	for len(fracText) < 6 {
		fracText = "0" + fracText
	}
	for len(fracText) > 2 && fracText[len(fracText)-1] == '0' {
		fracText = fracText[:len(fracText)-1]
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fracText
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func itoa(n int) string { return strconv.Itoa(n) }

func parseID(raw string) (int, bool) {
	if raw == "" {
		return 0, false
	}
	for _, c := range raw {
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 0, false
	}
	return n, true
}
