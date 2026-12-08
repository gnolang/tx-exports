package bell

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb pages:
//
//	""            home: what Bellcote is, totals, how to start
//	"u/<address>" one user's inbox, allowed realms and watches
//	"senders"     every realm that has sent notices, with read rates
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "senders":
		return renderSenders()
	case strings.HasPrefix(path, "u/"):
		return renderUser(strings.TrimPrefix(path, "u/"))
	}
	return "# Not found\n\n[Back to Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0)\n"
}

func renderHome() string {
	posted, read, active, realms := Stats()
	var b strings.Builder
	b.WriteString("# Bellcote\n\n")
	b.WriteString("Gno.land rings when it's your turn. Bellcote tells you when something on chain needs you, by Telegram, Discord or the inbox on this page.\n\n")
	b.WriteString("| Notices sent | Notices read | Active watches | Sending realms |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| %d | %d | %d | %d |\n\n", posted, read, active, realms))
	b.WriteString("## Start\n\n")
	b.WriteString("1. Open your inbox: `/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0:u/<your address>`.\n")
	b.WriteString("2. Watch a realm you use: call `AddWatch(pkgPath, eventType, attrKey)`. Set `attrKey` to the event field that holds your address, for example `recipient`.\n")
	b.WriteString("3. Let a realm message you directly: call `Allow(pkgPath)`.\n")
	b.WriteString("4. Link Telegram: ask the bot for a code, then call `LinkChannel(sha256(code))`.\n\n")
	b.WriteString("## For realm authors\n\n")
	b.WriteString("Send a notice from any crossing function:\n\n")
	b.WriteString("```go\nimport bell \"gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0\"\n\nbell.Post(cross(cur), to, \"claim\", \"Your claim on quest #12 was approved\", \"/r/acme/quests:12\")\n```\n\n")
	b.WriteString("The sender is read from the VM, so no realm can post as another. A refused notice returns an error and never breaks your transaction.\n\n")
	b.WriteString("[Sending realms](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0:senders)\n")
	return b.String()
}

func renderUser(addrStr string) string {
	user := address(addrStr)
	if !user.IsValid() {
		return "# Invalid address\n\n[Back to Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0)\n"
	}
	acc := findAccount(user)
	var b strings.Builder
	b.WriteString("# Inbox for " + sanitize.InlineCode(addrStr) + "\n\n")
	b.WriteString(ufmt.Sprintf("%d unread\n\n", UnreadCount(user)))

	b.WriteString("## Notices\n\n")
	if acc == nil || len(acc.inbox) == 0 {
		b.WriteString("No notices yet.\n\n")
	} else {
		b.WriteString("| # | From | Kind | Title | Block | Read |\n| --- | --- | --- | --- | --- | --- |\n")
		acc.newestFirst(func(n notice) {
			title := sanitize.TableCell(n.title)
			if n.link != "" {
				title = "[" + title + "](" + n.link + ")"
			}
			read := "no"
			if n.read {
				read = "yes"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %d | %s |\n",
				n.id, sanitize.TableCell(n.from), sanitize.TableCell(n.kind), title, n.height, read))
		})
		b.WriteString("\n")
	}

	b.WriteString("## Realms allowed to message you\n\n")
	if acc != nil && len(acc.allowed) > 0 {
		for _, a := range acc.allowed {
			b.WriteString("- " + sanitize.InlineCode(a.sender) + "\n")
		}
		b.WriteString("\n")
	} else {
		b.WriteString("None yet. Call `Allow(pkgPath)` to let a realm message you.\n\n")
	}

	b.WriteString("## Watches\n\n")
	if acc != nil && len(acc.watches) > 0 {
		b.WriteString("| # | Realm | Event | Matches when |\n| --- | --- | --- | --- |\n")
		for _, w := range acc.watches {
			when := "every event of this type"
			if w.AttrKey != "" {
				when = sanitize.TableCell(w.AttrKey) + " is you"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s |\n",
				w.ID, sanitize.TableCell(w.PkgPath), sanitize.TableCell(w.EventType), when))
		}
		b.WriteString("\n")
	} else {
		b.WriteString("None yet. Call `AddWatch(pkgPath, eventType, attrKey)`.\n\n")
	}

	linked := "not linked"
	if IsLinked(user) {
		linked = "link requested on chain"
	}
	b.WriteString("Chat link: " + linked + "\n")
	return b.String()
}

func renderSenders() string {
	var b strings.Builder
	b.WriteString("# Sending realms\n\n")
	if senders.Size() == 0 {
		b.WriteString("No realm has sent a notice yet.\n")
		return b.String()
	}
	b.WriteString("| Realm | Sent | Read | Read rate |\n| --- | --- | --- | --- |\n")
	senders.Iterate("", "", func(from string, v any) bool {
		s := v.(*senderStats)
		rate := "-"
		if s.sent > 0 {
			rate = strconv.FormatUint(s.delivered*100/s.sent, 10) + "%"
		}
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %s |\n",
			sanitize.TableCell(from), s.sent, s.delivered, rate))
		return false
	})
	return b.String()
}
