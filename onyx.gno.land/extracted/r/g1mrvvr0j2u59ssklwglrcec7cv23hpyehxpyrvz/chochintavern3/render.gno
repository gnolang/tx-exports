package chochintavern3

import (
	"sort"
	"strconv"
	"strings"

	"chain/runtime"
)

// pkgPath is this realm's deployed path, used in the example
// commands on the rendered page. It must match gnomod.toml. baseURL
// is the same path as a gnoweb URL; sub-pages hang off it as
// baseURL + ":<subpath>", the form gnoweb maps to Render("<subpath>").
const (
	pkgPath = "gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern3"
	baseURL = "/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern3"
)

// Render is the tavern's web page (the gnoweb convention). It is
// strictly read-only: it never rolls the fortune day, closes an
// ippon-jime, or touches state; stale state is presented as-is (an
// expired session simply stops counting as open).
func Render(path string) string {
	switch path {
	case "":
		return renderHome()
	case "guestbook":
		return renderGuestbook()
	case "bottles":
		return renderBottles()
	case "toasts":
		return renderToasts()
	case "fortunes":
		return renderFortunes()
	case "ipponjime":
		return renderIpponjime()
	default:
		return "# 🏮 Chochin Tavern\n\n" +
			"The master doesn't know a room called `" + path + "`.\n\n" +
			"[Back under the lantern](" + baseURL + ":)\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🏮 Chochin Tavern\n\n")
	b.WriteString("*A little izakaya under a red paper lantern (a chochin), at the edge of the chain. " +
		"Hang your noren curtain, draw today's omikuji, keep a bottle on the shelf — " +
		"and when the night peaks, the whole room closes it with one clap: an ippon-jime.*\n\n")

	// Oshibori: the wet towel a guest is handed on sitting down.
	// Warm on even day-buckets, chilled on odd ones — the master's
	// idea of seasons.
	if currentDay()%2 == 0 {
		b.WriteString("🧖 *A steaming warm oshibori is brought to your table. Welcome in.*\n\n")
	} else {
		b.WriteString("❄️ *A chilled oshibori is brought to your table. Welcome in.*\n\n")
	}

	b.WriteString("**Tonight at the tavern:** " +
		strconv.Itoa(len(norens)) + " noren hanging · " +
		strconv.Itoa(totalFortunes) + " omikuji drawn · " +
		strconv.Itoa(roundsBought) + " rounds bought · " +
		strconv.Itoa(len(bottles)) + " bottles on the shelf · " +
		formatGNOT(totalCollected) + " GNOT in the till\n\n")

	b.WriteString("---\n\n")
	b.WriteString("## 🍢 Tonight's menu\n\n")
	b.WriteString("- 🎎 **Hang your noren** — your curtain at the door, with your name on it · *free*\n")
	b.WriteString("- 🔮 **Draw today's omikuji** — one paper fortune per guest per day · *free*\n")
	b.WriteString("- 🍻 **Buy a round** — kanpai! A toast for the whole room · *from 0.1 GNOT*\n")
	b.WriteString("- 🍾 **Bottle keep** — your own bottle on the shelf, 10 pours · *1 GNOT*\n")
	b.WriteString("- 🍶 **Nomihodai pass** — free cheers for about an hour · *0.5 GNOT*\n")
	b.WriteString("- 👏 **Ippon-jime** — open the closing clap, or join the one that's open · *free*\n\n")

	b.WriteString("---\n\n")
	b.WriteString("## 🎎 The noren row\n\n")
	if len(norenOrder) == 0 {
		b.WriteString("*No curtains yet. Hang the first noren.*\n\n")
	} else {
		for _, n := range lastNorens(recentNorens) {
			b.WriteString(norenLine(n) + "\n")
		}
		b.WriteString("\n[All noren and the message log](" + baseURL + ":guestbook)\n\n")
	}

	if ipponIsOpen() {
		left := ipponOpen.CloseHeight - runtime.ChainHeight()
		b.WriteString("---\n\n")
		b.WriteString("## 👏 An ippon-jime is open!\n\n")
		b.WriteString("**«" + ipponOpen.Occasion + "»** — opened by " + ipponOpen.OpenerName +
			", **" + strconv.Itoa(ipponOpen.count()) + " hands** in so far, " +
			strconv.FormatInt(left, 10) + " blocks left to join. " +
			"Add yours with `JoinIpponJime` (see below).\n\n")
		b.WriteString(handsRow(ipponOpen.count()) + "\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🍶 The bottle shelf\n\n")
	if len(bottles) == 0 {
		b.WriteString("*The shelf is empty. Nobody keeps a bottle here — yet.*\n\n")
	} else {
		b.WriteString(bottleTable(lastBottles(8)))
		b.WriteString("\n[The whole shelf](" + baseURL + ":bottles)\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🥂 Latest toasts\n\n")
	if len(toasts) == 0 {
		b.WriteString("*No toasts yet. The cups are dry.*\n\n")
	} else {
		for _, t := range lastToasts(recentToasts) {
			b.WriteString(toastLine(t) + "\n")
		}
		b.WriteString("\n[The whole toast wall](" + baseURL + ":toasts)\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🔮 Omikuji today\n\n")
	_, total := todayFortuneCounts()
	if total == 0 {
		b.WriteString("*No omikuji drawn yet today.*\n\n")
	} else {
		b.WriteString(strconv.Itoa(total) + " drawn so far today. " +
			"[See the tally and all the ranks](" + baseURL + ":fortunes)\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🏆 Top supporters\n\n")
	supporters := topSupporters(5)
	if len(supporters) == 0 {
		b.WriteString("*No rounds poured yet.*\n\n")
	} else {
		for i, s := range supporters {
			b.WriteString(strconv.Itoa(i+1) + ". **" + s.Name + "** — " +
				formatGNOT(s.Total) + " GNOT poured\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## ⭐ Top regulars\n\n")
	regulars := topRegulars(5)
	if len(regulars) == 0 {
		b.WriteString("*No regulars yet — the first points are waiting.*\n\n")
	} else {
		for i, r := range regulars {
			b.WriteString(strconv.Itoa(i+1) + ". **" + displayName(r.Key) + "** — " +
				rankFor(r.Points) + " (" + strconv.Itoa(r.Points) + " pts)\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🪧 How to join in\n\n")
	b.WriteString("Hang your noren (name, message, colour — colours: " + paletteNames() + "):\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func SignGuestbook \\\n" +
		"  -args \"Your Name\" -args \"Your message\" -args \"crimson\" \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n\n")
	b.WriteString("Draw today's omikuji (one per guest per day):\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func DrawFortune \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n\n")
	b.WriteString("Buy a round — kanpai! (0.1 GNOT minimum):\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func BuyARound \\\n" +
		"  -args \"Kanpai!\" -send 100000ugnot \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n\n")
	b.WriteString("Keep a bottle (1 GNOT, 10 pours), then pour from it:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func BuyBottle \\\n" +
		"  -args \"My Bottle\" -send 1000000ugnot \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n" +
		"gnokey maketx call -pkgpath \"" + pkgPath + "\" -func DrinkFromBottle \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n\n")
	b.WriteString("Nomihodai pass (0.5 GNOT — free cheers for ~1 hour), then cheer freely:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func BuyNomihodaiPass \\\n" +
		"  -send 500000ugnot \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n" +
		"gnokey maketx call -pkgpath \"" + pkgPath + "\" -func SendCheer \\\n" +
		"  -args \"Cheers, everyone!\" \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n\n")
	b.WriteString("Open an ippon-jime — or join the one that's open:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func OpenIpponJime \\\n" +
		"  -args \"For the tavern's first night!\" \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n" +
		"gnokey maketx call -pkgpath \"" + pkgPath + "\" -func JoinIpponJime \\\n" +
		"  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n" +
		"  -remote https://rpc.onyx.testnets.gno.land:443 yourkey\n```\n")
	return b.String()
}

func renderGuestbook() string {
	var b strings.Builder
	b.WriteString("# 🎎 Noren & the Message Log\n\n")
	b.WriteString("A noren is the split curtain at a Japanese shop's entrance — " +
		"hanging yours says *this place knows me*. One per guest; sign again to re-dye it.\n\n")
	b.WriteString("## The noren row (" + strconv.Itoa(len(norens)) + " hanging)\n\n")
	if len(norenOrder) == 0 {
		b.WriteString("*No noren yet.*\n\n")
	} else {
		for i := len(norenOrder) - 1; i >= 0; i-- {
			b.WriteString(norenLine(norens[norenOrder[i]]) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\n")
	b.WriteString("## The message log\n\n")
	if len(guests) == 0 {
		b.WriteString("*No messages yet.*\n")
	}
	for i := len(guests) - 1; i >= 0; i-- {
		b.WriteString(guestLine(guests[i]) + "\n")
	}
	return b.String()
}

func renderBottles() string {
	var b strings.Builder
	b.WriteString("# 🍶 The Bottle Shelf — Bottle Keep\n\n")
	b.WriteString("In a Japanese bar you can buy a whole bottle and keep it on the shelf " +
		"with your name on the label, pouring a glass whenever you visit. " +
		"Here a bottle costs 1 GNOT and holds 10 pours.\n\n")
	b.WriteString("**" + strconv.Itoa(len(bottles)) + " bottles on the shelf · " +
		strconv.Itoa(bottlesSold) + " sold**\n\n")
	if len(bottleOrder) == 0 {
		b.WriteString("*The shelf is empty.*\n")
	} else {
		shelf := make([]*Bottle, 0, len(bottleOrder))
		for i := len(bottleOrder) - 1; i >= 0; i-- {
			shelf = append(shelf, bottles[bottleOrder[i]])
		}
		b.WriteString(bottleTable(shelf))
	}
	return b.String()
}

func renderToasts() string {
	var b strings.Builder
	b.WriteString("# 🥂 The Toast Wall\n\n")
	b.WriteString("**" + strconv.Itoa(roundsBought) + " rounds bought (" +
		formatGNOT(totalPoured) + " GNOT poured) · " +
		strconv.Itoa(cheersSent) + " nomihodai cheers**\n\n")
	if len(toasts) == 0 {
		b.WriteString("*No toasts yet.*\n")
	}
	for i := len(toasts) - 1; i >= 0; i-- {
		b.WriteString(toastLine(toasts[i]) + "\n")
	}
	return b.String()
}

func renderFortunes() string {
	var b strings.Builder
	b.WriteString("# 🔮 Omikuji — the Fortune Box\n\n")
	b.WriteString("Omikuji are the paper fortunes drawn at shrines: one draw per guest per day. " +
		"Your slip is sealed to your address and the day — drawing twice changes nothing, " +
		"so the master serves only one.\n\n")
	counts, total := todayFortuneCounts()
	b.WriteString("## Today's tally (" + strconv.Itoa(total) + " drawn)\n\n")
	if total == 0 {
		b.WriteString("*No draws yet today.*\n\n")
	} else {
		for i, c := range counts {
			if c > 0 {
				b.WriteString("- ×" + strconv.Itoa(c) + " — " + fortunes[i].Rank + "\n")
			}
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\n")
	b.WriteString("## The ranks, best to worst\n\n")
	for _, f := range fortunes {
		b.WriteString("- **" + f.Rank + "** — " + f.Text + "\n")
	}
	return b.String()
}

func renderIpponjime() string {
	var b strings.Builder
	b.WriteString("# 👏 Ippon-jime — the Closing Clap\n\n")
	b.WriteString("At the end of a celebration, a Japanese room closes with ippon-jime: " +
		"everyone claps **once**, together, in perfect sync — a tiny consensus ceremony. " +
		"Here, anyone can open one; the room has 100 blocks (~8 minutes) to add their hands.\n\n")
	if ipponIsOpen() {
		left := ipponOpen.CloseHeight - runtime.ChainHeight()
		b.WriteString("## Open now\n\n")
		b.WriteString("**«" + ipponOpen.Occasion + "»** — opened by " + ipponOpen.OpenerName +
			" at block " + strconv.FormatInt(ipponOpen.OpenHeight, 10) +
			"; **" + strconv.Itoa(ipponOpen.count()) + " hands** in, " +
			strconv.FormatInt(left, 10) + " blocks left. Join with `JoinIpponJime`.\n\n")
		b.WriteString(handsRow(ipponOpen.count()) + "\n\n")
	} else {
		b.WriteString("## Open now\n\n*No ippon-jime is open. Open one with `OpenIpponJime`.*\n\n")
	}
	b.WriteString("---\n\n")
	sessions := allSessions()
	b.WriteString("## 🏆 Hall of fame — the biggest claps\n\n")
	if len(sessions) == 0 {
		b.WriteString("*No ippon-jime has closed yet.*\n\n")
	} else {
		fame := make(ipponByFame, len(sessions))
		copy(fame, sessions)
		sort.Sort(fame)
		if len(fame) > 5 {
			fame = fame[:5]
		}
		for i, s := range fame {
			b.WriteString(strconv.Itoa(i+1) + ". **" + strconv.Itoa(s.count()) + " hands** — «" +
				s.Occasion + "» (opened by " + s.OpenerName + ", block " +
				strconv.FormatInt(s.OpenHeight, 10) + ")\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\n")
	b.WriteString("## Recent sessions\n\n")
	if len(sessions) == 0 {
		b.WriteString("*None yet.*\n")
	}
	for i := len(sessions) - 1; i >= 0; i-- {
		s := sessions[i]
		b.WriteString("- **" + strconv.Itoa(s.count()) + " hands** — «" + s.Occasion +
			"» (opened by " + s.OpenerName + ", block " + strconv.FormatInt(s.OpenHeight, 10) + ")\n")
	}
	return b.String()
}

// ipponByFame sorts sessions for the hall of fame: most hands
// first, earliest first among equals.
type ipponByFame []IpponSession

func (s ipponByFame) Len() int { return len(s) }
func (s ipponByFame) Less(i, j int) bool {
	if s[i].count() != s[j].count() {
		return s[i].count() > s[j].count()
	}
	return s[i].OpenHeight < s[j].OpenHeight
}
func (s ipponByFame) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

// todayFortuneCounts returns the per-fortune counts for the current
// day bucket, or all zeros if the stored tally belongs to an older
// day. Read-only: it never rolls the day.
func todayFortuneCounts() ([]int, int) {
	counts := make([]int, len(fortunes))
	if fortuneDay != currentDay() {
		return counts, 0
	}
	total := 0
	for i, c := range fortuneToday {
		counts[i] = c
		total += c
	}
	return counts, total
}

func lastNorens(n int) []*Noren {
	out := []*Noren{}
	for i := len(norenOrder) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, norens[norenOrder[i]])
	}
	return out
}

func lastBottles(n int) []*Bottle {
	out := []*Bottle{}
	for i := len(bottleOrder) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, bottles[bottleOrder[i]])
	}
	return out
}

func lastToasts(n int) []Toast {
	out := make([]Toast, 0, n)
	for i := len(toasts) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, toasts[i])
	}
	return out
}

func norenLine(n *Noren) string {
	line := "- " + colorEmoji(n.Color) + " **" + n.Name + "** (`" + n.Owner.String() + "`)"
	if passActive(n.Owner.String()) {
		line += " 🍶 *Nomihodai*"
	}
	return line
}

func guestLine(g GuestEntry) string {
	line := "- **" + g.Name + "** (`" + g.Guest.String() + "`, block " +
		strconv.FormatInt(g.Height, 10) + ")"
	if g.Message != "" {
		line += " — " + g.Message
	}
	return line
}

// bottleTable renders the shelf as a markdown table: one row per
// bottle, in the order given.
func bottleTable(list []*Bottle) string {
	var b strings.Builder
	b.WriteString("| Bottle | Keeper | Pours left |\n")
	b.WriteString("| --- | --- | --- |\n")
	for _, bt := range list {
		b.WriteString("| 🍾 «" + bt.Name + "» | " + bt.OwnerName + " (`" +
			bt.Owner.String() + "`) | " + poursCell(bt) + " |\n")
	}
	return b.String()
}

func poursCell(bt *Bottle) string {
	if bt.PoursLeft == 0 {
		return "0 — empty, a dry bottle with a proud name"
	}
	return strconv.Itoa(bt.PoursLeft)
}

// handsRow draws the hands in an ippon-jime so far: one clap emoji
// per pair of hands, capped so a big room stays one line.
func handsRow(n int) string {
	const maxHands = 20
	row := ""
	for i := 0; i < n && i < maxHands; i++ {
		row += "👏"
	}
	if n > maxHands {
		row += " …"
	}
	return row
}

func toastLine(t Toast) string {
	if t.Free {
		line := "- 🎉 **" + t.Name + "** cheers on the house pass (block " +
			strconv.FormatInt(t.Height, 10) + ")"
		if t.Message != "" {
			line += " — “" + t.Message + "”"
		}
		return line
	}
	line := "- 🍻 **" + formatGNOT(t.Amount) + " GNOT** from **" + t.Name + "** (`" +
		t.Buyer.String() + "`, block " + strconv.FormatInt(t.Height, 10) + ")"
	if t.Message != "" {
		line += " — “" + t.Message + "”"
	}
	return line
}
