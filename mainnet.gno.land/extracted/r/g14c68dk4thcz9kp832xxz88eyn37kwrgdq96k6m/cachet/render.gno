package cachet

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// WebApp is where the email flows live (parsing an .eml needs a browser).
var WebApp = "https://cachet-dkim.vercel.app"

// SetWebApp updates the web app URL shown in links.
func SetWebApp(cur realm, url string) {
	assertCurrent(cur)
	assertAdmin(cur)
	if !strings.HasPrefix(url, "https://") || strings.ContainsAny(url, " ()[]") {
		panic("invalid url")
	}
	WebApp = strings.TrimRight(url, "/")
}

// Render serves the gnoweb pages:
//
//	""               home: what it is, live stats, recent activity
//	"drop/<id>"      one drop
//	"badge/<addr>"   one address's badge
//	"domain/<name>"  addresses verified at a domain
//	"keys"           the DKIM key registry
//	"docs"           how other realms use Cachet
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "drop" && len(parts) == 2:
		return renderDrop(parts[1])
	case parts[0] == "badge" && len(parts) == 2:
		return renderBadge(parts[1])
	case parts[0] == "domain" && len(parts) == 2:
		return renderDomain(parts[1])
	case parts[0] == "keys":
		return renderKeys()
	case parts[0] == "docs":
		return renderDocs()
	}
	return "# Not found\n\n[Back home](" + realmLink("") + ")\n"
}

func realmLink(sub string) string {
	if sub == "" {
		return "/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
	}
	return "/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet:" + sub
}

func nav() string {
	return "[Home](" + realmLink("") + ") · [Keys](" + realmLink("keys") + ") · [Docs](" + realmLink("docs") +
		") · [Web app](" + WebApp + ")\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Cachet\n\n")
	b.WriteString("**Send GNOT to any email address, and gate any realm by a real internet domain.**\n\n")
	b.WriteString("Every email you send is already signed by your provider (DKIM). Cachet checks that signature ")
	b.WriteString("*inside GnoVM*: RSA through `crypto/modexp`, Ed25519 natively. No attester bot, no oracle, no backend.\n\n")
	b.WriteString(nav())

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Send** GNOT to `friend@example.com`. Only a salted hash of the address goes on chain; the salt rides in the claim link.\n")
	b.WriteString("2. **Prove** the mailbox: send an email from it (Bcc to another inbox you own) with the subject `cachet:<your g1 address>` and drop the `.eml` into the web app. Only the signed headers are sent; the body never leaves your browser.\n")
	b.WriteString("3. **Claim** the drop, or a **domain badge** that any realm can check with `cachet.HasDomain(addr, \"mit.edu\")`.\n\n")

	b.WriteString("## Live\n\n")
	b.WriteString("| Drops | Claimed | GNOT sent | Badges | Domains | Keys |\n|---|---|---|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| %d | %d | %s | %d | %d | %d |\n\n",
		stats.Drops, stats.DropsClaimed, gnot(stats.UgnotSent), badges.Size(), byDomain.Size(), keys.Size()))

	if len(feed) > 0 {
		b.WriteString("## Recent\n\n")
		for i := len(feed) - 1; i >= 0 && i >= len(feed)-10; i-- {
			a := feed[i]
			b.WriteString("- " + a.Text + " · " + ago(a.Time) + "\n")
		}
		b.WriteString("\n")
	}

	if byDomain.Size() > 0 {
		b.WriteString("## Domains\n\n")
		byDomain.Iterate("", "", func(d string, v any) bool {
			n := v.(*avl.Tree).Size()
			b.WriteString("[@" + d + "](" + realmLink("domain/"+d) + ") (" + strconv.Itoa(n) + ") · ")
			return false
		})
		b.WriteString("\n\n")
	}

	b.WriteString("## Try it\n\n")
	b.WriteString("- [Send GNOT to an email](" + WebApp + "/send)\n")
	b.WriteString("- [Get a domain badge](" + WebApp + "/badge)\n")
	b.WriteString("- [Verify any .eml (free)](" + WebApp + "/verify)\n")
	return b.String()
}

func ago(t int64) string {
	d := now() - t
	switch {
	case d < 60:
		return "just now"
	case d < 3600:
		return strconv.FormatInt(d/60, 10) + " min ago"
	case d < 86400:
		return strconv.FormatInt(d/3600, 10) + " h ago"
	}
	return strconv.FormatInt(d/86400, 10) + " d ago"
}

func date(t int64) string {
	if t == 0 {
		return "—"
	}
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func renderDrop(idStr string) string {
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		return "# Drop not found\n"
	}
	d := getDrop(id)
	if d == nil {
		return "# Drop not found\n\n" + nav()
	}
	var b strings.Builder
	b.WriteString("# Drop #" + idStr + "\n\n" + nav())
	b.WriteString(svgImage("envelope", envelopeSVG(gnot(d.Amount), d.Status)) + "\n\n")
	if d.Memo != "" {
		b.WriteString("> " + md(strings.ReplaceAll(d.Memo, "\n", " ")) + "\n\n")
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Amount | " + gnot(d.Amount) + " |\n")
	b.WriteString("| Status | **" + d.Status + "** |\n")
	b.WriteString("| From | " + d.Sender.String() + " |\n")
	b.WriteString("| Created | " + date(d.CreatedAt) + " |\n")
	b.WriteString("| Expires | " + date(d.ExpiresAt) + " |\n")
	b.WriteString("| Commitment | `" + d.Commitment + "` |\n")
	if d.Status == DropClaimed {
		b.WriteString("| Claimed by | [" + d.ClaimedBy.String() + "](" + realmLink("badge/"+d.ClaimedBy.String()) + ") via @" + d.Domain + " |\n")
	}
	b.WriteString("\nThe recipient's email address is not on chain, only a salted hash of it.\n")
	if d.Status == DropOpen {
		b.WriteString("\nGot the claim link? Open it in the [web app](" + WebApp + "/claim/" + idStr + ").\n")
		if now() > d.ExpiresAt {
			b.WriteString("\nExpired: the sender can [refund it](" + txlink.Call("RefundDrop", "id", idStr) + ").\n")
		}
	}
	return b.String()
}

func renderBadge(addrStr string) string {
	addr := address(addrStr)
	bd := getBadge(addr)
	var b strings.Builder
	b.WriteString("# Badge\n\n" + nav())
	if bd == nil {
		b.WriteString("`" + addrStr + "` has no badge yet. [Get one](" + WebApp + "/badge).\n")
		return b.String()
	}
	b.WriteString(svgImage("@"+bd.Domain, sealSVG("@"+bd.Domain, shortAddr(addr), bd.Tier)) + "\n\n")
	b.WriteString("`" + addrStr + "` controls a mailbox at **@" + bd.Domain + "**.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Domain | [@" + bd.Domain + "](" + realmLink("domain/"+bd.Domain) + ") |\n")
	b.WriteString("| Key | `" + bd.KeyRef + "` (" + bd.Tier + ") |\n")
	b.WriteString("| Claimed | " + date(bd.ClaimedAt) + " |\n")
	b.WriteString("| Email signed | " + date(bd.EmailTime) + " |\n")
	return b.String()
}

// md escapes user text (memos, URL paths) so gnoweb shows it as plain text:
// no links, images or headings that the realm did not write.
func md(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func renderDomain(domain string) string {
	domain = strings.ToLower(domain)
	var b strings.Builder
	b.WriteString("# @" + md(domain) + "\n\n" + nav())
	set, ok := byDomain.Get(domain).(*avl.Tree)
	if !ok {
		b.WriteString("No verified addresses yet.\n")
		return b.String()
	}
	b.WriteString(strconv.Itoa(set.Size()) + " verified address(es):\n\n")
	set.IterateByOffset(0, 100, func(a string, _ any) bool {
		b.WriteString("- [" + a + "](" + realmLink("badge/"+a) + ")\n")
		return false
	})
	return b.String()
}

func renderKeys() string {
	var b strings.Builder
	b.WriteString("# DKIM key registry\n\n" + nav())
	b.WriteString("Every verification looks up `d=` and `s=` here. Tiers: **seeded** (copied from public DNS by the admin), ")
	b.WriteString("**witnessed** (proposed with a 1 GNOT bond and unchallenged for 24 h), **dnssec** (proven from the DNS root, planned). ")
	b.WriteString("Check any key yourself with its `dig` command.\n\n")
	b.WriteString("| Key | Tier | Status | Type | Uses | Check |\n|---|---|---|---|---|---|\n")
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*KeyEntry)
		b.WriteString("| `" + keyID(k.Domain, k.Selector) + "` | " + k.Tier + " | " + k.Status + " | " +
			k.keyType + "-" + strconv.Itoa(k.bits) + " | " + strconv.Itoa(k.Uses) + " | `" + k.DigCommand() + "` |\n")
		return false
	})
	b.WriteString("\n## Add a key\n\n")
	b.WriteString("Propose a provider's key with a 1 GNOT bond: [ProposeKey](" +
		txlink.NewLink("ProposeKey").AddArgs("domain", "", "selector", "", "txt", "").SetSend("1000000ugnot").URL() + "). ")
	b.WriteString("The [web app](" + WebApp + "/keys) fills it in from DNS for you.\n")
	return b.String()
}

func renderDocs() string {
	var b strings.Builder
	b.WriteString("# Use Cachet from your realm\n\n" + nav())
	b.WriteString("Gate anything by email domain in two lines:\n\n")
	b.WriteString("```go\nimport \"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet\"\n\n")
	b.WriteString("func Join(cur realm) {\n\tcaller := cur.Previous().Address()\n")
	b.WriteString("\tif !cachet.HasDomain(caller, \"mit.edu\") {\n\t\tpanic(\"MIT only\")\n\t}\n\t// ...\n}\n```\n\n")
	b.WriteString("| Function | Returns |\n|---|---|\n")
	b.WriteString("| `HasDomain(addr, \"mit.edu\")` | badge at mit.edu or a subdomain |\n")
	b.WriteString("| `HasDomainSuffix(addr, \".edu\")` | badge domain ends with .edu |\n")
	b.WriteString("| `DomainOf(addr)` | the verified domain, or \"\" |\n")
	b.WriteString("| `BadgeTier(addr)` | \"seeded\", \"witnessed\" or \"dnssec\" |\n")
	b.WriteString("| `BadgeSince(addr)` | unix time of the claim |\n")
	b.WriteString("| `BadgeMailbox(addr)` | opaque mailbox ID: rate-limit per person, not per address |\n")
	b.WriteString("| `DomainCount(\"mit.edu\")` | how many addresses hold that domain |\n")
	b.WriteString("| `KeyTier(\"gmail.com/20260707\")` | tier of an active key, as `VerifyHeaders` names it |\n")
	b.WriteString("| `VerifyHeaders(headers)` | check any DKIM header block, no state change |\n\n")
	b.WriteString("Want the verifier alone? Import the pure package `gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim` ")
	b.WriteString("and call `dkim.Verify(headers, lookup)` with your own key lookup.\n\n")
	b.WriteString("## What a badge proves\n\n")
	b.WriteString("The holder could send mail from a mailbox at that domain within 30 days before claiming, with a subject naming their address. ")
	b.WriteString("One mailbox backs one address at a time (`+tags` and Gmail dots count as the same mailbox). ")
	b.WriteString("For open providers such as gmail.com a badge says little; for organisation domains it says a lot.\n")
	return b.String()
}
