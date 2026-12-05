package questboard

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("quest/{id}", renderQuest)
	router.HandleFunc("hero/{addr}", renderHero)
	router.HandleFunc("tag/{tag}", renderTag)
	router.HandleFunc("archive", renderArchive)
	router.HandleFunc("help", renderHelp)
}

// Render draws the board for gnoweb.
func Render(path string) string {
	return router.Render(path)
}

// ---- pages ----

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(banner())
	res.Write("\n\n")
	res.Write("*Pin a quest, lock a GNOT reward in escrow, and let adventurers earn it, and their renown, on-chain.*\n\n")
	res.Write(ufmt.Sprintf("[📜 Post a quest](%s) · [❓ How it works](%s) · [🏛 Archive](%s)\n\n",
		callLink("PostQuest", "days", "14", ".send", "1000000ugnot"), link("help"), link("archive")))

	res.Write(statsLine())

	open := collect(func(q *Quest) bool { return q.Status == StatusOpen })
	res.Write("## 📌 Open quests\n\n")
	if len(open) == 0 {
		res.Write("The board is empty. Be the first to [post a quest](" + callLink("PostQuest", "days", "14", ".send", "1000000ugnot") + ").\n\n")
	} else {
		// newest first
		for i := len(open) - 1; i >= 0; i-- {
			res.Write(questCard(open[i]))
		}
	}

	res.Write("## 🏆 Hall of Heroes\n\n")
	res.Write(hallOfHeroes(5))
}

func renderQuest(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	v := quests.Get(seqid.ID(id).String())
	if err != nil || v == nil {
		res.Write("# Quest not found\n\n[← Back to the board](" + link("") + ")")
		return
	}
	q := v.(*Quest)
	now := time.Now()

	res.Write(ufmt.Sprintf("[← Back to the board](%s)\n\n", link("")))
	res.Write(ufmt.Sprintf("# %s Quest #%d: %s\n\n", statusIcon(q.Status), id, esc(q.Title)))
	res.Write(ufmt.Sprintf("**Reward:** %s · **Status:** %s · %s\n\n", fmtGnot(q.Reward()), q.Status.String(), deadlineText(q, now)))
	res.Write(ufmt.Sprintf("**Quest giver:** %s · **Posted:** %s", heroLink(q.Giver), q.CreatedAt.UTC().Format("2006-01-02 15:04 UTC")))
	if len(q.Tags) > 0 {
		res.Write(" · " + tagLinks(q.Tags))
	}
	res.Write("\n\n")

	if q.Details != "" {
		res.Write("### The quest\n\n")
		for _, line := range strings.Split(q.Details, "\n") {
			res.Write("> " + esc(line) + "\n")
		}
		res.Write("\n")
	}

	if q.Status == StatusCompleted {
		res.Write(ufmt.Sprintf("### 🎉 Completed by %s on %s\n\n", heroLink(q.Winner), q.ClosedAt.UTC().Format("2006-01-02")))
	}
	if q.Status == StatusWithdrawn || q.Status == StatusRefunded {
		res.Write(ufmt.Sprintf("### ↩️ %s on %s, every backer was refunded\n\n", strings.Title(q.Status.String()), q.ClosedAt.UTC().Format("2006-01-02")))
	}

	res.Write(ufmt.Sprintf("### 💰 Backers (%d)\n\n", len(q.Backings)))
	res.Write("| Backer | Amount |\n|---|---:|\n")
	for _, b := range q.Backings {
		res.Write(ufmt.Sprintf("| %s | %s |\n", heroLink(b.Backer), fmtGnot(b.Amount)))
	}
	res.Write("\n")

	res.Write(ufmt.Sprintf("### ⚔️ Submitted work (%d)\n\n", len(q.Submissions)))
	if len(q.Submissions) == 0 {
		res.Write("No adventurer has answered yet.\n\n")
	} else {
		res.Write("| Adventurer | Rank | Proof | When |")
		if q.Status == StatusOpen {
			res.Write(" Giver |\n|---|---|---|---|---|\n")
		} else {
			res.Write("\n|---|---|---|---|\n")
		}
		for _, s := range q.Submissions {
			n, rank := Renown(s.Hero)
			row := ufmt.Sprintf("| %s | %s (%d) | %s | %s |", heroLink(s.Hero), rank, n, proofText(s.Proof), s.At.UTC().Format("2006-01-02 15:04"))
			if q.Status == StatusOpen {
				row += ufmt.Sprintf(" [Award](%s) |", callLink("Award", "id", strconv.Itoa(id), "hero", s.Hero.String()))
			}
			if q.Status == StatusCompleted && s.Hero == q.Winner {
				row = strings.Replace(row, "| "+heroLink(s.Hero), "| 🏅 "+heroLink(s.Hero), 1)
			}
			res.Write(row + "\n")
		}
		res.Write("\n")
	}

	if q.Status == StatusOpen {
		res.Write("### Actions\n\n")
		if now.Before(q.Deadline) {
			res.Write(ufmt.Sprintf("- ⚔️ [Submit your work](%s): paste a link or tx hash as proof\n", callLink("SubmitWork", "id", strconv.Itoa(id))))
			res.Write(ufmt.Sprintf("- 💰 [Back this quest](%s): add GNOT to the reward (min %s)\n", callLink("BackQuest", "id", strconv.Itoa(id), ".send", "1000000ugnot"), fmtGnot(MinBacking)))
		}
		res.Write(ufmt.Sprintf("- ↩️ [Withdraw](%s): quest giver only; before the deadline only while no work is submitted\n", callLink("Withdraw", "id", strconv.Itoa(id))))
		res.Write(ufmt.Sprintf("- 🛡 [Reclaim](%s): any backer, from %s if no award was made\n\n", callLink("Reclaim", "id", strconv.Itoa(id)), q.Deadline.Add(GracePeriod).UTC().Format("2006-01-02")))
	}
}

func renderHero(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	res.Write(ufmt.Sprintf("[← Back to the board](%s)\n\n", link("")))
	v := heroes.Get(addr.String())
	if v == nil {
		res.Write("# " + esc(addr.String()) + "\n\nThis traveller has not visited the board yet.\n")
		return
	}
	h := v.(*Hero)
	n := len(h.Completed)
	res.Write(ufmt.Sprintf("# %s %s\n\n", rankIcon(n), shortAddr(h.Addr)))
	res.Write(ufmt.Sprintf("`%s`\n\n", h.Addr.String()))
	res.Write(ufmt.Sprintf("**Rank:** %s · **Quests completed:** %d · **Earned:** %s\n\n", RankFor(n), n, fmtGnot(h.Earned)))
	res.Write(ufmt.Sprintf("**Quests posted:** %d · **Paid out to adventurers:** %s\n\n", h.Posted, fmtGnot(h.Funded)))
	res.Write(rankProgress(n))
	if n > 0 {
		res.Write("\n### Completed quests\n\n")
		for i := n - 1; i >= 0; i-- {
			qv := quests.Get(h.Completed[i].String())
			q := qv.(*Quest)
			res.Write(ufmt.Sprintf("- [#%d %s](%s): %s\n", int(q.ID), esc(q.Title), link("quest/"+strconv.Itoa(int(q.ID))), fmtGnot(q.Reward())))
		}
	}
	given := collect(func(q *Quest) bool { return q.Giver == h.Addr })
	if len(given) > 0 {
		res.Write("\n### Quests posted\n\n")
		for i := len(given) - 1; i >= 0; i-- {
			q := given[i]
			res.Write(ufmt.Sprintf("- %s [#%d %s](%s): %s, %s\n", statusIcon(q.Status), int(q.ID), esc(q.Title), link("quest/"+strconv.Itoa(int(q.ID))), fmtGnot(q.Reward()), q.Status.String()))
		}
	}
}

func renderTag(res *mux.ResponseWriter, req *mux.Request) {
	tag := strings.ToLower(req.GetVar("tag"))
	res.Write(ufmt.Sprintf("[← Back to the board](%s)\n\n# 🏷 Quests tagged `%s`\n\n", link(""), esc(tag)))
	list := collect(func(q *Quest) bool {
		for _, t := range q.Tags {
			if t == tag {
				return true
			}
		}
		return false
	})
	if len(list) == 0 {
		res.Write("No quests with this tag.\n")
		return
	}
	for i := len(list) - 1; i >= 0; i-- {
		res.Write(questCard(list[i]))
	}
}

func renderArchive(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(ufmt.Sprintf("[← Back to the board](%s)\n\n# 🏛 Archive\n\n", link("")))
	list := collect(func(q *Quest) bool { return q.Status != StatusOpen })
	if len(list) == 0 {
		res.Write("No closed quests yet.\n")
		return
	}
	res.Write("| Quest | Reward | Outcome | Closed |\n|---|---:|---|---|\n")
	for i := len(list) - 1; i >= 0; i-- {
		q := list[i]
		outcome := q.Status.String()
		if q.Status == StatusCompleted {
			outcome = "🏅 " + heroLink(q.Winner)
		}
		res.Write(ufmt.Sprintf("| [#%d %s](%s) | %s | %s | %s |\n", int(q.ID), esc(q.Title), link("quest/"+strconv.Itoa(int(q.ID))), fmtGnot(q.Reward()), outcome, q.ClosedAt.UTC().Format("2006-01-02")))
	}
}

func renderHelp(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(ufmt.Sprintf("[← Back to the board](%s)\n\n", link("")))
	res.Write(`# ❓ How the Questboard works

1. **Post a quest.** Call ` + "`PostQuest`" + ` with a title, details, up to 4 tags and a number of days (1-90). The GNOT you send (min 1 GNOT) is locked in this realm as the reward.
2. **Back a quest.** Anyone can add GNOT to an open quest with ` + "`BackQuest`" + `. Big problems can be crowdfunded.
3. **Answer a quest.** Adventurers call ` + "`SubmitWork`" + ` with proof: a PR link, a commit, a tx hash, a short note.
4. **Award.** The quest giver calls ` + "`Award`" + ` with the adventurer's address. The whole escrow goes to them and they gain renown.

### Escrow rules

- The giver can **withdraw** a quest early only while nobody has submitted work, so adventurers are never rugged mid-quest. After the deadline the giver may withdraw it, and every backer is refunded.
- If the giver disappears, any backer can **reclaim** 30 days after the deadline, and every backer is refunded.
- Only direct calls (gnokey or a wallet) can send rewards, so attached coins always really reach the escrow.

### Ranks

| Quests completed | Rank |
|---:|---|
| 0 | 🧭 Wanderer |
| 1 | 🔰 Apprentice |
| 3 | ⚒ Journeyman |
| 5 | 🛡 Veteran |
| 10 | ⚔️ Champion |
| 25 | 👑 Legend |

### From the command line

` + "```" + `sh
gnokey maketx call -pkgpath ` + pkgPath() + ` -func PostQuest \
  -args "Write a Gno tutorial" -args "Explain avl.Tree with examples" -args "docs,tutorial" -args 14 \
  -send 5000000ugnot -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 mykey
` + "```" + `
`)
}

// ---- components ----

func statsLine() string {
	open, total := 0, 0
	quests.Iterate("", "", func(_ string, v any) bool {
		total++
		if v.(*Quest).Status == StatusOpen {
			open++
		}
		return false
	})
	return ufmt.Sprintf("| 📌 Open quests | 🔒 In escrow | ✅ Completed | 💸 Paid to adventurers | 🧙 Patrons |\n|:-:|:-:|:-:|:-:|:-:|\n| %d | %s | %d | %s | %d |\n\n",
		open, fmtGnot(inEscrow), completed, fmtGnot(paidOut), heroes.Size())
}

func questCard(q *Quest) string {
	var b strings.Builder
	id := strconv.Itoa(int(q.ID))
	b.WriteString(ufmt.Sprintf("### [#%s %s](%s)\n\n", id, esc(q.Title), link("quest/"+id)))
	b.WriteString(ufmt.Sprintf("💰 **%s** · ⏳ %s · ⚔️ %d submitted · by %s", fmtGnot(q.Reward()), deadlineText(q, time.Now()), len(q.Submissions), heroLink(q.Giver)))
	if len(q.Tags) > 0 {
		b.WriteString(" · " + tagLinks(q.Tags))
	}
	b.WriteString("\n\n")
	if q.Details != "" {
		d := cleanLine(q.Details)
		if len(d) > 160 {
			d = d[:157] + "..."
		}
		b.WriteString("> " + esc(d) + "\n\n")
	}
	return b.String()
}

func hallOfHeroes(limit int) string {
	type entry struct {
		h *Hero
		n int
	}
	top := []entry{}
	heroes.Iterate("", "", func(_ string, v any) bool {
		h := v.(*Hero)
		if len(h.Completed) == 0 {
			return false
		}
		e := entry{h, len(h.Completed)}
		// insertion sort by completed desc, then earned desc
		pos := len(top)
		for i, t := range top {
			if e.n > t.n || (e.n == t.n && e.h.Earned > t.h.Earned) {
				pos = i
				break
			}
		}
		top = append(top, entry{})
		copy(top[pos+1:], top[pos:])
		top[pos] = e
		return false
	})
	if len(top) == 0 {
		return "No quest has been completed yet. Glory awaits.\n"
	}
	if len(top) > limit {
		top = top[:limit]
	}

	// renown chart
	maxN := top[0].n
	rowH := 28
	c := svg.NewCanvas(480, rowH*len(top)+10).WithViewBox(0, 0, 480, rowH*len(top)+10)
	c.AddStyle("text", "font-family:monospace;font-size:13px")
	for i, e := range top {
		y := 5 + i*rowH
		w := 1
		if maxN > 0 {
			w = e.n * 260 / maxN
		}
		c.Append(
			svg.NewText(4, y+17, shortAddr(e.h.Addr), "#6b4f2a"),
			svg.NewRectangle(150, y+4, w, 18, "#d9a441"),
			svg.NewText(150+w+6, y+17, ufmt.Sprintf("%d · %s", e.n, RankFor(e.n)), "#6b4f2a"),
		)
	}
	var b strings.Builder
	b.WriteString(c.Render("Renown chart") + "\n\n")
	b.WriteString("| | Adventurer | Rank | Quests | Earned |\n|---|---|---|---:|---:|\n")
	medals := []string{"🥇", "🥈", "🥉", "4", "5", "6", "7", "8", "9", "10"}
	for i, e := range top {
		b.WriteString(ufmt.Sprintf("| %s | %s | %s %s | %d | %s |\n", medals[i], heroLink(e.h.Addr), rankIcon(e.n), RankFor(e.n), e.n, fmtGnot(e.h.Earned)))
	}
	return b.String()
}

func banner() string {
	c := svg.NewCanvas(720, 120).WithViewBox(0, 0, 720, 120)
	c.AddStyle(".t", "font-family:Georgia,serif;font-size:40px;font-weight:bold")
	c.AddStyle(".s", "font-family:Georgia,serif;font-size:15px;font-style:italic")
	c.Append(
		svg.NewRectangle(0, 0, 720, 120, "#3b2a1a"),
		svg.NewRectangle(10, 10, 700, 100, "#f3e2b8"),
		svg.NewCircle(60, 60, 30, "#b33a3a"),
		svg.NewText(47, 72, "Q", "#f3e2b8").WithClass("t"),
		svg.NewText(110, 62, "The Questboard", "#3b2a1a").WithClass("t"),
		svg.NewText(112, 90, "escrowed bounties · on-chain renown · gno.land", "#6b4f2a").WithClass("s"),
	)
	return c.Render("The Questboard")
}

func rankProgress(n int) string {
	steps := []int{1, 3, 5, 10, 25}
	for _, s := range steps {
		if n < s {
			filled := n * 20 / s
			return ufmt.Sprintf("Next rank **%s** at %d quests: `%s%s` %d/%d\n", RankFor(s), s, strings.Repeat("█", filled), strings.Repeat("░", 20-filled), n, s)
		}
	}
	return "👑 Highest rank reached.\n"
}

// ---- formatting helpers ----

func collect(keep func(*Quest) bool) []*Quest {
	out := []*Quest{}
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if keep(q) {
			out = append(out, q)
		}
		return false
	})
	return out
}

func pkgPath() string {
	return unsafe.CurrentRealm().PkgPath()
}

// link returns a gnoweb link to a render path of this realm.
func link(path string) string {
	base := strings.TrimPrefix(pkgPath(), "gno.land")
	if path == "" {
		return base
	}
	return base + ":" + path
}

// callLink returns a gnoweb transaction-builder link ($help) for fn with
// prefilled arguments.
func callLink(fn string, kv ...string) string {
	s := strings.TrimPrefix(pkgPath(), "gno.land") + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		s += "&" + kv[i] + "=" + kv[i+1]
	}
	return s
}

func heroLink(a address) string {
	return ufmt.Sprintf("[%s](%s)", shortAddr(a), link("hero/"+a.String()))
}

func tagLinks(tags []string) string {
	parts := make([]string, len(tags))
	for i, t := range tags {
		parts[i] = ufmt.Sprintf("[#%s](%s)", t, link("tag/"+t))
	}
	return strings.Join(parts, " ")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func fmtGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strings.TrimRight(ufmt.Sprintf("%06d", frac), "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func deadlineText(q *Quest, now time.Time) string {
	if q.Status != StatusOpen {
		return "closed"
	}
	left := q.Deadline.Sub(now)
	if left <= 0 {
		return "deadline passed"
	}
	days := int(left.Hours()) / 24
	hours := int(left.Hours()) % 24
	if days > 0 {
		return ufmt.Sprintf("%dd %dh left", days, hours)
	}
	return ufmt.Sprintf("%dh %dm left", hours, int(left.Minutes())%60)
}

func statusIcon(s Status) string {
	switch s {
	case StatusOpen:
		return "📌"
	case StatusCompleted:
		return "✅"
	}
	return "↩️"
}

func rankIcon(n int) string {
	switch RankFor(n) {
	case "Legend":
		return "👑"
	case "Champion":
		return "⚔️"
	case "Veteran":
		return "🛡"
	case "Journeyman":
		return "⚒"
	case "Apprentice":
		return "🔰"
	}
	return "🧭"
}

// proofText renders a proof: http(s) links become clickable, everything
// else is escaped text.
func proofText(p string) string {
	if (strings.HasPrefix(p, "https://") || strings.HasPrefix(p, "http://")) && !strings.ContainsAny(p, " ()[]<>") {
		label := p
		if len(label) > 48 {
			label = label[:45] + "..."
		}
		return "[" + esc(label) + "](" + p + ")"
	}
	return esc(p)
}

// esc neutralises markdown and HTML so user text renders as plain text.
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '!', '|', '~', '>', '<':
			b.WriteRune('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
