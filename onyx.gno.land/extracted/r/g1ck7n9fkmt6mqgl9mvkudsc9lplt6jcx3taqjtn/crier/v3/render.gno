package crier

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

// Render serves three pages on gnoweb:
//
//	""                 overview, stats and how to integrate
//	"inbox/<addr|name>" one address's inbox, newest first
//	"n/<addr>/<id>"    a single notice
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "inbox/"):
		return renderInbox(strings.TrimPrefix(path, "inbox/"))
	case strings.HasPrefix(path, "n/"):
		parts := strings.Split(strings.TrimPrefix(path, "n/"), "/")
		if len(parts) != 2 {
			return "# Not found\n"
		}
		addr, _ := resolve(parts[0])
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if addr == "" || err != nil {
			return "# Not found\n"
		}
		n := Get(addr, id)
		if n == nil {
			return "# Dismissed or never sent\n\nNotice #" + strconv.FormatUint(id, 10) + " is not in any inbox.\n"
		}
		return "# Notice #" + strconv.FormatUint(id, 10) + "\n\n" + renderNotice(n, false)
	}
	return "# Not found\n"
}

func selfLink() string {
	return notice.LinkFromPkgPath(unsafe.CurrentRealm().PkgPath())
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Crier\n\n")
	b.WriteString("A shared inbox for Gno.land. Any realm can leave a notice for any address. ")
	b.WriteString("The sender is read from the VM, so it cannot be faked. ")
	b.WriteString("Dismissing a notice frees its storage, and the chain refunds that deposit to you.\n\n")

	b.WriteString("<gno-columns>\n")
	stat(&b, "Notices sent", totalSent)
	b.WriteString("|||\n")
	stat(&b, "In inboxes now", live)
	b.WriteString("|||\n")
	stat(&b, "Dismissed", totalGone)
	b.WriteString("|||\n")
	stat(&b, "Senders", senders.Size())
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Open your inbox\n\n")
	b.WriteString("Go to `" + selfLink() + ":inbox/<your address or name>`.\n\n")

	b.WriteString("## Send a notice from your realm\n\n")
	b.WriteString("```go\nimport \"" + unsafe.CurrentRealm().PkgPath() + "\"\n\n")
	b.WriteString("// inside a crossing function of your realm:\n")
	b.WriteString("crier.Notify(cross(cur), hunter, \"action\", \"Your quest #4 was approved\", \"\", \"/r/you/questboard:q/4\")\n```\n\n")
	b.WriteString("Kinds: `action`, `payment`, `governance`, `info`. Links must stay on chain (`/r/...`). ")
	b.WriteString("A recipient who mutes you makes `Notify` return 0; it never fails your transaction.\n\n")

	if senders.Size() > 0 {
		b.WriteString("## Senders\n\n| Sender | Sent | Dismissed | Dropped |\n|---|---|---|---|\n")
		senders.Iterate("", "", func(k string, v any) bool {
			st := v.(*senderStats)
			b.WriteString("| " + senderBadge(k, isRealm(k)) + " | " +
				strconv.Itoa(st.sent) + " | " + strconv.Itoa(st.dismissed) + " | " + strconv.Itoa(st.dropped) + " |\n")
			return false
		})
	}
	return b.String()
}

func stat(b *strings.Builder, label string, n int) {
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("### " + strconv.Itoa(n) + "\n\n" + label + "\n\n")
	b.WriteString("</gno-frame>\n")
}

func renderInbox(who string) string {
	addr, label := resolve(who)
	if addr == "" {
		return "# Unknown address\n\n`" + notice.EscapeMarkdown(who) + "` is not an address or a registered name.\n"
	}
	var b strings.Builder
	b.WriteString("# Inbox of " + label + "\n\n")
	ib := inboxOf(addr, false)
	if ib == nil || len(ib.items) == 0 {
		b.WriteString("> [!TIP] Nothing here\n> No notices. Realms that call `crier.Notify` for this address will show up here.\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("%d unread · %d received · %d dismissed", len(ib.items), ib.received, ib.cleared))
	if ib.channel != "" {
		b.WriteString(" · delivery bound")
	}
	b.WriteString("\n\n")
	b.WriteString("<gno-button href=\"" + txlink.Call("DismissAll") + "\" label=\"Dismiss all and collect deposits\" variant=\"outline\" />\n\n")

	for i := len(ib.items) - 1; i >= 0 && i >= len(ib.items)-PageSize; i-- {
		b.WriteString(renderNotice(decode(addr, ib.items[i]), true))
	}
	if len(ib.items) > PageSize {
		b.WriteString(ufmt.Sprintf("\n%d older notices not shown. Dismiss some to see them.\n", len(ib.items)-PageSize))
	}
	return b.String()
}

func renderNotice(n *Notice, withForm bool) string {
	var b strings.Builder
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("> [!" + alertKind(n.Kind) + "] " + kindLabel(n.Kind) + "\n")
	b.WriteString("> **" + notice.EscapeMarkdown(n.Title) + "**\n\n")
	if n.Body != "" {
		b.WriteString(notice.EscapeMarkdown(n.Body) + "\n\n")
	}
	b.WriteString("From " + senderBadge(n.From, n.FromCode) + " · block " + strconv.FormatInt(n.Height, 10) +
		" · [#" + strconv.FormatUint(n.ID, 10) + "](" + selfLink() + ":n/" + n.To.String() + "/" + strconv.FormatUint(n.ID, 10) + ")\n\n")
	if n.Link != "" {
		b.WriteString("<gno-button href=\"" + n.Link + "\" label=\"Open\" />\n\n")
	}
	if withForm {
		b.WriteString("<gno-form exec=\"Dismiss\">\n")
		b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + strconv.FormatUint(n.ID, 10) + "\" readonly=\"true\" />\n")
		b.WriteString("</gno-form>\n\n")
	}
	b.WriteString("</gno-frame>\n\n")
	return b.String()
}

func alertKind(k notice.Kind) string {
	switch k {
	case notice.Action:
		return "WARNING"
	case notice.Payment:
		return "SUCCESS"
	case notice.Governance:
		return "NOTE"
	}
	return "INFO"
}

func kindLabel(k notice.Kind) string {
	switch k {
	case notice.Action:
		return "Action needed"
	case notice.Payment:
		return "Payment"
	case notice.Governance:
		return "Governance"
	}
	return "Info"
}

// official namespaces, the same family gnoweb treats as the team's own.
var officialPrefixes = []string{
	"gno.land/r/gnoland/",
	"gno.land/r/sys/",
	"gno.land/r/gov/",
	"gno.land/r/gnops/",
}

// senderBadge shows who sent a notice, and how much to trust it:
// official realm, a realm under a registered name, a community realm under a
// raw address, or a wallet.
func senderBadge(from string, fromCode bool) string {
	if !fromCode {
		_, label := resolve(from)
		return "wallet " + label
	}
	link := "[" + notice.EscapeMarkdown(from) + "](" + notice.LinkFromPkgPath(from) + ")"
	for _, p := range officialPrefixes {
		if strings.HasPrefix(from, p) {
			return link + " (official realm)"
		}
	}
	ns := namespaceOf(from)
	if ns == "" {
		return link + " (community realm)"
	}
	if a := address(ns); a.IsValid() {
		if u := users.ResolveAddress(a); u != nil {
			return link + " (community realm by @" + u.Name() + ")"
		}
		return link + " (community realm)"
	}
	if u, _ := users.ResolveName(ns); u != nil {
		return link + " (community realm by @" + u.Name() + ")"
	}
	return link + " (community realm)"
}

// namespaceOf("gno.land/r/foo/bar") == "foo"
func namespaceOf(pkgPath string) string {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 {
		return ""
	}
	return parts[2]
}

// resolve accepts a g1 address, "@name" or "name", and returns the address
// with a display label.
func resolve(who string) (address, string) {
	who = strings.TrimPrefix(strings.TrimSpace(who), "@")
	if a := address(who); a.IsValid() {
		if u := users.ResolveAddress(a); u != nil {
			return a, "@" + u.Name()
		}
		return a, "`" + short(who) + "`"
	}
	if u, _ := users.ResolveName(who); u != nil {
		return u.Addr(), "@" + u.Name()
	}
	return "", ""
}

func short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
