package game

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

const (
	recentOnHome = 20
	milliPerGem  = 1000
)

// Render shows the results in gnoweb: "" for the latest matches,
// "match/{id}" for one match, "player/{id}" for one player, "ranking" for
// the best players of the season running, and "ranking?season={n}" for
// those of a season gone.
func Render(path string) string {
	switch {
	case path == "ranking":
		return renderRanking(currentSeason().number)
	case strings.HasPrefix(path, "ranking?season="):
		number, err := strconv.ParseInt(strings.TrimPrefix(path, "ranking?season="), 10, 64)
		if err == nil && number >= 0 && number <= currentSeason().number {
			return renderRanking(number)
		}
		return "# Season not found\n"
	case strings.HasPrefix(path, "match/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "match/"), 10, 64)
		if match, ok := getResult(id); err == nil && ok {
			return renderResult(match)
		}
		if err == nil && isRecorded(id) {
			return "# Match #" + strconv.FormatUint(id, 10) + "\n\n" +
				"This realm keeps the last " + strconv.Itoa(recentKept) + " results. This one, with its proof, is in the MatchRecorded event of the transaction that recorded it, in the chain's history.\n"
		}
		return "# Match not found\n"
	case strings.HasPrefix(path, "player/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "player/"), 10, 64)
		if _, ok := players.Player(id); err == nil && ok {
			return renderPlayer(id)
		}
		return "# Player not found\n"
	}
	return renderHome()
}

func renderHome() string {
	var page strings.Builder
	page.WriteString("# King of the Mine\n\n")
	page.WriteString(columns([]string{
		picture("goblin-raider") + "\n\n" + picture("gnome-tinkerer"),
		"**Two gem mines. 3 or 5 minutes. The biggest hoard wins.**\n\n" +
			"A competitive economy game of cave creatures and gem mines: dig your mine, raid your rivals, send rats and cave-ins, guard your gems. " +
			"The game server referees each match, so playing costs nothing; the result, the ratings and the levels are kept here, on chain.\n\n" +
			count(int(resultCount), "match", "matches") + " on record · " + count(boards[levelBoard].Size(), "ranked player", "ranked players") + "\n\n" +
			button(gamePath+":ranking", "See the ranking"),
	}))
	number := currentSeason().number
	if top := podium(0, number); top != "" {
		page.WriteString("## Best duellists · " + seasonName(number) + "\n\n" + top)
	}
	page.WriteString("## Latest matches\n\n")
	if len(recent) == 0 {
		page.WriteString("No match yet.\n\n")
	} else {
		shown := 0
		latest(func(match *result) bool {
			page.WriteString("- " + matchLink(match.id, match.format, match.length) + " — " + outcome(match) + "\n")
			shown++
			return shown >= recentOnHome
		})
		page.WriteString("\n")
	}
	page.WriteString(profileLinks())
	return page.String()
}

func renderResult(match *result) string {
	var page strings.Builder
	page.WriteString("# Match #" + strconv.FormatUint(match.id, 10) + "\n\n")
	page.WriteString(glossary.FormatName(match.format) + " · " + lengthName(match.length))
	if match.ranked {
		page.WriteString(" · ranked")
	}
	page.WriteString("\n\n**" + outcome(match) + "**\n\n")
	var teams []string
	for team := 0; team < 2; team++ {
		var cell strings.Builder
		cell.WriteString("**Team " + strconv.Itoa(team+1))
		if match.winner == team {
			cell.WriteString(" · winner")
		}
		cell.WriteString("**\n\n")
		for _, seat := range match.players {
			if seat.team == team {
				cell.WriteString(picture(raceArt[seat.race]) + "\n\n" + seatLink(seat) + " — " + gemsWithTenths(seat.score) + " gems\n\n")
			}
		}
		teams = append(teams, cell.String())
	}
	page.WriteString(columns(teams))
	page.WriteString("| Player | Team | Race | Gems | Produced | Rating | XP |\n|---|---|---|---|---|---|---|\n")
	for _, seat := range match.players {
		rating := "—"
		if match.ranked {
			rating = signed(seat.eloDelta)
		}
		page.WriteString("| " + seatLink(seat) + " | " + strconv.Itoa(seat.team+1) + " | " + glossary.RaceName(seat.race) + " | " +
			gemsWithTenths(seat.score) + " | " + gemsWithTenths(seat.produced) + " | " + rating + " | +" + strconv.FormatInt(seat.xp, 10) + " |\n")
	}
	if match.proof != "" {
		page.WriteString("\nProof: `" + match.proof + "`, the sha256 of the game server's journal of this match's moves. Fetch the journal from the server, hash it, and replay it with the open referee to check this result.\n")
	}
	return page.String()
}

func renderPlayer(id uint64) string {
	var page strings.Builder
	page.WriteString("# " + displayName(id) + "\n\n")
	playerProfile := profileOf(id)
	_, into, next := progress(playerProfile.xp)
	var card strings.Builder
	card.WriteString("**" + levelText(id) + "** — " + strconv.FormatInt(into, 10) + " / " + strconv.FormatInt(next, 10) + " XP to the next level\n\n")
	card.WriteString(xpBar(into, next) + "\n\n")
	if avatar := avatarOf(playerProfile); avatar >= 0 {
		card.WriteString("Avatar: " + avatars[avatar].name + "\n\n")
	}
	card.WriteString("Matches: " + strconv.FormatInt(playerProfile.matches, 10) + ", wins: " + strconv.FormatInt(playerProfile.wins, 10) + "\n\n")
	number := currentSeason().number
	var ratings, allTime []string
	for format := 0; format < numFormats; format++ {
		rating := strconv.FormatInt(playerProfile.seasonRating(format, number), 10) + " in " + glossary.FormatName(format)
		if rank := rankOf(playerProfile, id, format, number); rank > 0 {
			rating += " (#" + strconv.Itoa(rank) + ")"
		}
		ratings = append(ratings, rating)
		allTime = append(allTime, strconv.FormatInt(players.Elo(id, uint8(format)), 10)+" in "+glossary.FormatName(format))
	}
	card.WriteString(seasonName(number) + " rating: " + strings.Join(ratings, ", "))
	if !players.IsRanked(id) {
		card.WriteString(" (guests and bots are not ranked)")
	}
	card.WriteString("\n\nAll-time rating: " + strings.Join(allTime, ", "))
	page.WriteString(columns([]string{picture(faceOf(id)), card.String()}))
	page.WriteString(seasonsTable(id, playerProfile))
	page.WriteString("## Latest matches\n\n")
	last := playerProfile.lastMatches()
	for _, entry := range last {
		text := "Lost"
		switch entry.outcome {
		case 1:
			text = "Won"
		case 0:
			text = "Draw"
		}
		if entry.ranked {
			text += ", " + signed(entry.eloDelta) + " rating"
		}
		page.WriteString("- " + matchLink(entry.id, entry.format, entry.length) + " — " + text + ", +" + strconv.FormatInt(entry.xp, 10) + " XP\n")
	}
	if len(last) == 0 {
		page.WriteString("No match yet.\n")
	}
	return page.String()
}

// seasonsTable lists the seasons a player played ranked, newest first,
// pastSeasonsListed at most: their rating and rank in each format.
func seasonsTable(id uint64, playerProfile profile) string {
	played := seasonsOf(id, playerProfile, pastSeasonsListed)
	if len(played) == 0 {
		return ""
	}
	var table strings.Builder
	table.WriteString("## Seasons\n\n| Season |")
	for format := 0; format < numFormats; format++ {
		table.WriteString(" " + glossary.FormatName(format) + " |")
	}
	table.WriteString("\n|---|" + strings.Repeat("---|", numFormats) + "\n")
	for _, entry := range played {
		table.WriteString("| [" + seasonName(entry.number) + "](:ranking?season=" + strconv.FormatInt(entry.number, 10) + ") |")
		for format := 0; format < numFormats; format++ {
			cell := "—"
			if entry.in[format] {
				cell = strconv.FormatInt(entry.ratings[format], 10)
				if rank := seasonRank(format, entry.number, entry.ratings[format], id); rank > 0 {
					cell += " (#" + strconv.Itoa(rank) + ")"
				}
			}
			table.WriteString(" " + cell + " |")
		}
		table.WriteString("\n")
	}
	return table.String() + "\n"
}

// outcome says who won: by name in 1v1, by team in 2v2.
func outcome(match *result) string {
	if match.winner < 0 {
		return "Draw"
	}
	var winners []string
	for _, seat := range match.players {
		if seat.team == match.winner {
			winners = append(winners, seatName(seat, false))
		}
	}
	text := strings.Join(winners, " and ") + " won"
	if match.surrenderTeam >= 0 {
		text += ": team " + strconv.Itoa(match.surrenderTeam+1) + " surrendered"
	}
	return text
}

func matchLink(matchID uint64, format, length int) string {
	id := strconv.FormatUint(matchID, 10)
	return "[Match #" + id + "](:match/" + id + ") " + glossary.FormatName(format) + " · " + lengthName(length)
}

// seatLink names the player of a seat, with a link to their page; a guest
// or a bot, kept off chain, has none.
func seatLink(seat resultPlayer) string {
	return seatName(seat, true)
}

func seatName(seat resultPlayer, link bool) string {
	if seat.kind != onChain {
		return "a " + seat.kind.String()
	}
	if link {
		return playerLink(seat.playerID)
	}
	return displayName(seat.playerID)
}

func playerLink(id uint64) string {
	return "[" + displayName(id) + "](:player/" + strconv.FormatUint(id, 10) + ")"
}

// displayName is a player's pseudonym, escaped: players choose it.
func displayName(id uint64) string {
	if name := playerName(id); name != "" {
		return sanitize.TableCell(name)
	}
	return "Player #" + strconv.FormatUint(id, 10)
}

// gemsWithTenths writes milli-gems as gems, with one decimal, truncated.
func gemsWithTenths(milliGems int64) string {
	sign := ""
	if milliGems < 0 {
		sign, milliGems = "-", -milliGems
	}
	return sign + strconv.FormatInt(milliGems/milliPerGem, 10) + "." + strconv.FormatInt(milliGems%milliPerGem/100, 10)
}

func count(number int, one, many string) string {
	if number == 1 {
		return "1 " + one
	}
	return strconv.Itoa(number) + " " + many
}

func signed(value int64) string {
	if value > 0 {
		return "+" + strconv.FormatInt(value, 10)
	}
	return strconv.FormatInt(value, 10)
}

// lengthName is the name of a match length: "3 min", "5 min", or "15 min"
// for the length that is closed to new matches.
func lengthName(length int) string {
	switch length {
	case 1:
		return "5 min"
	case 2:
		return "15 min"
	}
	return "3 min"
}
