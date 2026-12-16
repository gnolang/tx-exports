package campaign

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
)

var botNames = [numBots]string{"Easy", "Normal", "Hard"}

// Render shows the campaign: each chapter and its levels, with what clears
// them, who they face, and what the stars and the first clear give.
func Render(_ string) string {
	var page strings.Builder
	page.WriteString("# King of the Mine — Story\n\n")
	page.WriteString("The story mode of King of the Mine: solo matches against the game's bots, one level after the other. ")
	page.WriteString("Only the levels' settings live here; the game server plays them and keeps each player's stars, so a level costs nothing on chain.\n\n")
	if len(levels) == 0 {
		page.WriteString("No level yet.\n")
		return page.String()
	}
	for i, name := range chapters {
		chapter := int64(i + 1)
		page.WriteString("## Chapter " + strconv.FormatInt(chapter, 10) + " · " + sanitize.InlineText(name) + "\n\n")
		page.WriteString("| # | Level | To clear it | Against | Time | Stars: your hoard | First clear | Rules |\n|---|---|---|---|---|---|---|---|\n")
		for j, story := range levels {
			if story.chapter != chapter {
				continue
			}
			gives := strconv.FormatInt(story.nuggets, 10) + " nuggets"
			if story.title != "" {
				gives += ", title " + story.title
			}
			page.WriteString("| " + strconv.Itoa(j+1) + " | " + sanitize.TableCell(story.name) + " | " + goalText(story) + " | " +
				glossary.RaceName(int(story.botRace)) + ", " + botNames[story.botLevel] + " bot | " +
				strconv.FormatInt(story.seconds/60, 10) + ":" + twoDigits(story.seconds%60) + " | " +
				wholeGems(story.stars[0]) + " · " + wholeGems(story.stars[1]) + " · " + wholeGems(story.stars[2]) + " | " +
				gives + " | " + rulesText(story) + " |\n")
		}
		page.WriteString("\n")
	}
	return page.String()
}

// goalText says what clears a level: its goal, and its second goal if any
// ("Also" in the game).
func goalText(story level) string {
	text := oneGoal(story.goal, story.target, story.botAttacks)
	if story.rules.goal2 != NoGoal {
		second := oneGoal(story.rules.goal2, story.rules.target2, story.botAttacks)
		text += ". Also: " + strings.ToLower(second[:1]) + second[1:]
	}
	return text
}

// oneGoal says what goal asks. A chase names the intruders the bot sends,
// when it sends one kind.
func oneGoal(goal, target, botAttacks int64) string {
	switch goal {
	case GoalWin:
		return "Win the duel"
	case GoalHandMined:
		return "Mine " + wholeGems(target) + " gems by hand"
	case GoalProspectors:
		return "Own " + strconv.FormatInt(target, 10) + " Prospectors"
	case GoalChase:
		switch botAttacks {
		case attackRats:
			return "Chase " + strconv.FormatInt(target, 10) + " rats"
		case attackRaid:
			return "Catch " + strconv.FormatInt(target, 10) + " thieves"
		case attackTrap:
			return "Clear " + strconv.FormatInt(target, 10) + " traps"
		}
		return "Chase " + strconv.FormatInt(target, 10) + " intruders"
	case GoalRaidLoss:
		return "Lose less than " + wholeGems(target) + " gems to raids"
	case GoalTrolls:
		return "Knock out " + strconv.FormatInt(target, 10) + " trolls"
	default:
		return "Win with a hero hired"
	}
}

// rulesText lists what a level changes from a plain duel, "—" for nothing,
// under the names the game gives the level rules.
func rulesText(story level) string {
	levelRules := story.rules
	var out []string
	if levelRules.you != AnyRace {
		out = append(out, "you play as "+glossary.RaceName(int(levelRules.you)))
	}
	if levelRules.tapBP != NeutralBP {
		out = append(out, "taps "+times(levelRules.tapBP))
	}
	if levelRules.buildBP != NeutralBP {
		out = append(out, "building prices "+times(levelRules.buildBP))
	}
	if levelRules.prodBP != NeutralBP {
		out = append(out, "production "+times(levelRules.prodBP))
	}
	if levelRules.botProdBP != NeutralBP {
		out = append(out, "their production "+times(levelRules.botProdBP))
	}
	if levelRules.botStock != story.stock {
		out = append(out, "their head start "+wholeGems(levelRules.botStock)+" gems")
	}
	if levelRules.flags&NoTap != 0 {
		out = append(out, "no tapping")
	}
	if levelRules.flags&NoChase != 0 {
		out = append(out, "no chasing")
	}
	if len(out) == 0 {
		return "—"
	}
	return strings.Join(out, ", ")
}

// times writes a multiplier in basis points: x2, /2, or as a percentage change.
func times(bp int64) string {
	switch {
	case bp%NeutralBP == 0:
		return "x" + strconv.FormatInt(bp/NeutralBP, 10)
	case NeutralBP%bp == 0:
		return "/" + strconv.FormatInt(NeutralBP/bp, 10)
	case bp > NeutralBP:
		return "+" + strconv.FormatInt((bp-NeutralBP)/100, 10) + "%"
	}
	return "-" + strconv.FormatInt((NeutralBP-bp)/100, 10) + "%"
}

// wholeGems writes milli-gems as whole gems, truncated, with thousands
// separated.
func wholeGems(milliGems int64) string {
	text := strconv.FormatInt(milliGems/1000, 10)
	for i := len(text) - 3; i > 0; i -= 3 {
		text = text[:i] + "," + text[i:]
	}
	return text
}

func twoDigits(number int64) string {
	if number < 10 {
		return "0" + strconv.FormatInt(number, 10)
	}
	return strconv.FormatInt(number, 10)
}
