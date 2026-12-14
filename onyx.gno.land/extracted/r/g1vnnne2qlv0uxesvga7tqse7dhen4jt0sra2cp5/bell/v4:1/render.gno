package bell

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// realmPath is this realm's gnoweb path, for links between its pages.
const realmPath = "/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"

// repoURL is where the code and the relay live.
const repoURL = "https://github.com/phoenix-2203/bellcote"

// Render serves the gnoweb pages:
//
//	""            home: what Bellcote is, live totals, how to start
//	"u/<address>" one user's inbox, allowed realms and watches, with actions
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
	return "# Page not found\n\n[← Back to Bellcote](" + realmPath + ")\n"
}

// call links to gnoweb's call form for one of this realm's functions,
// with arguments filled in.
func call(fn string, args ...string) string {
	u := realmPath + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		u += "&" + args[i] + "=" + args[i+1]
	}
	return u
}

func renderHome() string {
	posted, read, active, realms := Stats()
	var b strings.Builder
	b.WriteString("# 🔔 Bellcote\n\n")
	b.WriteString("**Gno.land rings when it's your turn.**\n\n")
	b.WriteString("Bellcote tells you when something on chain needs you: a bounty claimed, an escrow milestone approved, a game challenge. ")
	b.WriteString("Alerts arrive on Telegram or Discord within seconds, and wait for you in an inbox on this page.\n\n")

	b.WriteString("| Notices sent | Notices read | Active watches | Realms sending |\n")
	b.WriteString("| :---: | :---: | :---: | :---: |\n")
	b.WriteString(ufmt.Sprintf("| **%s** | **%s** | **%s** | **%s** |\n\n",
		thousands(int64(posted)), thousands(int64(read)), thousands(int64(active)), thousands(int64(realms))))

	b.WriteString("## Get started\n\n")
	b.WriteString("**1. Link a chat.** Send `/start` to the Bellcote bot on Telegram, or run `/bellcote link` on Discord. Sign the code it gives you; only its hash goes on chain.\n\n")
	b.WriteString("**2. Watch an app you already use.** [Add a watch](" + call("AddWatch") + ") on any realm's event. ")
	b.WriteString("Name the field that holds your address and you'll hear only about events that concern you. ")
	b.WriteString("No change to the app is needed: watch `ChallengeCreated` on tengen with the field `opponent`, and you'll know the moment someone challenges you.\n\n")
	b.WriteString("**3. Let an app message you.** [Allow a realm](" + call("Allow") + ") to send you notices directly. Nothing reaches you until you do.\n\n")
	b.WriteString("Then open your inbox at `" + realmPath + ":u/<your address>`.\n\n")

	b.WriteString("## For realm authors\n\n")
	b.WriteString("Send a notice from any crossing function, in one line:\n\n")
	b.WriteString("```go\nimport bell \"gno.land" + realmPath + "\"\n\n")
	b.WriteString("bell.Post(cross(cur), to, \"claim\", \"Your claim on quest #12 was approved\", \"/r/acme/quests:12\")\n```\n\n")
	b.WriteString("- **Unforgeable.** The sender is read from the VM, so no realm can post as another, and users can't post at all.\n")
	b.WriteString("- **Opt-in and rate-limited on chain.** No realm reaches someone who hasn't allowed it, and limits per realm and per recipient stop floods.\n")
	b.WriteString("- **Never breaks your transaction.** A refused notice returns an error instead of panicking.\n\n")

	b.WriteString("---\n\n")
	b.WriteString("[Sending realms](" + realmPath + ":senders) · [Source and relay](" + repoURL + ")\n")
	return b.String()
}

func renderUser(addrStr string) string {
	user := address(addrStr)
	if !user.IsValid() {
		return "# Not a Gno address\n\n" + sanitize.InlineCode(addrStr) + " isn't a valid address.\n\n[← Back to Bellcote](" + realmPath + ")\n"
	}
	acc := findAccount(user)
	unread := UnreadCount(user)
	var b strings.Builder
	b.WriteString("# 📬 Inbox\n\n")
	b.WriteString(sanitize.InlineCode(addrStr) + "\n\n")

	var watches, allowed int
	if acc != nil {
		watches, allowed = len(acc.watches), len(acc.allowed)
	}
	chat := "not linked"
	if IsLinked(user) {
		chat = "linked"
	}
	b.WriteString(ufmt.Sprintf("**%d unread** · %s · %s · chat %s\n\n",
		unread, plural(watches, "watch", "watches"), plural(allowed, "realm allowed", "realms allowed"), chat))

	b.WriteString("## Notices\n\n")
	if acc == nil || len(acc.inbox) == 0 {
		b.WriteString("Nothing yet. Notices from realms you allow appear here, newest first.\n\n")
	} else {
		b.WriteString("| | Notice | From | Block | |\n| :---: | --- | --- | ---: | --- |\n")
		acc.newestFirst(func(n notice) {
			title := sanitize.TableCell(n.title)
			if n.link != "" {
				title = "[" + title + "](" + n.link + ")"
			}
			if !n.read {
				title = "**" + title + "**"
			}
			if n.kind != "" {
				title += " · " + sanitize.TableCell(n.kind)
			}
			id := strconv.FormatUint(n.id, 10)
			mark, action := "✓", "[Dismiss]("+call("Dismiss", "id", id)+")"
			if !n.read {
				mark = "●"
				action = "[Mark read](" + call("Ack", "id", id) + ") · " + action
			}
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s |\n",
				mark, title, realmLink(n.from), thousands(n.height), action))
		})
		b.WriteString("\n[Mark all read](" + call("AckAll") + ") · [Clear read notices](" + call("ClearRead") + ")\n\n")
		b.WriteString(ufmt.Sprintf("Holds up to %d. Unread notices are never overwritten: when the inbox is full of unread ones, senders are turned away and told why. One realm can keep at most %d unread here, so it can't crowd out the others.\n\n", InboxSize, MaxUnreadPerSender))
	}

	b.WriteString("## Watches\n\n")
	if acc != nil && len(acc.watches) > 0 {
		b.WriteString("| # | App | Event | Alerts you | |\n| ---: | --- | --- | --- | --- |\n")
		for _, w := range acc.watches {
			when := "every time"
			if w.AttrKey != "" {
				when = "when " + sanitize.InlineCode(w.AttrKey) + " is you"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | [Remove](%s) |\n",
				w.ID, realmLink(w.PkgPath), sanitize.InlineCode(w.EventType), when,
				call("RemoveWatch", "id", strconv.FormatUint(w.ID, 10))))
		}
		b.WriteString("\n")
	} else {
		b.WriteString("None yet. A watch alerts you when a realm emits an event, even if that realm has never heard of Bellcote.\n\n")
	}
	b.WriteString("[+ Add a watch](" + call("AddWatch") + ")\n\n")

	b.WriteString("## Realms allowed to message you\n\n")
	if acc != nil && len(acc.allowed) > 0 {
		b.WriteString("| Realm | |\n| --- | --- |\n")
		for _, a := range acc.allowed {
			b.WriteString(ufmt.Sprintf("| %s | [Revoke](%s) |\n", realmLink(a.sender), call("Revoke", "sender", a.sender)))
		}
		b.WriteString("\n")
	} else {
		b.WriteString("None yet. Nothing can message you until you allow it.\n\n")
	}
	b.WriteString("[+ Allow a realm](" + call("Allow") + ")\n\n")

	b.WriteString("---\n\n")
	b.WriteString("[Link a chat](" + call("LinkChannel") + ") · [Unlink chats](" + call("Unlink") + ") · [← Bellcote](" + realmPath + ")\n")
	return b.String()
}

func renderSenders() string {
	var b strings.Builder
	b.WriteString("# 🏛 Sending realms\n\n")
	b.WriteString("Every realm that has sent a notice, and how often recipients read what it sends. A low read rate is a sign of noise.\n\n")
	if senders.Size() == 0 {
		b.WriteString("No realm has sent a notice yet.\n\n")
	} else {
		b.WriteString("| Realm | Sent | Read | Read rate |\n| --- | ---: | ---: | --- |\n")
		senders.Iterate("", "", func(from string, v any) bool {
			s := v.(*senderStats)
			rate := "—"
			if s.sent > 0 {
				pct := s.delivered * 100 / s.sent
				rate = bar(pct) + " " + strconv.FormatUint(pct, 10) + "%"
			}
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s |\n",
				realmLink(from), thousands(int64(s.sent)), thousands(int64(s.delivered)), rate))
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("[← Bellcote](" + realmPath + ")\n")
	return b.String()
}

// realmLink names a realm briefly and links to its page:
// gno.land/r/<address>/tengen/v3 becomes [tengen/v3](/r/<address>/tengen/v3).
func realmLink(pkgPath string) string {
	// A second guard: only a clean path becomes a link target.
	if !strings.HasPrefix(pkgPath, "gno.land/r/") || !validPathChars(pkgPath[len("gno.land/"):]) {
		return sanitize.TableCell(pkgPath)
	}
	short := strings.TrimPrefix(pkgPath, "gno.land/r/")
	if parts := strings.SplitN(short, "/", 2); len(parts) == 2 && len(parts[0]) == 40 && strings.HasPrefix(parts[0], "g1") {
		short = parts[1]
	}
	return "[" + sanitize.TableCell(short) + "](" + strings.TrimPrefix(pkgPath, "gno.land") + ")"
}

// bar draws a ten-step meter for a percentage.
func bar(pct uint64) string {
	if pct > 100 {
		pct = 100
	}
	n := int((pct + 5) / 10)
	return strings.Repeat("▰", n) + strings.Repeat("▱", 10-n)
}

func thousands(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteByte(s[i])
	}
	if neg {
		return "-" + b.String()
	}
	return b.String()
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}
