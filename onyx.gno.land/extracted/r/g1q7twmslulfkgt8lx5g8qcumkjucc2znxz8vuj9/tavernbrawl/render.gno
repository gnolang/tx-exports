package tavernbrawl

import (
	"sort"
	"strconv"
	"strings"
)

// Render is called by gnoweb (via the qrender ABCI query) and returns
// Markdown. Routes:
//
//	""           home: banner, how to play, forms, leaderboard, recent battles
//	"hero/{id}"  one hero card
//	"battle/{id}" one battle replay with round log
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "hero/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "hero/"))
		if err != nil {
			return "# Not found"
		}
		return renderHero(id)
	case strings.HasPrefix(path, "battle/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "battle/"))
		if err != nil {
			return "# Not found"
		}
		return renderBattle(id)
	}
	return "# Not found\n\n[Back to the tavern](" + link("") + ")"
}

// link builds a gnoweb link to one of this realm's Render paths:
// "<realmPath>:<sub>" is how gnoweb passes <sub> as Render's path argument.
func link(sub string) string {
	if sub == "" {
		return realmPath
	}
	return realmPath + ":" + sub
}

func renderHome() string {
	var b strings.Builder
	b.WriteString(svgImage("Tavern Brawl", bannerSVG()) + "\n\n")
	b.WriteString("## How to play\n\n" +
		"1. **Mint** one hero (an NFT with random HP / ATK / DEF / SPD).\n" +
		"2. **Challenge** any other hero by its ID. The fight is resolved on-chain, turn by turn.\n" +
		"3. Win to gain rating, lose and you drop. Every battle can be replayed and verified.\n\n")

	b.WriteString("### Mint your hero\n\n" +
		"<gno-form exec=\"MintHero\">\n" +
		"  <gno-input name=\"name\" type=\"text\" placeholder=\"Hero name (1-20 chars)\" />\n" +
		"</gno-form>\n\n")
	b.WriteString("### Pick a fight\n\n" +
		"<gno-form exec=\"Challenge\">\n" +
		"  <gno-input name=\"opponentID\" type=\"number\" placeholder=\"Opponent hero ID\" />\n" +
		"</gno-form>\n\n")

	b.WriteString("## 🏆 Leaderboard\n\n")
	b.WriteString(renderLeaderboard(20))

	b.WriteString("\n## ⚔️ Recent battles\n\n")
	if battleCount == 0 {
		b.WriteString("_No battles yet. Be the first to throw a punch!_\n")
	} else {
		b.WriteString("| Battle | Challenger | Defender | Winner | Swings |\n|---|---|---|---|---|\n")
		for id := battleCount; id > 0 && id > battleCount-10; id-- {
			bt := getBattle(id)
			a, d, w := getHero(bt.ChallengerID), getHero(bt.DefenderID), getHero(bt.WinnerID)
			b.WriteString("| [#" + itoa(id) + "](" + link("battle/"+itoa(id)) + ") | " +
				mdName(a) + " | " + mdName(d) + " | **" + mdName(w) + "** | " + itoa(len(bt.Rounds)) + " |\n")
		}
	}
	return b.String()
}

// leaderboard sorting (Gno has no sort.Slice; implement sort.Interface).
type byRating []*Hero

func (s byRating) Len() int      { return len(s) }
func (s byRating) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byRating) Less(i, j int) bool {
	if s[i].Rating != s[j].Rating {
		return s[i].Rating > s[j].Rating
	}
	if s[i].Wins != s[j].Wins {
		return s[i].Wins > s[j].Wins
	}
	return s[i].ID < s[j].ID
}

// Leaderboard returns the top n heroes by rating.
// NOTE: this walks every hero; fine for a hackathon-sized game. For large
// player counts keep a rating-keyed avl.Tree index instead.
func Leaderboard(n int) []*Hero {
	list := make(byRating, 0, heroes.Size())
	heroes.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Hero))
		return false
	})
	sort.Sort(list)
	if len(list) > n {
		list = list[:n]
	}
	return list
}

func renderLeaderboard(n int) string {
	top := Leaderboard(n)
	if len(top) == 0 {
		return "_The tavern is empty. Mint the first hero!_\n"
	}
	var b strings.Builder
	b.WriteString("| # | Hero | Class | W / L | Rating | HP | ATK | DEF | SPD |\n|---|---|---|---|---|---|---|---|---|\n")
	for i, h := range top {
		medal := itoa(i + 1)
		switch i {
		case 0:
			medal = "🥇"
		case 1:
			medal = "🥈"
		case 2:
			medal = "🥉"
		}
		b.WriteString("| " + medal + " | " + mdName(h) + " | " + h.Class + " | " +
			itoa(h.Wins) + " / " + itoa(h.Losses) + " | **" + itoa(h.Rating) + "** | " +
			itoa(h.Stats.HP) + " | " + itoa(h.Stats.Attack) + " | " + itoa(h.Stats.Defense) + " | " + itoa(h.Stats.Speed) + " |\n")
	}
	return b.String()
}

func renderHero(id int) string {
	h := getHero(id)
	if h == nil {
		return "# Hero not found\n\n[Back to the tavern](" + link("") + ")"
	}
	var b strings.Builder
	b.WriteString("# " + escapeMD(h.Name) + "\n\n")
	b.WriteString(svgImage(escapeMD(h.Name)+" card", heroCardSVG(h)) + "\n\n")
	b.WriteString("- **Owner:** " + h.Owner.String() + "\n")
	b.WriteString("- **Record:** " + itoa(h.Wins) + " wins / " + itoa(h.Losses) + " losses\n")
	b.WriteString("- **Rating:** " + itoa(h.Rating) + "\n")
	b.WriteString("- **Minted at block:** " + strconv.FormatInt(h.MintedAt, 10) + "\n\n")
	b.WriteString("Challenge this hero:\n\n" +
		"<gno-form exec=\"Challenge\">\n" +
		"  <gno-input name=\"opponentID\" type=\"number\" placeholder=\"" + itoa(h.ID) + "\" />\n" +
		"</gno-form>\n\n")
	b.WriteString("[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

func renderBattle(id int) string {
	bt := getBattle(id)
	if bt == nil {
		return "# Battle not found\n\n[Back to the tavern](" + link("") + ")"
	}
	a, d := getHero(bt.ChallengerID), getHero(bt.DefenderID)
	var b strings.Builder
	b.WriteString("# Battle #" + itoa(id) + ": " + escapeMD(a.Name) + " vs " + escapeMD(d.Name) + "\n\n")
	b.WriteString(svgImage("battle replay", battleSVG(bt, a, d)) + "\n\n")
	winner := a
	if bt.WinnerID == d.ID {
		winner = d
	}
	b.WriteString("**Winner:** " + mdName(winner) + " (+" + itoa(bt.RatingDelta) + " rating)  \n")
	b.WriteString("Block " + strconv.FormatInt(bt.Height, 10) + " · seed `" + strconv.FormatUint(bt.Seed, 10) + "`")
	if VerifyBattle(id) {
		b.WriteString(" · ✅ replay verified\n\n")
	} else {
		b.WriteString(" · ❌ replay mismatch\n\n")
	}
	b.WriteString("| Swing | Attacker | Result | " + escapeMD(a.Name) + " HP | " + escapeMD(d.Name) + " HP |\n|---|---|---|---|---|\n")
	for i, r := range bt.Rounds {
		who := a
		if r.Attacker == 1 {
			who = d
		}
		res := itoa(r.Damage) + " dmg"
		if r.Dodged {
			res = "dodged!"
		} else if r.Crit {
			res = "💥 " + res + " (crit)"
		}
		b.WriteString("| " + itoa(i+1) + " | " + escapeMD(who.Name) + " | " + res + " | " +
			itoa(r.HPLeft[0]) + " | " + itoa(r.HPLeft[1]) + " |\n")
	}
	b.WriteString("\n[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

func mdName(h *Hero) string {
	if h == nil {
		return "?"
	}
	return "[" + escapeMD(h.Name) + "](" + link("hero/"+itoa(h.ID)) + ")"
}

// escapeMD escapes the only markdown-active characters our validated
// name charset allows ('_' and '-' at line start are harmless in cells).
func escapeMD(s string) string {
	return strings.ReplaceAll(s, "_", "\\_")
}
