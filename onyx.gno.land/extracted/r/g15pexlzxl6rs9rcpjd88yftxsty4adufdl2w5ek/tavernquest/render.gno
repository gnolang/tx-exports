package tavernquest

import (
	"strings"
)

// Render serves the realm's gnoweb pages:
//
//	""       tavern home: intro, stats, leaderboard, how to play
//	"menu"   the food & drink menu
//	"quests" the quest board
//	"board"  the leaderboard
//	"wall"   the tavern wall (patron notes)
//
// All user-supplied text shown here was stripped of markdown control
// characters when it was stored (see cleanText), so it cannot break
// out of its line or inject markup into this page.
func Render(path string) string {
	switch path {
	case "menu":
		return "# 🍺 TavernQuest — Menu\n\n" +
			"Pay with Mugs. Earn Mugs by completing quests.\n\n" +
			Menu() +
			"\n[Home](:) · [Quest board](:quests) · [Leaderboard](:board) · [Wall](:wall)\n"
	case "quests":
		return "# 🗺️ TavernQuest — Quest Board\n\n" +
			QuestBoard() +
			"\n[Home](:) · [Menu](:menu) · [Leaderboard](:board) · [Wall](:wall)\n"
	case "board":
		return "# 🏆 TavernQuest — Leaderboard\n\n" +
			Leaderboard() +
			"\n[Home](:) · [Menu](:menu) · [Quest board](:quests) · [Wall](:wall)\n"
	case "wall":
		return "# 🧱 TavernQuest — The Tavern Wall\n\n" +
			wallText() +
			"\n[Home](:) · [Menu](:menu) · [Quest board](:quests) · [Leaderboard](:board)\n"
	default:
		var b strings.Builder
		b.WriteString("# 🍺 TavernQuest — The Gnome Tavern Quest Board\n\n")
		b.WriteString("A tavern that lives on-chain (Gno.land, Onyx testnet). " +
			"Register a gnome, earn **Mugs** by completing quests posted by other patrons, " +
			"spend Mugs on food and drink, climb the leaderboard, and leave a note on the wall.\n\n")
		b.WriteString("**" + TavernStats() + "**\n\n")
		b.WriteString("## 🏆 Top gnomes\n\n" + Leaderboard() + "\n")
		b.WriteString("## 🗺️ Latest quests\n\n" + latestQuests(5) + "\n")
		b.WriteString("## How to play (gnokey)\n\n")
		b.WriteString("Realm: `" + RealmPath + "` · Chain: `onyx-1` · RPC: `https://rpc.onyx.testnets.gno.land:443`\n\n")
		b.WriteString("```\n")
		b.WriteString("gnokey maketx call -pkgpath " + RealmPath + " -func Register -args \"<name>\" -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n")
		b.WriteString("gnokey maketx call -pkgpath " + RealmPath + " -func Order -args 2 -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n")
		b.WriteString("gnokey maketx call -pkgpath " + RealmPath + " -func PostQuest -args \"<title>\" -args 10 -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n")
		b.WriteString("gnokey maketx call -pkgpath " + RealmPath + " -func AcceptQuest -args 1 -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n")
		b.WriteString("gnokey maketx call -pkgpath " + RealmPath + " -func CompleteQuest -args 1 -gas-fee 3000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n")
		b.WriteString("```\n\n")
		b.WriteString("[Menu](:menu) · [Quest board](:quests) · [Leaderboard](:board) · [Tavern wall](:wall)\n")
		return b.String()
	}
}

// wallText renders the tavern wall notes, oldest first.
func wallText() string {
	if len(wall) == 0 {
		return "The wall is bare. Leave the first note!\n"
	}
	var b strings.Builder
	for _, n := range wall {
		b.WriteString("- **" + n.Author + "**: " + n.Text + "\n")
	}
	return b.String()
}

// latestQuests renders the n most recent quests for the home page.
func latestQuests(n int) string {
	if questSeq == 0 {
		return "The quest board is empty. Post the first quest!\n"
	}
	start := questSeq - n + 1
	if start < 1 {
		start = 1
	}
	var b strings.Builder
	for id := start; id <= questSeq; id++ {
		if q, ok := quests[id]; ok {
			b.WriteString(questLine(q) + "\n")
		}
	}
	return b.String()
}
