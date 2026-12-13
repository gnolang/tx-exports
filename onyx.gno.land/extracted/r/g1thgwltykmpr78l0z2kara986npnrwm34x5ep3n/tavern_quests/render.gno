package tavern_quests

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn"
)

const webPath = "/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_quests"
const hearthPath = "/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn"
const claimLink = "[Claim weekly quest](" + webPath + "$help&func=ClaimWeekly)"
const nav = "[Tavern Quests](" + webPath + ") · [Hearth](" + hearthPath + ") · [How to claim](" + webPath + ":guide)\n\n"

// Render displays the weekly quest, its guide, or a fallback page.
func Render(path string) string {
	switch path {
	case "", "/":
		return nav + renderHome()
	case "guide":
		return nav + renderGuide()
	}
	return nav + "# Not found\n\nThis page could not be found. [Return to Tavern Quests](" + webPath + ").\n"
}

func renderHome() string {
	var out strings.Builder
	out.WriteString(ufmt.Sprintf("# Tavern Quests\n\n**Current UTC week:** %d\n\n", CurrentWeek()))
	out.WriteString("Check in at the Hearth this week and keep an active check-in streak to claim once this week. " +
		"Earn 10 Quest Points, 15 with a streak of 3 or more, or 20 with a streak of 7 or more.\n\n")
	out.WriteString(claimLink + "\n\n")
	out.WriteString("## Recent Claims\n\n")
	out.WriteString(renderRecentClaims())
	out.WriteString("\n## Top 20 Quest Leaderboard\n\n")
	out.WriteString(renderLeaderboard())
	return out.String()
}

func regularName(addr address) string {
	reg, _ := tavern_inn.GetRegular(addr)
	if name := sanitize.TableCell(reg.Nickname); name != "" {
		return name
	}
	return addr.String()
}

func renderRecentClaims() string {
	if claimsCount == 0 {
		return "No quests claimed yet.\n"
	}
	var out strings.Builder
	out.WriteString("| UTC week | Regular | Quest Points earned |\n| ---: | --- | ---: |\n")
	for i := 0; i < claimsCount && i < 10; i++ {
		claim := recentClaim(i)
		out.WriteString(ufmt.Sprintf("| %d | %s | %d |\n", claim.week, regularName(claim.addr), claim.points))
	}
	return out.String()
}

func renderLeaderboard() string {
	if topByPoints.count == 0 {
		return "No ranked quest profiles yet.\n"
	}
	var out strings.Builder
	out.WriteString("| Rank | Regular | Total Quest Points |\n| ---: | --- | ---: |\n")
	for i := 0; i < topByPoints.count; i++ {
		entry := topByPoints.entries[i]
		out.WriteString(ufmt.Sprintf("| %d | %s | %d |\n", i+1, regularName(entry.addr), entry.score))
	}
	return out.String()
}

func renderGuide() string {
	return "# How to Claim\n\n" +
		"1. Check in at the [Hearth](" + hearthPath + ") during the current UTC week using the address you will claim with.\n" +
		"2. While your Hearth check-in streak is active, use the " + claimLink + " link. Submit a direct wallet call with zero attached coins.\n" +
		"3. Claim once per week. Claiming in consecutive weeks builds your quest streak.\n\n" +
		"Weeks begin Thursday at 00:00 UTC, measured in seven-day intervals from the Unix epoch.\n\n" +
		"| Active Hearth streak | Quest Points |\n| ---: | ---: |\n| 1–2 days | 10 |\n| 3–6 days | 15 |\n| 7 or more days | 20 |\n\n" +
		"## Command Line\n\nSet `RPC`, `CHAIN_ID`, `KEY`, `GAS_FEE`, and `GAS_WANTED` for your network and wallet.\n\n" +
		"```sh\nQUESTS=gno.land" + webPath + "\n" +
		"gnokey maketx call -remote \"$RPC\" -chainid \"$CHAIN_ID\" -gas-fee \"$GAS_FEE\" -gas-wanted \"$GAS_WANTED\" -broadcast -pkgpath \"$QUESTS\" -func ClaimWeekly \"$KEY\"\n```\n"
}
