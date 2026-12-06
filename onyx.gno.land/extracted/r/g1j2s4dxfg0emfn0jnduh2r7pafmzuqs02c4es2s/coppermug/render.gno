package coppermug

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render is what gnoweb shows: a tiny markdown tavern with a few rooms.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case path == "hall":
		return renderHall()
	case path == "log":
		return renderLog()
	case strings.HasPrefix(path, "patron/"):
		addr := strings.TrimPrefix(path, "patron/")
		p, ok := patrons[addr]
		if !ok {
			return "# 🚪 Empty stool\n\nNo patron is sitting there.\n\n[Back to the tavern](" + realmLink("", "The Copper Mug") + ")."
		}
		return renderPatron(p)
	default:
		return "# 🚪 Lost in the cellar\n\nThat page does not exist. Mind the barrels.\n\n[Back to the tavern](" + realmLink("", "The Copper Mug") + ")."
	}
}

func renderHome() string {
	b := "# 🍺 The Copper Mug\n\n"
	b += "> *\"Warm ale, cold bones, and a stool for every stranger.\"*\n"
	b += "> — Bramble, keeper of the Mug\n\n"
	b += "```\n"
	b += "        ( (\n"
	b += "         ) )\n"
	b += "      ........\n"
	b += "      |      |]\n"
	b += "      |      |]\n"
	b += "      |______|]\n"
	b += "       \\____/\n"
	b += "```\n\n"
	b += "A tavern that lives on Gno.land. Copper is play money, the dice are honest-ish, and the door never locks.\n\n"

	b += "## Tonight at the Mug\n\n"
	b += "| Ledger | Count |\n"
	b += "| :--- | ---: |\n"
	b += "| 🪑 Patrons seated | " + comma(int64(totalPatrons)) + " |\n"
	b += "| 🎲 Bones rolled | " + comma(totalRounds) + " |\n"
	b += "| 🏆 Biggest pot | " + comma(biggestPot) + " copper"
	if biggestName != "" {
		b += " (" + biggestName + ")"
	}
	b += " |\n"
	b += "| 🏦 House ledger | " + comma(housePurse) + " copper |\n"
	b += "| ⛓️ Block | " + comma(runtime.ChainHeight()) + " |\n\n"

	b += "## Take a stool\n\n"
	b += "1. **Sit down.** `EnterTavern(\"YourName\")` — the house stakes you " + comma(WelcomePurse) + " copper. [Open form](" + actionLink("EnterTavern") + ")\n"
	b += "2. **Work a shift.** `WorkShift()` — " + strconv.Itoa(ShiftBase) + "–" + strconv.Itoa(ShiftBase+ShiftVariance-1) + " copper every " + strconv.Itoa(ShiftCooldown) + " blocks.\n"
	b += "3. **Buy an ale.** `BuyAle()` — " + strconv.Itoa(AlePrice) + " copper, up to " + strconv.Itoa(MaxMerriness) + " mugs. A merry patron rerolls their lower die once.\n"
	b += "4. **Roll the bones.** `PlayBones(wager)` — two dice against the house, " + strconv.Itoa(MinWager) + "–" + strconv.Itoa(MaxWager) + " copper. Ties push.\n"
	b += "5. **Buy a round.** `GiftAle(\"Name\")` — " + strconv.Itoa(GiftPrice) + " copper to warm someone else's mug.\n\n"
	b += "> First visit? Open the **Actions** tab on this realm: every function comes with a ready-made form.\n\n"

	b += "## The regulars\n\n"
	top := topPatrons(5)
	if len(top) == 0 {
		b += "_The stools are empty. Be the first through the door._\n\n"
	} else {
		b += "| # | Patron | Purse | Record | Standing |\n"
		b += "| ---: | :--- | ---: | :---: | :--- |\n"
		for i, p := range top {
			b += "| " + strconv.Itoa(i+1) + " | " + patronLink(p) + " | " + comma(p.Purse) + " | " +
				strconv.FormatInt(p.Wins, 10) + "W · " + strconv.FormatInt(p.Losses, 10) + "L · " + strconv.FormatInt(p.Pushes, 10) + "P | " +
				titleOf(p) + " |\n"
		}
		b += "\n"
	}

	b += "[House rules](" + realmLink("rules", "rules") + ") · [Hall of Fame](" + realmLink("hall", "hall") + ") · [Tavern log](" + realmLink("log", "log") + ")\n"
	return b
}

func renderPatron(p *Patron) string {
	b := "# 🍺 " + p.Name + "\n\n"
	b += "*" + titleOf(p) + " · seated at block " + comma(p.Joined) + "*\n\n"
	b += "| Purse | Merriness | Record | Streak |\n"
	b += "| ---: | :---: | :---: | ---: |\n"
	b += "| **" + comma(p.Purse) + "** copper | " + merrinessBar(p.Merriness) + " | " +
		strconv.FormatInt(p.Wins, 10) + "W · " + strconv.FormatInt(p.Losses, 10) + "L · " + strconv.FormatInt(p.Pushes, 10) + "P | " +
		strconv.FormatInt(p.Streak, 10) + " |\n\n"

	b += "**Badges:** " + badgesOf(p) + "\n\n"

	b += "## The ledger\n\n"
	b += "| Stat | Value |\n"
	b += "| :--- | ---: |\n"
	b += "| Bones rolled | " + comma(p.Rounds) + " |\n"
	b += "| Copper won | " + comma(p.TotalWon) + " |\n"
	b += "| Copper lost | " + comma(p.TotalLost) + " |\n"
	b += "| Best win | " + comma(p.BestWin) + " copper |\n"
	b += "| Best streak | " + comma(p.BestStreak) + " wins |\n"
	b += "| Ales bought | " + comma(p.Drinks) + " |\n"
	b += "| Ales gifted | " + comma(p.Gifts) + " |\n\n"

	recent := patronLog(p.Addr, 6)
	if len(recent) > 0 {
		b += "## Recent nights\n\n"
		for i := len(recent) - 1; i >= 0; i-- {
			e := recent[i]
			b += "- **Block " + comma(e.Height) + "** — " + e.Text + "\n"
		}
		b += "\n"
	}

	b += "[← Back to the tavern](" + realmLink("", "The Copper Mug") + ")\n"
	return b
}

func renderRules() string {
	b := "# 📜 House rules\n\n"
	b += "*The Copper Mug runs on play money. No GNOT changes hands at this table.*\n\n"

	b += "## 1. Take a stool\n\n"
	b += "Call `EnterTavern(\"YourName\")`. New patrons receive **" + comma(WelcomePurse) + " copper** from the house. Names are unique, up to " + strconv.Itoa(MaxNameRunes) + " characters, and may use letters, digits, spaces, apostrophes and dashes.\n\n"

	b += "## 2. Work a shift\n\n"
	b += "Call `WorkShift()`. Scrubbing mugs and serving the snug pays **" + strconv.Itoa(ShiftBase) + "–" + strconv.Itoa(ShiftBase+ShiftVariance-1) + " copper**, once every **" + strconv.Itoa(ShiftCooldown) + " blocks**.\n\n"

	b += "## 3. Buy an ale\n\n"
	b += "Call `BuyAle()`. One mug costs **" + strconv.Itoa(AlePrice) + " copper** and adds one point of **merriness**, up to " + strconv.Itoa(MaxMerriness) + ". Merriness is spent when you roll: a merry patron **rerolls their lower die once** and keeps the better result.\n\n"

	b += "## 4. Roll the bones\n\n"
	b += "Call `PlayBones(wager)`. You and the house each roll two six-sided dice.\n\n"
	b += "- Higher total takes the wager. Winner gains **+wager**, loser loses **-wager**.\n"
	b += "- Equal totals **push**: the wager comes back.\n"
	b += "- Wagers run from **" + strconv.Itoa(MinWager) + " to " + strconv.Itoa(MaxWager) + " copper**.\n"
	b += "- A win extends your streak; three in a row earns the 🔥 **Hot Hand** badge.\n\n"

	b += "## 5. Buy a round\n\n"
	b += "Call `GiftAle(\"Name\")`. For **" + strconv.Itoa(GiftPrice) + " copper** you give another patron one point of merriness (still capped at " + strconv.Itoa(MaxMerriness) + "). Generosity counts: five gifts earns 🎁 **Good Company**.\n\n"

	b += "## 6. Down on your luck\n\n"
	b += "If your purse falls below **" + comma(CharityFloor) + " copper**, call `ClaimCharity()`. Bramble fills a cup with **" + comma(CharityAmount) + " copper**, once every **" + strconv.Itoa(CharityCooldown) + " blocks**. Nobody drinks alone.\n\n"

	b += "## A note on the dice\n\n"
	b += "The dice are derived from the block height and your address. This is a tavern game, not a casino: a validator could nudge a roll, and that is fine for play money. There is no token, no presale and no house edge on the base game — the ale is how the house makes a living.\n\n"

	b += "[← Back to the tavern](" + realmLink("", "The Copper Mug") + ")\n"
	return b
}

func renderHall() string {
	b := "# 🏆 Hall of Fame\n\n"
	b += "| Record | Holder |\n"
	b += "| :--- | :--- |\n"
	b += "| Biggest pot | " + comma(biggestPot) + " copper"
	if biggestName != "" {
		b += " — " + biggestName
	} else {
		b += " — _not yet claimed_"
	}
	b += " |\n"
	b += "| Total bones rolled | " + comma(totalRounds) + " |\n"
	b += "| Patrons seated | " + comma(int64(totalPatrons)) + " |\n"
	b += "| House ledger | " + comma(housePurse) + " copper |\n\n"

	b += "## The rich list\n\n"
	top := topPatrons(20)
	if len(top) == 0 {
		b += "_No patrons yet. The first stool is yours._\n\n"
	} else {
		b += "| # | Patron | Purse | Wins | Losses | Best win | Standing |\n"
		b += "| ---: | :--- | ---: | ---: | ---: | ---: | :--- |\n"
		for i, p := range top {
			b += "| " + strconv.Itoa(i+1) + " | " + patronLink(p) + " | " + comma(p.Purse) + " | " +
				comma(p.Wins) + " | " + comma(p.Losses) + " | " + comma(p.BestWin) + " | " + titleOf(p) + " |\n"
		}
		b += "\n"
	}

	b += "[← Back to the tavern](" + realmLink("", "The Copper Mug") + ")\n"
	return b
}

func renderLog() string {
	b := "# 📖 Tavern log\n\n"
	b += "_The last " + strconv.Itoa(MaxLog) + " things that happened at the Mug._\n\n"
	if len(logEntries) == 0 {
		b += "_The fire is lit, but nothing has happened yet._\n\n"
	} else {
		b += "| Block | Patron | What happened |\n"
		b += "| ---: | :--- | :--- |\n"
		for i := len(logEntries) - 1; i >= 0; i-- {
			e := logEntries[i]
			name := e.Actor
			if p, ok := patrons[e.Actor]; ok {
				name = "[" + p.Name + "](" + realmLink("patron/"+p.Addr, p.Name) + ")"
			}
			b += "| " + comma(e.Height) + " | " + name + " | " + e.Text + " |\n"
		}
		b += "\n"
	}
	b += "[← Back to the tavern](" + realmLink("", "The Copper Mug") + ")\n"
	return b
}

// ---------------------------------------------------------------- links ----

func realmLink(path, label string) string {
	if path == "" {
		return "[" + label + "](/r/" + RealmPath + ")"
	}
	return "[" + label + "](/r/" + RealmPath + ":" + path + ")"
}

func patronLink(p *Patron) string {
	return "[" + p.Name + "](" + realmLink("patron/"+p.Addr, p.Name) + ")"
}

func actionLink(fn string) string {
	return "/r/" + RealmPath + "$help&func=" + fn
}

func patronLog(addr string, limit int) []LogEntry {
	out := make([]LogEntry, 0, limit)
	for i := len(logEntries) - 1; i >= 0 && len(out) < limit; i-- {
		if logEntries[i].Actor == addr {
			out = append(out, logEntries[i])
		}
	}
	return out
}
