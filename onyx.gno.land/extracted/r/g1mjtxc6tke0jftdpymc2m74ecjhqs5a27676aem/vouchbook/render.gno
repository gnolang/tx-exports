package vouchbook

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render: "" is the home page, "<g1 address>" is a lookup page.
func Render(path string) string {
	if path != "" {
		return renderAddr(address(path))
	}
	var b strings.Builder
	b.WriteString("# Vouchbook\n\nA human web of trust. Bots are cheap; people who vouch for each other are not.\n\n")
	b.WriteString(ufmt.Sprintf("- **%d** trusted addresses, **%d** seeds, **%d** vouches made\n", trusted.Size(), seeds.Size(), total))
	b.WriteString(ufmt.Sprintf("- You become trusted when **%d** trusted people vouch for you. Each person has **%d** vouches to give.\n", Threshold, MaxVouches))
	b.WriteString("- A ring of new accounts vouching for each other never becomes trusted: trust only flows from the seeds.\n\n")
	b.WriteString("## Use it\n\n- Vouch for someone: call `Vouch(addr)` (the **Actions** link above in gnoweb)\n- Check an address: open `:` followed by the address, e.g. `/r/…/vouchbook:g1…`\n- From your realm: `vouchbook.IsTrusted(addr)`\n\n## Newest vouches\n\n")
	if len(recent) == 0 {
		b.WriteString("_None yet._\n")
	}
	for i := len(recent) - 1; i >= 0; i-- {
		b.WriteString("- " + recent[i] + "\n")
	}
	return b.String()
}

func renderAddr(a address) string {
	if !a.IsValid() {
		return "# Not an address\n\nUse `:g1…` after the realm path."
	}
	status := "**not trusted yet**"
	if h := Hops(a); h == 0 {
		status = "**trusted** (seed)"
	} else if h > 0 {
		status = ufmt.Sprintf("**trusted**, %d hop(s) from a seed", h)
	}
	out := ufmt.Sprintf("# %s\n\nStatus: %s\n\n## Vouched for by\n\n", a.String(), status)
	vs := Vouchers(a)
	if len(vs) == 0 {
		out += "_Nobody yet._\n"
	}
	for _, v := range vs {
		mark := ""
		if IsTrusted(v) {
			mark = " ✓"
		}
		out += "- " + v.String() + mark + "\n"
	}
	return out
}
