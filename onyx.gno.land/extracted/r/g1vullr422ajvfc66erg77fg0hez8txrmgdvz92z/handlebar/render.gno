package handlebar

import (
	"encoding/base64"
	"strings"

	"gno.land/p/g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z/handle"
	"gno.land/p/nt/ufmt/v0"
)

const (
	realmPath = "/r/g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z/handlebar"
	pkgPath   = "gno.land" + realmPath

	// GitHubVerifyRepo is where GitHub accounts open their "link" issue.
	GitHubVerifyRepo = "https://github.com/rimurut12x-droid/handlebar"
)

// Render serves the gnoweb pages:
//
//	""                 home
//	"github/alice"     a handle (also accepts "alice@github")
//	"g1..."            an address
//	"attesters"        who may attest which provider
func Render(path string) string {
	path = strings.Trim(path, "/ ")
	switch {
	case path == "":
		return renderHome()
	case path == "attesters":
		return renderAttesters()
	case strings.HasPrefix(path, "g1"):
		return renderAddress(address(path))
	case strings.Contains(path, "/"):
		parts := strings.SplitN(path, "/", 2)
		return renderHandle(parts[1] + "@" + parts[0])
	case strings.Contains(path, "@"):
		return renderHandle(path)
	}
	return "# Not found\n\n[Back to Handlebar](" + realmPath + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Handlebar\n\n")
	b.WriteString("**Your GitHub account, linked to your Gno address.** One link, verified by both sides, readable by every realm.\n\n")
	b.WriteString(ufmt.Sprintf("**%d** live links · providers: `github` (live) · `x`, `discord` (parsing ready, attester wanted)\n\n", links.Size()))

	b.WriteString("## Link your GitHub in two steps\n\n")
	b.WriteString("1. **Claim it on-chain.** [Claim a handle](" + realmPath + "$help&func=Claim&id=) and enter `yourname@github`. Signing proves you control the address.\n")
	b.WriteString("2. **Prove it on GitHub.** Open your handle page, for example `" + realmPath + ":github/yourname`, and click the prefilled issue link. ")
	b.WriteString("The issue is titled `link <your address>`; GitHub vouches for who opened it, and a public GitHub Action writes the link on-chain within a minute.\n\n")
	b.WriteString("The attester can only confirm claims you made yourself. Every link keeps the GitHub user id and a public proof URL, so anyone can re-check it.\n\n")

	b.WriteString("## Look up\n\n")
	b.WriteString("- A handle: `" + realmPath + ":github/<name>`\n")
	b.WriteString("- An address: `" + realmPath + ":<g1 address>`\n")
	b.WriteString("- [Attesters](" + realmPath + ":attesters)\n\n")

	b.WriteString("## Recent activity\n\n")
	if len(activity) == 0 {
		b.WriteString("_Nothing yet. Be the first._\n\n")
	} else {
		b.WriteString("| Block | Event | Handle | Address |\n|---|---|---|---|\n")
		n := 0
		for i := len(activity) - 1; i >= 0 && n < 12; i-- {
			a := activity[i]
			h := handle.MustParse(a.Handle)
			b.WriteString(ufmt.Sprintf("| %d | %s | [%s](%s:%s) | [%s](%s:%s) |\n",
				a.Height, a.Kind, a.Handle, realmPath, h.Provider+"/"+h.Name, short(a.Addr), realmPath, a.Addr.String()))
			n++
		}
		b.WriteString("\n")
	}

	b.WriteString("## For realm developers\n\n")
	b.WriteString("```go\nimport \"" + pkgPath + "\"\n\n")
	b.WriteString("addr := handlebar.Resolve(\"alice@github\")       // \"\" if not linked\n")
	b.WriteString("name := handlebar.HandleOf(addr, \"github\")       // \"alice@github\"\n")
	b.WriteString("label := handlebar.Display(addr)                 // handle, or the address\n```\n\n")
	b.WriteString("Parsing and validation live in a stateless package anyone can import: `gno.land/p/g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z/handle`.\n")
	return b.String()
}

func renderHandle(id string) string {
	h, err := handle.Parse(id)
	if err != nil {
		return "# Invalid handle\n\n`" + escape(id) + "`: " + err.Error() + "\n\n[Back](" + realmPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# " + h.String() + "\n\n")
	l := getLink(h)
	if l != nil {
		b.WriteString(card(l) + "\n\n")
		b.WriteString("| | |\n|---|---|\n")
		b.WriteString("| Address | [" + l.Addr.String() + "](" + realmPath + ":" + l.Addr.String() + ") |\n")
		if h.Provider == handle.GitHub {
			b.WriteString("| GitHub | [github.com/" + h.Name + "](https://github.com/" + h.Name + ") (user id " + l.ExtID + ") |\n")
		} else {
			b.WriteString("| Account id | " + l.ExtID + " |\n")
		}
		b.WriteString("| Proof | [" + l.Proof + "](" + l.Proof + ") |\n")
		b.WriteString(ufmt.Sprintf("| Verified at block | %d |\n", l.Height))
		b.WriteString("| Attester | " + l.Attester.String() + " |\n\n")
		b.WriteString("Owner of this address? [Unlink](" + realmPath + "$help&func=Unlink&id=" + h.String() + ")\n\n")
	} else {
		b.WriteString("Not linked yet.\n\n")
		b.WriteString("[Claim " + h.String() + "](" + realmPath + "$help&func=Claim&id=" + h.String() + ")\n\n")
	}

	open := openClaims(h)
	if len(open) > 0 {
		b.WriteString("## Open claims\n\n")
		b.WriteString("Each address below asked to be linked to this handle. Only the owner of the account can finish one.\n\n")
		for _, c := range open {
			line := "- " + c.Addr.String() + ufmt.Sprintf(" (block %d)", c.Height)
			if h.Provider == handle.GitHub {
				line += " · [open the link issue](" + GitHubVerifyRepo + "/issues/new?title=link%20" + c.Addr.String() + ")"
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Back to Handlebar](" + realmPath + ")\n")
	return b.String()
}

func renderAddress(addr address) string {
	if !addr.IsValid() {
		return "# Invalid address\n\n[Back](" + realmPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# " + addr.String() + "\n\n")
	t := addrTree(addr, false)
	if t == nil {
		b.WriteString("No linked accounts.\n\n")
	} else {
		t.Iterate("", "", func(_ string, v any) bool {
			l := v.(*Link)
			b.WriteString(card(l) + "\n\n")
			b.WriteString("- [" + l.Handle.String() + "](" + realmPath + ":" + l.Handle.Provider + "/" + l.Handle.Name + ")\n\n")
			return false
		})
	}
	b.WriteString("[Back to Handlebar](" + realmPath + ")\n")
	return b.String()
}

func renderAttesters() string {
	var b strings.Builder
	b.WriteString("# Attesters\n\n")
	b.WriteString("An attester checks the off-chain proof and confirms a claim. It can never link an address that did not claim the handle first.\n\n")
	b.WriteString("| Provider | Address |\n|---|---|\n")
	attesters.Iterate("", "", func(k string, _ any) bool {
		parts := strings.SplitN(k, "|", 2)
		b.WriteString("| " + parts[0] + " | " + parts[1] + " |\n")
		return false
	})
	b.WriteString("\nAdmin: " + admin.Owner().String() + "\n\n[Back to Handlebar](" + realmPath + ")\n")
	return b.String()
}

func openClaims(h handle.Handle) []*PendingClaim {
	out := []*PendingClaim{}
	prefix := h.Key() + "|"
	claims.Iterate(prefix, prefix+"~", func(_ string, v any) bool {
		c := v.(*PendingClaim)
		if HasOpenClaim(h.String(), c.Addr) {
			out = append(out, c)
		}
		return false
	})
	return out
}

// card draws a shareable SVG badge for a link.
func card(l *Link) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="520" height="132" viewBox="0 0 520 132">` +
		`<rect width="520" height="132" rx="14" fill="#14110f"/>` +
		`<rect x="1" y="1" width="518" height="130" rx="13" fill="none" stroke="#d4a24c" stroke-width="2"/>` +
		`<circle cx="52" cy="66" r="26" fill="#d4a24c"/>` +
		`<path d="M40 66 l9 9 l17 -19" stroke="#14110f" stroke-width="5" fill="none" stroke-linecap="round" stroke-linejoin="round"/>` +
		`<text x="96" y="52" font-family="monospace" font-size="24" font-weight="bold" fill="#f3e9d8">` + l.Handle.String() + `</text>` +
		`<text x="96" y="80" font-family="monospace" font-size="13" fill="#bfb3a1">` + l.Addr.String() + `</text>` +
		ufmt.Sprintf(`<text x="96" y="106" font-family="sans-serif" font-size="12" fill="#d4a24c">verified on gno.land · block %d · Handlebar</text>`, l.Height) +
		`</svg>`
	return "![" + l.Handle.String() + " verified](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escape keeps user-typed paths from injecting markdown.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '`', '[', ']', '(', ')', '<', '>', '*', '_', '|', '\n', '\r':
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
	}
	out := b.String()
	if len(out) > 64 {
		out = out[:64]
	}
	return out
}
