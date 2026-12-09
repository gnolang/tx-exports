package questboard

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const realmPath = "/r/nym-brieffactory001/questboard"

// Render serves:
//
//	""            the board: open quests sorted by reward, hall of fame, feed
//	"quest/<id>"  one quest with its backers, entries and actions
//	"u/<addr>"    an address's public record
//	"archive"     settled quests
//	"how"         rules
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.ParseUint(path[len("quest/"):], 10, 64)
		if err != nil {
			return notFound()
		}
		return renderQuest(id)
	case strings.HasPrefix(path, "u/"):
		a := address(path[2:])
		if !a.IsValid() {
			return notFound()
		}
		return renderRecord(a)
	case path == "archive":
		return renderArchive()
	case path == "how":
		return renderHow()
	}
	return notFound()
}

func nav() string {
	return "# 🗺️ Questboard\n\n[Board](" + realmPath + ") · [Archive](" + realmPath + ":archive) · [How it works](" + realmPath + ":how)\n\n"
}

func renderHome() string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# 🗺️ Questboard\n\n")
	b.WriteString("*Pin a job. Lock the gold. Pay the hunter who delivers.*\n\n")
	b.WriteString("An on-chain bounty board where every reward sits in escrow inside this realm, anyone can boost a reward, and unpaid quests refund every backer automatically. No middleman, no \"I'll pay you later\".\n\n")
	b.WriteString("<gno-button href=\"" + realmPath + ":how\" label=\"How it works\" variant=\"outline\" /> <gno-button href=\"" + realmPath + "$help&func=Post\" label=\"Post a quest\" /> <gno-button href=\"" + realmPath + ":archive\" label=\"Archive\" variant=\"outline\" />\n\n")

	open := []*Quest{}
	settled := 0
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		st := q.status(h)
		if st == StatusOpen || st == StatusReview {
			open = append(open, q)
		} else {
			settled++
		}
		return false
	})
	// sort open quests by reward, biggest first
	for i := 1; i < len(open); i++ {
		for j := i; j > 0 && open[j].Reward > open[j-1].Reward; j-- {
			open[j], open[j-1] = open[j-1], open[j]
		}
	}

	b.WriteString("| 💰 In escrow | 📜 Active quests | 🏆 Paid to hunters | 🏁 Settled |\n|:---:|:---:|:---:|:---:|\n")
	b.WriteString("| **" + gnot(escrowed) + "** | **" + strconv.Itoa(len(open)) + "** | **" + gnot(paidOut) + "** | **" + strconv.Itoa(settled) + "** |\n\n")

	b.WriteString("## 📌 Active quests\n\n")
	if len(open) == 0 {
		b.WriteString("_The board is empty. Pin the first quest._\n\n")
	} else {
		for _, q := range open {
			b.WriteString(questCard(q, h))
		}
	}

	b.WriteString("## 🏆 Hall of fame\n\n")
	b.WriteString(hallOfFame(5))

	if len(feed) > 0 {
		b.WriteString("## 📣 Tavern gossip\n\n")
		for i := len(feed) - 1; i >= 0; i-- {
			b.WriteString("- " + sanitize.InlineText(feed[i]) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(escrowAudit())
	b.WriteString("\n---\n\nCurrent block: " + i64(h) + " · Built by Brief Factory · [Source](" + realmPath + "$source)\n")
	return b.String()
}

func questCard(q *Quest, h int64) string {
	var b strings.Builder
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("### [#" + u64(q.ID) + " · " + sanitize.InlineText(q.Title) + "](" + realmPath + ":quest/" + u64(q.ID) + ")\n\n")
	b.WriteString("**" + gnot(q.Reward) + "** reward · " + badge(q, h) + " · " + plural(len(q.Subs), "entry", "entries") + " · " + plural(len(q.backerOrder), "backer", "backers") + "\n\n")
	b.WriteString("</gno-frame>\n\n")
	return b.String()
}

func renderQuest(id uint64) string {
	v := quests.Get(idKey(id))
	if v == nil {
		return notFound()
	}
	q := v.(*Quest)
	h := runtime.ChainHeight()
	idS := u64(q.ID)
	st := q.status(h)
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("## #" + idS + " · " + sanitize.InlineText(q.Title) + "\n\n")
	b.WriteString("| Reward | Status | Posted by | Deadline |\n|---|---|---|---|\n")
	b.WriteString("| **" + gnot(q.Reward) + "** | " + badge(q, h) + " | " + who(q.Poster) + " | block " + i64(q.Deadline) + " |\n\n")
	if q.Details != "" {
		b.WriteString("### The job\n\n" + sanitize.Blockquote(q.Details) + "\n\n")
	}

	switch st {
	case StatusAwarded:
		b.WriteString("> [!SUCCESS] Paid\n> " + gnot(q.Reward) + " went to " + q.Winner.String() + " at block " + i64(q.SettledAt) + ".\n\n")
	case StatusExpired:
		b.WriteString("> [!WARNING] Expired\n> No hunter was awarded in time. Every backer was refunded at block " + i64(q.SettledAt) + ".\n\n")
	case StatusCancelled:
		b.WriteString("> [!NOTE] Cancelled\n> The poster withdrew this quest before any entries. Backers were refunded.\n\n")
	case StatusReview:
		b.WriteString("> [!INFO] In review\n> Entries are closed. The poster can award until block " + i64(q.Deadline+ReviewBlocks) + "; after that anyone can expire it and refund the backers.\n\n")
	}

	b.WriteString("### 🗡️ Entries (" + strconv.Itoa(len(q.Subs)) + ")\n\n")
	if len(q.Subs) == 0 {
		b.WriteString("_No entries yet._\n\n")
	} else {
		b.WriteString("| Hunter | Work | Note | Block | |\n|---|---|---|---|---|\n")
		for _, s := range q.Subs {
			act := ""
			if s.Hunter == q.Winner && st == StatusAwarded {
				act = "🏆 winner"
			} else if st == StatusOpen || st == StatusReview {
				act = "[award](" + realmPath + "$help&func=Award&id=" + idS + "&hunter=" + s.Hunter.String() + ")"
			}
			b.WriteString("| " + who(s.Hunter) + " | " + linkCell(s.Link) + " | " + sanitize.TableCell(s.Note) + " | " + i64(s.Height) + " | " + act + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("### 💰 Backers\n\n| Backer | Put in |\n|---|---|\n")
	for _, a := range q.backerOrder {
		b.WriteString("| " + who(a) + " | " + gnot(q.backers.Get(a.String()).(int64)) + " |\n")
	}
	b.WriteString("\n")

	if st == StatusOpen {
		b.WriteString("### Take this quest\n\n")
		b.WriteString("<gno-form exec=\"Submit\">\n<gno-input name=\"id\" value=\"" + idS + "\" readonly=\"true\" placeholder=\"Quest\" />\n<gno-input name=\"link\" placeholder=\"Link to your work (repo, PR, post)\" required=\"true\" />\n<gno-textarea name=\"note\" placeholder=\"Short note for the poster\" rows=\"3\" />\n</gno-form>\n\n")
		b.WriteString("**Boost the reward** (anyone):\n\n```\ngnokey maketx call -pkgpath gno.land/r/nym-brieffactory001/questboard -func Boost -args " + idS + " -send 1000000ugnot -gas-fee 100000ugnot -gas-wanted 20000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 -broadcast YOURKEY\n```\n\n")
		if len(q.Subs) == 0 {
			b.WriteString("<gno-button href=\"" + realmPath + "$help&func=Cancel&id=" + idS + "\" label=\"Cancel & refund (poster)\" variant=\"outline\" />\n\n")
		}
	}
	if st == StatusReview && h > q.Deadline+ReviewBlocks {
		b.WriteString("<gno-button href=\"" + realmPath + "$help&func=Expire&id=" + idS + "\" label=\"Expire & refund backers\" variant=\"warning\" />\n\n")
	}
	b.WriteString("---\n\nCurrent block: " + i64(h) + "\n")
	return b.String()
}

func renderArchive() string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("## 🏁 Archive\n\n")
	n := 0
	b.WriteString("| # | Quest | Outcome | Reward |\n|---|---|---|---|\n")
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if q.Settled {
			n++
			out := badge(q, h)
			if q.Closed == StatusAwarded {
				out += " → " + who(q.Winner)
			}
			b.WriteString("| " + u64(q.ID) + " | [" + sanitize.TableCell(q.Title) + "](" + realmPath + ":quest/" + u64(q.ID) + ") | " + out + " | " + gnot(q.Reward) + " |\n")
		}
		return false
	})
	if n == 0 {
		return nav() + "## 🏁 Archive\n\n_Nothing settled yet._\n"
	}
	return b.String()
}

func renderRecord(a address) string {
	r := GetRecord(a)
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("## Record of " + short(a) + "\n\n" + a.String() + "\n\n")
	b.WriteString("| As a hunter | |\n|---|---|\n")
	b.WriteString("| Entries | " + strconv.Itoa(r.Submitted) + " |\n| Wins | " + strconv.Itoa(r.Wins) + " |\n| Earned | " + gnot(r.EarnedUgnot) + " |\n\n")
	b.WriteString("| As a poster | |\n|---|---|\n")
	b.WriteString("| Quests posted | " + strconv.Itoa(r.Posted) + " |\n| Paid out | " + strconv.Itoa(r.PaidOut) + " (" + gnot(r.PaidUgnot) + ") |\n| Expired | " + strconv.Itoa(r.Expired) + " |\n| Expired with unpaid entries | " + strconv.Itoa(r.ExpiredUnpaid) + " |\n| Total backed | " + gnot(r.BackedUgnot) + " |\n\n")
	if r.ExpiredUnpaid > 0 {
		b.WriteString("> [!CAUTION] Heads up\n> This poster has let " + strconv.Itoa(r.ExpiredUnpaid) + " quest(s) expire after hunters submitted work.\n")
	}
	return b.String()
}

func renderHow() string {
	return nav() + `## How it works

1. **Post.** Call ` + "`Post(title, details, openBlocks)`" + ` with the reward attached (` + "`-send 5000000ugnot`" + `, at least 1 GNOT). The coins move into this realm and stay there.
2. **Boost.** Anyone can add to an open quest's reward with ` + "`Boost(id)`" + ` (at least 0.1 GNOT). Every contribution is tracked per backer.
3. **Hunt.** Hunters call ` + "`Submit(id, link, note)`" + ` before the deadline, one entry each (re-submitting updates it). Posters can't enter their own quests.
4. **Award.** The poster calls ` + "`Award(id, hunter)`" + ` any time before the deadline plus a ~1 day review window. The full escrow goes to that hunter in the same transaction.
5. **Refund.** A poster can ` + "`Cancel`" + ` a quest with no entries. After the review window, anyone can ` + "`Expire`" + ` an unawarded quest: each backer gets back exactly what they put in.

## Why you can trust it

- **The escrow is checkable.** The board shows the realm's real balance next to what it owes open quests, on every page load.
- **Records are public.** Each address has a page with its wins, payouts and how many quests it let expire after hunters did the work.
- **No admin.** There is no owner key and no function that can move escrowed coins except Award, Cancel and Expire under the rules above.

Blocks on onyx arrive about every 3.8 seconds: 950 blocks ≈ 1 hour, 22800 ≈ 1 day.
`
}

func hallOfFame(limit int) string {
	rows := []*Record{}
	records.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Record)
		if r.EarnedUgnot > 0 || r.PaidUgnot > 0 {
			rows = append(rows, r)
		}
		return false
	})
	if len(rows) == 0 {
		return "_No quests paid yet. Glory awaits._\n\n"
	}
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].EarnedUgnot > rows[j-1].EarnedUgnot; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	var b strings.Builder
	b.WriteString("| | Adventurer | Earned | Wins | Paid out as poster |\n|---|---|---|---|---|\n")
	for i, r := range rows {
		if i >= limit {
			break
		}
		m := strconv.Itoa(i + 1)
		if i < 3 {
			m = []string{"🥇", "🥈", "🥉"}[i]
		}
		b.WriteString("| " + m + " | [" + short(r.Addr) + "](" + realmPath + ":u/" + r.Addr.String() + ") | " + gnot(r.EarnedUgnot) + " | " + strconv.Itoa(r.Wins) + " | " + gnot(r.PaidUgnot) + " |\n")
	}
	return b.String() + "\n"
}

func escrowAudit() string {
	bal := Balance()
	if bal >= escrowed {
		return "> [!SUCCESS] Escrow check\n> The realm holds **" + gnot(bal) + "** and owes **" + gnot(escrowed) + "** to active quests. Fully backed.\n"
	}
	return "> [!CAUTION] Escrow check\n> The realm holds " + gnot(bal) + " but owes " + gnot(escrowed) + ".\n"
}

func badge(q *Quest, h int64) string {
	switch q.status(h) {
	case StatusOpen:
		return "🟢 open · " + i64(q.Deadline-h) + " blocks left"
	case StatusReview:
		return "🟡 in review"
	case StatusAwarded:
		return "🏆 awarded"
	case StatusExpired:
		return "⌛ expired"
	}
	return "🚫 cancelled"
}

func linkCell(l string) string {
	if strings.HasPrefix(l, "https://") || strings.HasPrefix(l, "http://") {
		u := sanitize.URL(l)
		if u != "" {
			label := l
			if len(label) > 40 {
				label = label[:40] + "…"
			}
			return "[" + sanitize.TableCell(label) + "](" + u + ")"
		}
	}
	return sanitize.TableCell(l)
}

func who(a address) string {
	return "[" + short(a) + "](" + realmPath + ":u/" + a.String() + ")"
}

func notFound() string {
	return nav() + "## Not found\n\n[Back to the board](" + realmPath + ")\n"
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}
