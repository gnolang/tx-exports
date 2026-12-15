package vouchbook

import (
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const repo = "https://github.com/zero-bots/vouchbook"

// Render: "" is the home page; "<g1 address>" or "check?addr=<g1 address>" is a lookup page.
func Render(path string) string {
	if i := strings.Index(path, "addr="); i >= 0 {
		path = path[i+5:]
		if j := strings.IndexByte(path, '&'); j >= 0 {
			path = path[:j]
		}
	}
	path = strings.TrimSpace(path)
	if path != "" {
		if strings.HasPrefix(path, "@") || !address(path).IsValid() {
			if u, _ := users.ResolveAny(strings.TrimPrefix(path, "@")); u != nil {
				return renderAddr(u.Addr())
			}
		}
		return renderAddr(address(path))
	}
	var b strings.Builder
	b.WriteString("# <gno-icon name=\"shield-check\" /> Vouchbook\n\n")
	b.WriteString("## Bots are cheap. Humans who vouch for each other are not.\n\n")
	b.WriteString("An on-chain **web of trust** for Gno.land. Real people vouch for real people, and any realm can ask one question before an airdrop, a vote or a reward: **is this a human?**\n\n")
	b.WriteString("<gno-button href=\"#vouch-for-a-human\" label=\"Vouch for a human\" />\n")
	b.WriteString("<gno-button href=\"#build-on-it\" label=\"Use it in your realm\" variant=\"outline\" />\n\n---\n\n")

	// live stats
	b.WriteString("<gno-columns>\n<gno-frame>\n\n")
	b.WriteString(ufmt.Sprintf("### <gno-icon name=\"users\" /> %d\n\n**Trusted humans**\n\n</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n", trusted.Size()))
	b.WriteString(ufmt.Sprintf("### <gno-icon name=\"lightning\" /> %d\n\n**Vouches made**\n\n</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n", total))
	b.WriteString(ufmt.Sprintf("### <gno-icon name=\"shield\" /> %d\n\n**Seeds of trust**\n\n</gno-frame>\n</gno-columns>\n\n", seeds.Size()))

	// how it works
	b.WriteString("## <gno-icon name=\"rocket\" /> How it works\n\n<gno-columns>\n\n")
	b.WriteString("**1. Seeds start it**\n\nA few addresses already known to be human are the roots of trust.\n\n<gno-columns-sep>\n\n")
	b.WriteString(ufmt.Sprintf("**2. Humans vouch**\n\nEach person has **%d** vouches to give. You can't vouch for yourself, and bots or scripts can't vouch at all.\n\n<gno-columns-sep>\n\n", MaxVouches))
	b.WriteString(ufmt.Sprintf("**3. Trust spreads**\n\n**%d** trusted vouches make you trusted, up to **%d** steps from a seed. Take a vouch back and the trust that depended on it falls away.\n\n</gno-columns>\n\n", Threshold, MaxHops))
	b.WriteString("> [!TIP] Why bot farms lose\n> A ring of 1,000 fresh wallets vouching for each other stays at **zero** trust. Trust only flows from the seeds, so fake accounts have nothing to grow from.\n\n")

	// actions
	b.WriteString("## <gno-icon name=\"check-circle\" /> Vouch for a human\n\nOnly vouch for people you actually know. Your vouches are public.\n\n")
	b.WriteString("<gno-form exec=\"Vouch\">\n  <gno-input name=\"addr\" type=\"text\" placeholder=\"g1… address of a real person you know\" />\n</gno-form>\n\n")
	b.WriteString("## <gno-icon name=\"search\" /> Check an address\n\n")
	b.WriteString("<gno-form path=\"check\">\n  <gno-input name=\"addr\" type=\"text\" placeholder=\"g1… address or @username\" />\n</gno-form>\n\n")

	// leaderboard + recent
	b.WriteString("## <gno-icon name=\"trophy\" /> Top vouchers\n\nPeople who brought the most trusted humans in.\n\n")
	b.WriteString(topVouchers(5))
	b.WriteString("\n## <gno-icon name=\"clock\" /> Latest vouches\n\n")
	if len(recent) == 0 {
		b.WriteString("_No vouches yet. Be the first!_\n")
	} else {
		b.WriteString("| From | | To |\n|---|---|---|\n")
		for i := len(recent) - 1; i >= 0; i-- {
			if p := strings.SplitN(recent[i], " → ", 2); len(p) == 2 {
				b.WriteString("| " + link(address(p[0])) + " | → | " + link(address(p[1])) + " |\n")
			}
		}
	}

	// developers
	b.WriteString("\n## <gno-icon name=\"code-outline\" /> Build on it\n\nGate any action to likely humans with one import:\n\n")
	b.WriteString("```go\nimport \"gno.land" + realmPath() + "\"\n\nif !vouchbook.IsTrusted(caller) {\n    panic(\"humans only\")\n}\n```\n\n")
	b.WriteString("Also available: `Hops(addr)` (distance from a seed) and `Vouchers(addr)`.\n\n")
	b.WriteString("<gno-columns>\n<gno-frame>\n\n**[<gno-icon name=\"chart-bar\" /> Human poll](" + pollPath() + ")**\n\nA live poll only trusted humans can vote in. Built on Vouchbook.\n\n</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	b.WriteString("**[<gno-icon name=\"code\" /> Source code](" + repo + ")**\n\nOpen source, tested with filetests. Made by the ZeroBots developer.\n\n</gno-frame>\n</gno-columns>\n")
	return b.String()
}

func renderAddr(a address) string {
	back := "\n[← Back to Vouchbook](" + realmPath() + ")\n"
	if !a.IsValid() {
		return "# <gno-icon name=\"close-circle\" /> Not an address\n\nPaste a `g1…` address.\n" + back
	}
	out := "# " + name(a) + "\n\n"
	if h := Hops(a); h == 0 {
		out += "> [!SUCCESS] Trusted human\n> A seed: one of the roots of trust.\n\n"
	} else if h > 0 {
		out += ufmt.Sprintf("> [!SUCCESS] Trusted human\n> %d hop(s) from a seed.\n\n", h)
	} else {
		out += ufmt.Sprintf("> [!WARNING] Not trusted yet\n> Needs **%d** trusted people to vouch for this address.\n\n", Threshold)
	}
	out += "`" + a.String() + "`\n\n"
	out += "<gno-button href=\"" + txlink.Call("Vouch", "addr", a.String()) + "\" label=\"I know this person: vouch\" />\n"
	out += "<gno-button href=\"" + txlink.Call("Unvouch", "addr", a.String()) + "\" label=\"Take my vouch back\" variant=\"outline\" />\n\n"
	out += "_Need vouches? Share this page with people who know you._\n\n## Vouched for by\n\n"
	vs := Vouchers(a)
	if len(vs) == 0 {
		out += "_Nobody yet._\n"
	}
	for _, v := range vs {
		mark := ""
		if IsTrusted(v) {
			mark = " <gno-icon name=\"check-circle\" label=\"trusted\" />"
		}
		out += "- " + link(v) + mark + "\n"
	}
	out += "\n## Vouches for\n\n"
	mine := list(given, a)
	if len(mine) == 0 {
		out += "_Nobody yet._\n"
	}
	for _, v := range mine {
		out += "- " + link(v) + "\n"
	}
	return out + back
}

// topVouchers ranks addresses by how many trusted people they vouch for.
func topVouchers(n int) string {
	type row struct {
		a address
		c int
	}
	var rows []row
	given.Iterate("", "", func(k string, v any) bool {
		c := 0
		for _, x := range v.([]address) {
			if IsTrusted(x) {
				c++
			}
		}
		if c > 0 {
			rows = append(rows, row{address(k), c})
		}
		return false
	})
	// shortcut: insertion sort over every voucher; fine for thousands, keep a ranked tree if it grows past that.
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].c > rows[j-1].c; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) == 0 {
		return "_No one yet. Vouch for someone you know and top the board._\n"
	}
	out := "| # | Human | Trusted humans vouched for |\n|---|---|---|\n"
	for i, r := range rows {
		if i == n {
			break
		}
		out += ufmt.Sprintf("| %d | %s | %d |\n", i+1, link(r.a), r.c)
	}
	return out
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// name shows @username from r/sys/users when the address has one.
func name(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return "@" + u.Name()
	}
	return short(a)
}

func link(a address) string { return "[" + name(a) + "](" + realmPath() + ":" + a.String() + ")" }

// Version is the path suffix this code is deployed under; deploy.sh sets it.
const Version = "v3"

func realmPath() string { return "/r/" + deployer.String() + "/vouchbook/" + Version }
func pollPath() string  { return "/r/" + deployer.String() + "/humanpoll/" + Version }
