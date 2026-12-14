package game

import (
	"strconv"
	"strings"

	"gno.land/p/nym-kingofthemine042/art/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// The pictures and buttons of the Render pages:
// the game's drawings, from the art package as SVG data URLs (the only
// images gnoweb shows from a realm), gnoweb's columns and buttons, and
// links that open a transaction in gnoweb ("$help&func=…") for a player who
// signed in with a wallet.

// raceArt is the mascot of each race.
var raceArt = [numRaces]string{"gnome-tinkerer", "goblin-raider", "dwarf-warden", "sprite-swarm"}

// Where gnoweb shows the pages and takes the calls of this realm. A new
// version of this realm changes gamePath.
const gamePath = "/r/nym-kingofthemine042/game/v1"

func picture(name string) string {
	return "![](" + art.DataURL(name) + ")"
}

// faceOf is the drawing a player shows: their avatar, or else the mascot of
// the race of their last match.
func faceOf(id uint64) string {
	playerProfile := profileOf(id)
	if avatar := avatarOf(playerProfile); avatar >= 0 {
		return avatars[avatar].drawing
	}
	if playerProfile.race > 0 {
		return raceArt[playerProfile.race-1]
	}
	return raceArt[0]
}

// columns lays out blocks of markdown side by side.
func columns(blocks []string) string {
	return "<gno-columns>\n\n" + strings.Join(blocks, "\n\n<gno-columns-sep>\n\n") + "\n\n</gno-columns>\n\n"
}

func button(href, label string) string {
	return `<gno-button href="` + href + `" label="` + label + `" />`
}

// xpBar draws the experience gained within a level, in ten steps.
func xpBar(into, next int64) string {
	full := 0
	if next > 0 {
		full = int(into * 10 / next)
	}
	return strings.Repeat("▰", full) + strings.Repeat("▱", 10-full)
}

// podium shows the first three players of a ranking board, with their faces.
func podium(board int) string {
	var blocks []string
	boards[board].IterateByOffset(0, 3, func(key, _ string) bool {
		id := rankedID(key)
		score := strconv.FormatInt(players.Elo(id, uint8(board)), 10) + " rating"
		if board == levelBoard {
			score = "Level " + strconv.FormatInt(levelOf(profileOf(id).xp), 10)
		}
		blocks = append(blocks, picture(faceOf(id))+"\n\n**"+strconv.Itoa(len(blocks)+1)+".** "+playerLink(id)+"\n\n"+score)
		return false
	})
	if len(blocks) == 0 {
		return ""
	}
	return columns(blocks)
}

// profileLinks lists the transactions a player who signed in with a wallet
// can send from gnoweb: their first name and each avatar.
func profileLinks() string {
	var links strings.Builder
	links.WriteString("## Your card\n\n")
	links.WriteString("> [!TIP] Signed in with a wallet?\n")
	links.WriteString("> These links open a transaction for your wallet. Players who signed in by email change their name and avatar on their card, in the game.\n\n")
	links.WriteString(button(gamePath+"$help&func=SetName", "Choose your name") + "\n\n")
	links.WriteString("Your first name, from level " + strconv.FormatInt(NameLevel, 10) + ". A new name after that is bought in the shop, with diamonds.\n\n")
	links.WriteString("Avatars, with the level each needs: ")
	for i, avatar := range avatars {
		if i > 0 {
			links.WriteString(" · ")
		}
		links.WriteString("[" + avatar.name + "](" + gamePath + "$help&func=SetAvatar&avatar=" + strconv.Itoa(i) + ")")
		if avatar.level > 1 {
			links.WriteString(" (" + strconv.FormatInt(avatar.level, 10) + ")")
		}
	}
	links.WriteString("\n")
	return links.String()
}
