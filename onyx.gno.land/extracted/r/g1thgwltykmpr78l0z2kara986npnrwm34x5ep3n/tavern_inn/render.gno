package tavern_inn

import (
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const webPath = "/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn"

const nav = "[Hearth](" + webPath + ") · [Leaderboard](" + webPath + ":leaderboard) · [Recent feed](" + webPath + ":hearth) · [How to join](" + webPath + ":guide)\n\n"

// Render displays the Hearth, rankings, activity, regular profiles, and guide.
func Render(path string) string {
	switch path {
	case "", "/":
		return nav + renderHome()
	case "leaderboard":
		return nav + renderLeaderboard()
	case "hearth":
		return nav + "# Hearth Feed\n\n" + renderFeed(feedLimit)
	case "guide":
		return nav + renderGuide()
	}
	const prefix = "regular/"
	if len(path) == len(prefix)+40 && strings.HasPrefix(path, prefix) {
		addr := address(path[len(prefix):])
		if validAddress(addr) {
			if profile, ok := GetRegular(addr); ok {
				return nav + renderProfile(profile)
			}
		}
	}
	return nav + "# Not found\n\nThis page or regular could not be found. [Return to the Hearth](" + webPath + ").\n"
}

func profileLink(addr address) string {
	key := addr.String()
	return "[" + key + "](" + webPath + ":regular/" + key + ")"
}

func renderHome() string {
	var out strings.Builder
	regularCount, checkIns, cheers, checkedInToday := Stats()
	out.WriteString("# The Hearth\n\nPick a drink, build a daily streak, and raise a glass to another regular.\n\n")
	out.WriteString(ufmt.Sprintf("**Total Regulars:** %d · **Checked In Today:** %d · **Total Check-Ins:** %d · **Glasses Raised:** %d\n\n",
		regularCount, checkedInToday, checkIns, cheers))
	out.WriteString("[Check in](" + webPath + "$help&func=CheckIn&drink=tea) · [Raise a glass](" + webPath + "$help&func=RaiseGlass)\n\n")
	out.WriteString("## Today's Regulars\n\n")
	if checkedInToday == 0 {
		out.WriteString("No one has checked in today.\n\n")
	} else {
		for i := int64(0); i < checkedInToday && i < todayLimit; i++ {
			out.WriteString("- " + profileLink(todayAddrs[i]) + "\n")
		}
		if checkedInToday > todayLimit {
			out.WriteString(ufmt.Sprintf("\nShowing the first %d of %d check-ins today.\n", todayLimit, checkedInToday))
		}
		out.WriteString("\n")
	}
	out.WriteString("## Latest from the Hearth\n\n")
	out.WriteString(renderFeed(10))
	return out.String()
}

func renderFeed(limit int) string {
	if feedCount == 0 {
		return "No activity yet.\n"
	}
	var out strings.Builder
	out.WriteString("| UTC day | Activity | Regular | Detail | Toast |\n| --- | --- | --- | --- | --- |\n")
	var lastDay int64
	var dayLabel string
	for i := 0; i < feedCount && i < limit; i++ {
		event := recentFeed(i)
		if event.Day != lastDay {
			lastDay = event.Day
			dayLabel = time.Unix(lastDay*secondsPerDay, 0).UTC().Format("2006-01-02")
		}
		activity, detail := "Check-in", sanitize.TableCell(event.Drink)
		if event.Kind == "cheers" {
			activity, detail = "Raised a glass", "To "+profileLink(event.Target)
		}
		out.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s |\n",
			dayLabel, activity, profileLink(event.Actor), detail, sanitize.TableCell(event.Note)))
	}
	return out.String()
}

func renderLeaderboard() string {
	var out strings.Builder
	out.WriteString("# Tavern Leaderboard\n\nScores are ranked in descending order. Gno addresses break ties in ascending order.\n")
	out.WriteString(renderRanking("Inn Points", &topByPoints, false))
	out.WriteString(renderRanking("Best Streak", &topByBestStreak, true))
	out.WriteString(renderRanking("Hospitality", &topByHospitality, false))
	return out.String()
}

func renderRanking(name string, board *leaderboard, showStreak bool) string {
	var out strings.Builder
	out.WriteString("\n## " + name + "\n\n")
	if board.count == 0 {
		out.WriteString("No regulars yet.\n")
		return out.String()
	}
	if showStreak {
		out.WriteString("| Rank | Regular | Best Streak | Title | Active Streak |\n| ---: | --- | ---: | --- | ---: |\n")
	} else {
		column := name
		if name == "Hospitality" {
			column = "Cheers Received"
		}
		out.WriteString("| Rank | Regular | " + column + " |\n| ---: | --- | ---: |\n")
	}
	day := currentDay()
	for i := 0; i < board.count; i++ {
		entry := board.entries[i]
		out.WriteString(ufmt.Sprintf("| %d | %s | %d |", i+1, profileLink(entry.addr), entry.score))
		if showStreak {
			active := effectiveStreak(day, entry.lastCheckInDay, entry.currentStreak)
			out.WriteString(ufmt.Sprintf(" %s | %d |", titleFor(entry.score), active))
		}
		out.WriteString("\n")
	}
	return out.String()
}

func renderProfile(profile Regular) string {
	name := sanitize.InlineText(profile.Nickname)
	if name == "" {
		name = profile.Addr.String()
	}
	return ufmt.Sprintf("# Regular Profile\n\n**%s** · %s\n\nAddress: %s\n\n"+
		"- Active Streak: %d\n- Best Streak: %d\n- Total Check-Ins: %d\n- Inn Points: %d\n"+
		"- Cheers Given: %d\n- Cheers Received: %d\n- Favorite Drink: %s\n\n"+
		"[Raise a glass to this regular](%s$help&func=RaiseGlass&target=%s)\n",
		name, titleFor(profile.BestStreak), profile.Addr.String(),
		EffectiveStreak(profile.Addr), profile.BestStreak, profile.TotalCheckIns, profile.InnPoints,
		profile.CheersGiven, profile.CheersReceived, sanitize.InlineText(profile.FavoriteDrink),
		webPath, profile.Addr.String())
}

func renderGuide() string {
	return "# How to Join\n\n" +
		"- Check in once per UTC day with an ale, mead, cider, tea, or coffee. A toast is optional.\n" +
		"- Earn 10 Inn Points plus your active streak, with a maximum streak bonus of 14 points per check-in.\n" +
		"- Keep a streak by checking in on consecutive days. The active streak expires after a full missed UTC day. Your best streak and title persist.\n" +
		"- Registered regulars can raise one glass per UTC day to another regular. They receive 2 Inn Points and 1 Hospitality point.\n" +
		"- Notes are limited to 120 characters and 240 bytes. A nickname can be 1–24 safe characters.\n" +
		"- Use a direct wallet call with no attached coins. Network transaction fees can still apply.\n\n" +
		"## Keeper Titles\n\n" +
		"| Best streak | Title |\n| ---: | --- |\n| 1 | Wayfarer |\n| 3 | Regular |\n| 7 | Hearthkeeper |\n| 14 | Tavern Legend |\n| 30 | Immortal Patron |\n\n" +
		"## Command Line\n\nSet `RPC`, `CHAIN_ID`, `KEY`, `GAS_FEE`, and `GAS_WANTED` for your network and wallet. Set `TARGET` to another registered address.\n\n" +
		"```sh\nTAVERN=gno.land" + webPath + "\n" +
		"gnokey maketx call -remote \"$RPC\" -chainid \"$CHAIN_ID\" -gas-fee \"$GAS_FEE\" -gas-wanted \"$GAS_WANTED\" -broadcast -pkgpath \"$TAVERN\" -func CheckIn -args tea -args 'Good evening!' \"$KEY\"\n" +
		"gnokey maketx call -remote \"$RPC\" -chainid \"$CHAIN_ID\" -gas-fee \"$GAS_FEE\" -gas-wanted \"$GAS_WANTED\" -broadcast -pkgpath \"$TAVERN\" -func RaiseGlass -args \"$TARGET\" -args 'Cheers!' \"$KEY\"\n" +
		"gnokey maketx call -remote \"$RPC\" -chainid \"$CHAIN_ID\" -gas-fee \"$GAS_FEE\" -gas-wanted \"$GAS_WANTED\" -broadcast -pkgpath \"$TAVERN\" -func SetNickname -args 'Tea Keeper' \"$KEY\"\n```\n\n" +
		"## Retention Roadmap\n\n" +
		"At three months, explore opt-in weekly quests in a separate `tavern_quests` realm that reads Tavern Inn profiles. " +
		"At six months, explore seasonal quests and track repeat participation. Quests would use no escrow.\n"
}
