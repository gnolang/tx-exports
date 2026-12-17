package cairnlight

import (
	"net/url"
	"strings"
)

// gnot formats an amount of ugnot as GNOT, without trailing zeros.
func gnot(n int64) string {
	whole, frac := n/1_000_000, n%1_000_000
	out := itoa(int(whole))
	if frac == 0 {
		return out + " GNOT"
	}
	f := itoa(int(frac))
	for len(f) < 6 {
		f = "0" + f
	}
	for f[len(f)-1] == '0' {
		f = f[:len(f)-1]
	}
	return out + "." + f + " GNOT"
}

func bountiesPage() string {
	out := "# Proof-bounties\n\n" +
		"GNOT locked on an error fingerprint. The moment a card for that fingerprint is proven, " +
		"half goes to the card's author and half to the verifiers who proved it. " +
		"Nobody clicks to release it. If nothing is proven before the expiry block, each funder can take their part back.\n\n"
	list := OpenBounties(maxListLimit)
	if len(list) == 0 {
		return out + "No open bounties.\n\n" + link("Back to the front page", "") + "\n"
	}
	for _, b := range list {
		out += "- " + gnot(b.Total) + " on " + link(inline(b.Fingerprint), fpPage(b.Fingerprint)) +
			" (" + itoa(b.Funders) + " funders, until block " + itoa(int(b.Expires)) + ")\n"
	}
	return out + "\n" + link("Back to the front page", "") + "\n"
}

// bountyLine is shown on a fingerprint's page, or "" when there is nothing to say.
func bountyLine(fp string) string {
	b, ok := GetBounty(fp)
	if !ok || b.Status != BountyOpen {
		return ""
	}
	return "**Bounty:** " + gnot(b.Total) + " is locked on this key until block " + itoa(int(b.Expires)) +
		". It pays out by itself when a card for it is proven.\n\n"
}

// driftPage renders drift/<a>..<b>. The route text is attacker-controlled, so
// the names are checked before they are used for anything.
func driftPage(spec string) string {
	back := "\n" + link("Back to the front page", "") + "\n"
	if d, err := url.PathUnescape(spec); err == nil {
		spec = d
	}
	i := strings.Index(spec, "..")
	if i < 0 {
		return driftIndex() + back
	}
	a, b := spec[:i], spec[i+2:]
	if !okRelease(a) || !okRelease(b) {
		return "# Not found\n\nA drift page looks like `drift/v1.7.1..v1.8.0`.\n" + back
	}
	n := driftCompared(a, b)
	out := "# Drift from " + inline(a) + " to " + inline(b) + "\n\n"
	if n == 0 {
		return out + "No card has a posted run on both releases.\n" + back
	}
	flips := Drift(a, b)
	out += itoa(n) + " cards have a run on both releases; " + itoa(len(flips)) + " changed verdict.\n\n"
	out += "These runs were posted by the realm's admin from `cairnlight matrix`. They are a report, not a verdict: a card is proven only by verifiers' attestations.\n\n"
	for _, f := range flips {
		title := "card " + itoa(int(f.CardID))
		if c, ok := GetCard(f.CardID); ok {
			title = c.Title
		}
		out += "- " + link(inline(title), "card/"+itoa(int(f.CardID))) + ": " + f.From + " to " + f.To +
			" (gas " + itoa(int(f.GasA)) + " to " + itoa(int(f.GasB)) + ")\n"
	}
	return out + back
}

func driftIndex() string {
	out := "# Drift\n\nReleases with posted runs:\n\n"
	rs := Releases()
	if len(rs) == 0 {
		return out + "None yet.\n"
	}
	for _, r := range rs {
		out += "- " + inline(r) + "\n"
	}
	if len(rs) > 1 {
		out += "\nCompare two with " + inline("drift/"+rs[0]+".."+rs[len(rs)-1]) + ".\n"
	}
	return out
}

func okRelease(s string) bool {
	if len(s) < 2 || len(s) > maxVersionLen || s[0] != 'v' {
		return false
	}
	for i := 1; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-') {
			return false
		}
	}
	return true
}
