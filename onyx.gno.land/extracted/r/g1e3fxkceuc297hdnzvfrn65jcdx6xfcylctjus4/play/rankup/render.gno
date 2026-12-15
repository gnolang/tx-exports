package rankup

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// ---------- routing ----------

// baseFor returns a relative link to this realm's page that works at any
// deploy path: gnoweb serves sub-pages as /r/<ns>/rankup:<path>, so each "/"
// in the render path (before any "?") adds one directory level.
func baseFor(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	depth := strings.Count(path, "/")
	if depth == 0 {
		return "./rankup"
	}
	return strings.Repeat("../", depth) + "rankup"
}

// Render shows the RankUp pages on gnoweb. It never writes state.
func Render(path string) string {
	path = strings.Trim(path, "/")
	base := baseFor(path)
	switch {
	case path == "":
		return renderHome(base)
	case path == "help":
		return renderHelp(base)
	case strings.HasPrefix(path, "hunter?"):
		h := getHunter(address(queryAddr(strings.TrimPrefix(path, "hunter?"))))
		if h == nil {
			return renderError("Hunter not found. They may not have awakened yet.", base)
		}
		return renderHunter(h, base)
	case strings.HasPrefix(path, "hunter/"):
		h := getHunter(address(strings.TrimPrefix(path, "hunter/")))
		if h == nil {
			return renderError("Hunter not found. They may not have awakened yet.", base)
		}
		return renderHunter(h, base)
	case strings.HasPrefix(path, "guild/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "guild/"))
		if err != nil {
			return renderError("Gate not found.", base)
		}
		g := getGuild(id)
		if g == nil {
			return renderError("Gate not found.", base)
		}
		return renderGuild(g, base)
	}
	return renderError("Gate not found.", base)
}

// ---------- small helpers ----------

// queryAddr reads the addr=... value from a query string. Addresses are
// plain letters and digits, so no URL decoding is needed.
func queryAddr(q string) string {
	for _, part := range strings.Split(q, "&") {
		if strings.HasPrefix(part, "addr=") {
			return strings.TrimSpace(strings.TrimPrefix(part, "addr="))
		}
	}
	return ""
}

const b64chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// b64 is a small standard base64 encoder (with padding) for SVG data URIs.
func b64(src []byte) string {
	out := make([]byte, 0, (len(src)+2)/3*4)
	for i := 0; i < len(src); i += 3 {
		var n uint32
		rem := len(src) - i
		n = uint32(src[i]) << 16
		if rem > 1 {
			n |= uint32(src[i+1]) << 8
		}
		if rem > 2 {
			n |= uint32(src[i+2])
		}
		out = append(out, b64chars[(n>>18)&63])
		out = append(out, b64chars[(n>>12)&63])
		if rem > 1 {
			out = append(out, b64chars[(n>>6)&63])
		} else {
			out = append(out, '=')
		}
		if rem > 2 {
			out = append(out, b64chars[n&63])
		} else {
			out = append(out, '=')
		}
	}
	return string(out)
}

func itoa(n int) string { return strconv.Itoa(n) }

func link(text, target string) string { return "[" + text + "](" + target + ")" }

func hunterLink(h *Hunter, base string) string {
	return link(h.Name, base+":hunter/"+h.Addr.String())
}

func guildLink(g *Guild, base string) string {
	return link(g.Name, base+":guild/"+itoa(g.ID))
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func stars(d int) string { return strings.Repeat("★", d) + strings.Repeat("☆", 3-d) }

func proofCell(p string) string {
	if p == "" {
		return "—"
	}
	return sanitize.TableCell(p)
}

// optionLabel keeps only letters, digits and spaces so free text is safe
// inside a form attribute.
func optionLabel(s string, limit int) string {
	out := []rune{}
	for _, c := range s {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' {
			out = append(out, c)
		}
	}
	if len(out) > limit {
		out = out[:limit]
	}
	return strings.TrimSpace(string(out))
}

// ---------- SVG cards ----------

const (
	cBg     = "#0B1020"
	cPanel  = "#121A33"
	cLine   = "#1E293B"
	cCyan   = "#38BDF8"
	cViolet = "#A78BFA"
	cWhite  = "#F8FAFC"
	cGrey   = "#94A3B8"
	cSoft   = "#CBD5E1"
	cRose   = "#FB7185"
	cGold   = "#FBBF24"
	fSans   = "font-family='Segoe UI,Helvetica,Arial,sans-serif'"
	fMono   = "font-family='Consolas,Menlo,monospace'"
)

func rankColor(r string) string {
	switch r {
	case "D":
		return "#4ADE80"
	case "C":
		return cCyan
	case "B":
		return cViolet
	case "A":
		return cGold
	case "S":
		return cRose
	}
	return cGrey
}

// esc escapes text for SVG. Names are already restricted, this is defence in depth.
func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	return strings.ReplaceAll(s, "\"", "&quot;")
}

func svgImage(alt string, w, h int, body string) string {
	svg := "<svg xmlns='http://www.w3.org/2000/svg' width='" + itoa(w) + "' height='" + itoa(h) +
		"' viewBox='0 0 " + itoa(w) + " " + itoa(h) + "'>" + body + "</svg>"
	return "![" + alt + "](data:image/svg+xml;base64," + b64([]byte(svg)) + ")\n"
}

func svgText(x, y, size int, fill, font, weight, anchor, text string) string {
	return "<text x='" + itoa(x) + "' y='" + itoa(y) + "' font-size='" + itoa(size) + "' fill='" + fill +
		"' " + font + " font-weight='" + weight + "' text-anchor='" + anchor + "'>" + esc(text) + "</text>"
}

func svgBar(x, y, w, h, val, total int, fill string) string {
	if total <= 0 {
		total = 1
	}
	if val < 0 {
		val = 0
	}
	if val > total {
		val = total
	}
	fw := val * w / total
	out := "<rect x='" + itoa(x) + "' y='" + itoa(y) + "' width='" + itoa(w) + "' height='" + itoa(h) +
		"' rx='" + itoa(h/2) + "' fill='" + cLine + "'/>"
	if fw > 0 {
		out += "<rect x='" + itoa(x) + "' y='" + itoa(y) + "' width='" + itoa(fw) + "' height='" + itoa(h) +
			"' rx='" + itoa(h/2) + "' fill='" + fill + "'/>"
	}
	return out
}

// logoMark draws the RankUp mark (gate hexagon + two rising chevrons) in a 120x120 box.
func logoMark(x, y int, scale string) string {
	return "<g transform='translate(" + itoa(x) + " " + itoa(y) + ") scale(" + scale + ")'>" +
		"<polygon points='60,6 107,33 107,87 60,114 13,87 13,33' fill='" + cPanel + "' stroke='" + cCyan + "' stroke-width='6' stroke-linejoin='round'/>" +
		"<polyline points='34,82 60,60 86,82' fill='none' stroke='" + cViolet + "' stroke-width='10' stroke-linecap='round' stroke-linejoin='round'/>" +
		"<polyline points='34,60 60,38 86,60' fill='none' stroke='" + cCyan + "' stroke-width='10' stroke-linecap='round' stroke-linejoin='round'/></g>"
}

func cardFrame(w, h int, stroke string) string {
	return "<rect x='1' y='1' width='" + itoa(w-2) + "' height='" + itoa(h-2) + "' rx='20' fill='" + cBg +
		"' stroke='" + stroke + "' stroke-width='2'/>"
}

func heroCard() string {
	w, h := 880, 230
	b := cardFrame(w, h, cLine)
	b += svgText(32, 42, 13, cGrey, fMono, "500", "start", "[ SYSTEM ] NOTICE")
	b += logoMark(32, 58, "1.25")
	b += "<text x='210' y='128' font-size='66' " + fSans + " font-weight='800' fill='" + cWhite + "'>Rank<tspan fill='" + cCyan + "'>Up</tspan></text>"
	b += svgText(213, 158, 14, cGrey, fMono, "500", "start", "THE HUNTER SYSTEM · ON GNO.LAND")
	b += svgText(213, 196, 17, cSoft, fSans, "500", "start", "Complete your daily quests. Clear the Gate. Rise to S-Rank.")
	for i, r := range gateRanks {
		x := 592 + i*46
		c := rankColor(r)
		fill := cBg
		tc := c
		if r == "S" {
			fill, tc = c, cBg
		}
		b += "<rect x='" + itoa(x) + "' y='30' width='38' height='38' rx='9' fill='" + fill + "' stroke='" + c + "' stroke-width='2'/>"
		b += svgText(x+19, 56, 18, tc, fSans, "700", "middle", r)
	}
	return svgImage("RankUp — The Hunter System", w, h, b)
}

func statusCard(h *Hunter) string {
	w, ht := 880, 300
	rank := h.Rank()
	rc := rankColor(rank)
	lv := h.Level()
	need := XPForLevel(lv+1) - XPForLevel(lv)
	got := h.XP - XPForLevel(lv)

	b := cardFrame(w, ht, cLine)
	b += svgText(32, 40, 13, cGrey, fMono, "500", "start", "[ SYSTEM ] STATUS")
	// rank emblem
	b += "<polygon points='120,74 187,113 187,191 120,230 53,191 53,113' fill='" + cPanel + "' stroke='" + rc + "' stroke-width='5' stroke-linejoin='round'/>"
	b += svgText(120, 177, 72, rc, fSans, "800", "middle", rank)
	b += svgText(120, 266, 13, cGrey, fMono, "500", "middle", "RANK")
	// identity
	b += svgText(230, 104, 34, cWhite, fSans, "700", "start", h.Name)
	b += svgText(230, 134, 16, cSoft, fSans, "500", "start", classNames[h.Class]+" · "+h.Title())
	b += svgText(230, 182, 22, cCyan, fSans, "700", "start", "LEVEL "+itoa(lv))
	b += svgBar(230, 196, 300, 14, got, need, rc)
	b += svgText(230, 232, 14, cGrey, fMono, "500", "start", itoa(got)+" / "+itoa(need)+" XP to level "+itoa(lv+1))
	b += svgText(230, 272, 14, cSoft, fMono, "500", "start",
		"STREAK "+itoa(h.Streak)+"  ·  BEST "+itoa(h.BestStreak)+"  ·  QUESTS "+itoa(h.QuestsDone)+"  ·  ECHOES "+itoa(h.EchoCount))
	// stats
	top := 30
	for i := 0; i < numStats; i++ {
		if h.Stats[i] > top {
			top = h.Stats[i]
		}
	}
	for i := 0; i < numStats; i++ {
		y := 88 + i*38
		b += svgText(588, y+11, 15, cSoft, fMono, "700", "start", statNames[i])
		b += svgBar(636, y, 190, 12, h.Stats[i], top, cViolet)
		b += svgText(848, y+11, 15, cWhite, fMono, "700", "end", itoa(h.Stats[i]))
	}
	return svgImage(h.Name+" status: "+rank+"-Rank, level "+itoa(lv), w, ht, b)
}

func gateCard(g *Guild) string {
	w, ht := 880, 220
	hp := g.BossHP()
	left := hp - g.Damage
	b := cardFrame(w, ht, "#7F1D1D")
	b += svgText(32, 40, 13, cRose, fMono, "500", "start", "[ SYSTEM ] "+g.GateRank()+"-RANK GATE")
	// boss emblem
	b += "<circle cx='110' cy='128' r='62' fill='#2A0F1A' stroke='" + cRose + "' stroke-width='4'/>"
	b += "<polygon points='76,112 104,124 80,132' fill='" + cRose + "'/><polygon points='144,112 116,124 140,132' fill='" + cRose + "'/>"
	b += "<path d='M84 156 Q110 142 136 156' fill='none' stroke='" + cRose + "' stroke-width='4' stroke-linecap='round'/>"
	b += svgText(200, 96, 30, cWhite, fSans, "700", "start", g.BossName())
	b += svgText(200, 124, 15, cSoft, fSans, "500", "start",
		"Boss level "+itoa(g.BossLevel)+"  ·  Gates cleared "+itoa(g.GatesCleared)+"  ·  "+itoa(len(g.Members))+"/"+itoa(MaxGuildMembers)+" Hunters")
	b += svgBar(200, 142, 640, 20, left, hp, cRose)
	b += svgText(200, 192, 15, cGrey, fMono, "500", "start", "HP "+itoa(left)+" / "+itoa(hp)+"  ·  every quest a member clears hits the boss")
	return svgImage(g.BossName()+": "+itoa(left)+" of "+itoa(hp)+" HP", w, ht, b)
}

// ---------- forms ----------

func classOptions() string {
	out := ""
	for i := 0; i < numClasses; i++ {
		st := classAffinity[i]
		v := classNames[i] + " - " + statNames[st] + ", " + statHints[st]
		out += "  <gno-select name=\"class\" value=\"" + v + "\""
		if i == 0 {
			out += " description=\"Class (bonus damage on its stat)\""
		}
		out += " />\n"
	}
	return out
}

func awakenForm() string {
	return "<gno-form exec=\"Awaken\">\n" +
		"  <gno-input name=\"name\" placeholder=\"Hunter name (3-24 letters, numbers, spaces)\" description=\"Hunter name\" required=\"true\" />\n" +
		classOptions() +
		"</gno-form>\n"
}

func addQuestForm() string {
	out := "<gno-form exec=\"AddQuest\">\n" +
		"  <gno-input name=\"title\" placeholder=\"A real task, e.g. Study Gno for 1 hour\" description=\"New quest\" required=\"true\" />\n" +
		"  <gno-select name=\"difficulty\" value=\"Easy (10 XP)\" description=\"Difficulty\" />\n" +
		"  <gno-select name=\"difficulty\" value=\"Medium (25 XP)\" />\n" +
		"  <gno-select name=\"difficulty\" value=\"Hard (50 XP)\" />\n"
	for i := 0; i < numStats; i++ {
		out += "  <gno-select name=\"stat\" value=\"" + statNames[i] + " - " + statHints[i] + "\""
		if i == 0 {
			out += " description=\"Stat it trains\""
		}
		out += " />\n"
	}
	return out + "</gno-form>\n"
}

func completeForm(h *Hunter) string {
	out := "<gno-form exec=\"CompleteQuest\">\n"
	first := true
	for _, id := range h.OpenQuests {
		q := getQuest(id)
		if q == nil {
			continue
		}
		out += "  <gno-select name=\"quest\" value=\"#" + itoa(q.ID) + " " + optionLabel(q.Title, 32) + "\""
		if first {
			out += " description=\"Quest to complete\""
			first = false
		}
		out += " />\n"
	}
	out += "  <gno-input name=\"proof\" placeholder=\"Optional proof note, max 140 characters\" description=\"Proof note\" />\n"
	return out + "</gno-form>\n"
}

func createGuildForm() string {
	return "<gno-form exec=\"CreateGuild\">\n" +
		"  <gno-input name=\"name\" placeholder=\"Guild name (3-32 letters, numbers, spaces)\" description=\"Found a Guild\" required=\"true\" />\n" +
		"</gno-form>\n"
}

func findHunterForm() string {
	return "<gno-form path=\"hunter\">\n" +
		"  <gno-input name=\"addr\" placeholder=\"g1... wallet address\" description=\"Open a Hunter page\" required=\"true\" />\n" +
		"</gno-form>\n"
}

// ---------- pages ----------

func renderError(msg, base string) string {
	return "# RankUp\n\n> [!WARNING]\n> **[SYSTEM]** " + msg + "\n\n" + link("← Back to RankUp", base) + "\n"
}

func renderHome(base string) string {
	out := heroCard()
	out += "\n**Your real-life to-do list, run by an anime-inspired Hunter System.** " +
		"Every task you finish is a quest: gain XP and stats, keep your streak, and team up in a Guild " +
		"to defeat Gate bosses like the *Procrastination Ogre*. No website: this page is the app.\n\n"

	out += "<gno-columns>\n### " + itoa(hunters.Size()) + "\nHunters\n<gno-columns-sep>\n### " + itoa(totalCompleted) +
		"\nQuests cleared\n<gno-columns-sep>\n### " + itoa(guilds.Size()) + "\nGuilds\n<gno-columns-sep>\n### " +
		itoa(totalGates) + "\nGates cleared\n</gno-columns>\n\n"

	out += "## ⚡ Awaken\n\nPick a name and a class. Your class gets **+5 damage** on quests that train its stat.\n\n"
	out += awakenForm() + "\n"
	out += "Already awakened? Open your Hunter page to add and complete quests:\n\n" + findHunterForm() + "\n"

	out += "## 🏆 Top Hunters\n\n"
	top := topHunters(10)
	if len(top) == 0 {
		out += "*No Hunters yet. The System is waiting for you.*\n\n"
	} else {
		out += "| # | Hunter | Rank | Lv | XP | Streak | Title |\n|:-:|---|:-:|:-:|--:|:-:|---|\n"
		for i, h := range top {
			out += "| " + itoa(i+1) + " | " + hunterLink(h, base) + " · " + classNames[h.Class] + " | **" + h.Rank() + "** | " +
				itoa(h.Level()) + " | " + itoa(h.XP) + " | 🔥 " + itoa(h.Streak) + " | " + h.Title() + " |\n"
		}
		out += "\n"
	}

	out += "## 🛡️ Guilds\n\n"
	gtop := topGuilds(10)
	if len(gtop) == 0 {
		out += "*No Guilds yet. Found the first one.*\n\n"
	} else {
		out += "| # | Guild | Hunters | Current Gate | Gates cleared |\n|:-:|---|:-:|---|:-:|\n"
		for i, g := range gtop {
			out += "| " + itoa(i+1) + " | " + guildLink(g, base) + " | " + itoa(len(g.Members)) + "/" + itoa(MaxGuildMembers) +
				" | " + g.GateRank() + "-Rank · " + g.BossName() + " (" + itoa(g.BossHP()-g.Damage) + " HP) | " + itoa(g.GatesCleared) + " |\n"
		}
		out += "\n"
	}
	out += createGuildForm() + "\n---\n\n" + link("📖 How to play", base+":help") + "\n"
	return out
}

func renderHunter(h *Hunter, base string) string {
	day := today()
	todayCount := 0
	if h.TodayDay == day {
		todayCount = h.TodayCount
	}
	out := statusCard(h) + "\n"

	// Daily Quest + Guild side by side
	pips := strings.Repeat("● ", minInt(todayCount, DailyQuestTarget)) + strings.Repeat("○ ", DailyQuestTarget-minInt(todayCount, DailyQuestTarget))
	out += "<gno-columns>\n"
	switch {
	case h.ClaimedDay == day:
		out += "> [!SUCCESS]\n> **Daily Quest cleared** " + pips + "\n>\n> Reward claimed: +30 XP, all stats +1. Return tomorrow, Hunter.\n"
	case todayCount >= DailyQuestTarget:
		out += "> [!SUCCESS]\n> **Daily Quest complete!** " + pips + "\n>\n> " +
			link("🎁 Claim +30 XP and +1 all stats", txlink.Call("ClaimDailyReward")) + "\n"
	default:
		out += "> [!TIP]\n> **Daily Quest** " + pips + "\n>\n> Clear " + itoa(DailyQuestTarget) +
			" quests today (UTC) for +30 XP and +1 to all stats.\n"
	}
	out += "<gno-columns-sep>\n"
	if h.GuildID == 0 {
		out += "> [!NOTE]\n> **Solo Hunter.** Join or found a Guild so your quests hit a Gate boss. " +
			link("See Guilds", base) + "\n"
	} else if g := getGuild(h.GuildID); g != nil {
		out += "> [!CAUTION]\n> **" + guildLink(g, base) + "** · " + g.GateRank() + "-Rank Gate\n>\n> " +
			g.BossName() + ": **" + itoa(g.BossHP()-g.Damage) + " / " + itoa(g.BossHP()) + " HP**\n"
	}
	out += "</gno-columns>\n\n"

	// Quest log
	out += "## 📜 Quest Log (" + itoa(len(h.OpenQuests)) + "/" + itoa(MaxOpenQuests) + ")\n\n"
	out += addQuestForm() + "\n"
	if len(h.OpenQuests) == 0 {
		out += "*No open quests. Add a real task above.*\n\n"
	} else {
		out += "| # | Quest | Difficulty | Stat | |\n|:-:|---|:-:|:-:|---|\n"
		for _, id := range h.OpenQuests {
			q := getQuest(id)
			if q == nil {
				continue
			}
			out += "| " + itoa(q.ID) + " | " + sanitize.TableCell(q.Title) + " | " + stars(q.Difficulty) + " | " + statNames[q.Stat] + " | " +
				link("✅ Complete", txlink.Call("CompleteQuest", "quest", itoa(q.ID), "proof", "")) + " · " +
				link("✖", txlink.Call("AbandonQuest", "questID", itoa(q.ID))) + " |\n"
		}
		out += "\n" + completeForm(h) + "\n"
	}

	// Recently cleared
	out += "## ✅ Recently Cleared\n\n"
	if len(h.RecentDone) == 0 {
		out += "*Nothing cleared yet.*\n\n"
	} else {
		out += "| # | Quest | Stat | XP | Proof | 👁 |\n|:-:|---|:-:|--:|---|:-:|\n"
		for i := len(h.RecentDone) - 1; i >= 0; i-- {
			q := getQuest(h.RecentDone[i])
			if q == nil {
				continue
			}
			out += "| " + itoa(q.ID) + " | " + sanitize.TableCell(q.Title) + " | " + statNames[q.Stat] + " | +" + itoa(q.Damage) +
				" | " + proofCell(q.Proof) + " | " + itoa(len(q.Witnesses)) + " |\n"
		}
		out += "\n"
	}

	// Echoes and titles
	out += "<gno-columns>\n### 👻 Echoes (" + itoa(h.EchoCount) + ")\n\n"
	if len(h.Echoes) == 0 {
		out += "*Clear a Gate with your Guild to extract your first Echo.*\n"
	} else {
		for i := len(h.Echoes) - 1; i >= 0; i-- {
			out += "- " + h.Echoes[i] + "\n"
		}
	}
	out += "<gno-columns-sep>\n### 🏅 Titles\n\n"
	for _, t := range h.Titles() {
		out += "- " + t + "\n"
	}
	out += "</gno-columns>\n\n---\n\n" + link("← RankUp home", base) + " · " + link("How to play", base+":help") + "\n"
	return out
}

func renderGuild(g *Guild, base string) string {
	out := "# 🛡️ " + g.Name + "\n\n" + gateCard(g) + "\n"
	out += "<gno-form exec=\"JoinGuild\">\n" +
		"  <gno-input name=\"guildID\" type=\"number\" value=\"" + itoa(g.ID) + "\" readonly=\"true\" description=\"Join this Guild (" +
		itoa(len(g.Members)) + "/" + itoa(MaxGuildMembers) + " Hunters)\" />\n</gno-form>\n\n"

	out += "## 👥 Hunters\n\n"
	if len(g.Members) == 0 {
		out += "*This Guild is empty.*\n\n"
	} else {
		out += "| Hunter | Class | Rank | Lv | Streak | Echoes |\n|---|---|:-:|:-:|:-:|:-:|\n"
		for _, m := range g.Members {
			h := getHunter(m)
			if h == nil {
				continue
			}
			out += "| " + hunterLink(h, base) + " | " + classNames[h.Class] + " | **" + h.Rank() + "** | " + itoa(h.Level()) +
				" | 🔥 " + itoa(h.Streak) + " | " + itoa(h.EchoCount) + " |\n"
		}
		out += "\n"
	}

	out += "## ⚔️ Latest Hits\n\n"
	if len(g.Recent) == 0 {
		out += "*No damage yet. Complete a quest to strike first.*\n\n"
	} else {
		out += "| Hunter | Quest | Damage | Proof | Witness |\n|---|---|--:|---|---|\n"
		for i := len(g.Recent) - 1; i >= 0; i-- {
			q := getQuest(g.Recent[i])
			if q == nil {
				continue
			}
			name := shortAddr(q.Owner)
			if owner := getHunter(q.Owner); owner != nil {
				name = hunterLink(owner, base)
			}
			out += "| " + name + " | " + sanitize.TableCell(q.Title) + " | " + itoa(q.Damage) + " | " + proofCell(q.Proof) + " | " +
				link("👁 "+itoa(len(q.Witnesses)), txlink.Call("WitnessQuest", "questID", itoa(q.ID))) + " |\n"
		}
		out += "\n"
	}
	out += "---\n\n" + link("← RankUp home", base) + " · " + link("Leave this Guild", txlink.Call("LeaveGuild")) + "\n"
	return out
}

func renderHelp(base string) string {
	out := "# 📖 How to play RankUp\n\n> [!NOTE]\n> Turn real tasks into quests. Grow stronger every day. Quests are self-reported: RankUp is a tool for honest Hunters.\n\n"
	out += "## Classes and stats\n\n| Class | Affinity stat (+5 damage) | Good for |\n|---|:-:|---|\n"
	for c := 0; c < numClasses; c++ {
		st := classAffinity[c]
		out += "| " + classNames[c] + " | " + statNames[st] + " | " + statHints[st] + " |\n"
	}
	out += "\n## Quest damage = XP\n\n| Part | Value |\n|---|---|\n"
	out += "| Easy / Medium / Hard | 10 / 25 / 50 |\n"
	out += "| Quest stat matches your class | +5 |\n"
	out += "| Echo power | +1 per Echo, max +10 |\n"
	out += "| Streak bonus (first quest of the UTC day) | +2 per streak day, max +10 |\n"
	out += "\nCompleting a quest also raises its stat by its difficulty.\n"
	out += "\n## Levels and ranks\n\nTotal XP to reach level L = **50 × L × (L−1)**.\n\n"
	out += "| Rank | E | D | C | B | A | S |\n|---|:-:|:-:|:-:|:-:|:-:|:-:|\n"
	out += "| Level | 1 | 3 | 5 | 8 | 12 | 18 |\n"
	out += "| Total XP | 0 | 300 | 1,000 | 2,800 | 6,600 | 15,300 |\n"
	out += "\n## Daily Quest\n\nClear **3 quests** in one UTC day, then claim **+30 XP and +1 to all stats**. Missing a day only resets your streak.\n"
	out += "\n## Guilds, Gates and Echoes\n\n"
	out += "- A Guild has up to 8 Hunters. Every quest a member clears damages the Guild's Gate boss.\n"
	out += "- Boss HP = **150 × boss level × max(2, Hunters)**. Gates cycle E → D → C → B → A → S, and bosses keep getting stronger.\n"
	out += "- When the boss falls, **every member gets +25 XP and an Echo** named after it, e.g. *Echo of the Deadline Dragon*.\n"
	out += "- Guild mates can **witness** each other's cleared quests (+5 XP to the owner, once per member per quest). Social proof, not verification.\n"
	out += "\n## Fair-play limits\n\nMax 20 open quests · max 10 completions per UTC day · Daily Quest reward once per day.\n"
	out += "\n## Commands (gnokey or the forms)\n\n| Function | Arguments |\n|---|---|\n"
	out += "| `Awaken` | name, class (Fighter, Mage, Assassin, Healer, Ranger) |\n"
	out += "| `AddQuest` | title, difficulty (Easy, Medium, Hard), stat (STR, INT, AGI, VIT, SEN) |\n"
	out += "| `CompleteQuest` | quest ID, proof note |\n"
	out += "| `AbandonQuest` | quest ID |\n"
	out += "| `ClaimDailyReward` | — |\n"
	out += "| `CreateGuild` / `JoinGuild` / `LeaveGuild` | name / guild ID / — |\n"
	out += "| `WitnessQuest` | quest ID |\n"
	out += "\n---\n\n" + link("← RankUp home", base) + "\n"
	return out
}

// ---------- leaderboards ----------

func topHunters(n int) []*Hunter {
	var top []*Hunter
	hunters.Iterate("", "", func(_ string, v any) bool {
		h := v.(*Hunter)
		i := len(top)
		for i > 0 && top[i-1].XP < h.XP {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = h
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

func guildBetter(a, b *Guild) bool {
	if a.GatesCleared != b.GatesCleared {
		return a.GatesCleared > b.GatesCleared
	}
	return a.TotalDamage > b.TotalDamage
}

func topGuilds(n int) []*Guild {
	var top []*Guild
	guilds.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Guild)
		i := len(top)
		for i > 0 && guildBetter(g, top[i-1]) {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = g
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}
