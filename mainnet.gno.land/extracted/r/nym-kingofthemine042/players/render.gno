package players

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
)

const latestOnHome = 10

// Render shows the registry: "" for the summary, "player/{id}" for a player.
func Render(path string) string {
	if strings.HasPrefix(path, "player/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "player/"), 10, 64)
		if err != nil {
			return "# Player not found\n"
		}
		return renderPlayer(id)
	}
	return renderHome()
}

func renderHome() string {
	var page strings.Builder
	page.WriteString("# King of the Mine — Players\n\n")
	page.WriteString("The permanent registry of King of the Mine players: addresses, names and ratings.\n\n")
	page.WriteString("- Players: " + strconv.Itoa(records.Size()) + "\n")
	if gameRealm != "" {
		page.WriteString("- Game realm: `" + sanitize.InlineText(gameRealm) + "`\n")
	}
	if shopRealm != "" {
		page.WriteString("- Shop realm, which sells new names: `" + sanitize.InlineText(shopRealm) + "`\n")
	}
	page.WriteString("\n## Latest players\n\n")
	if records.Size() == 0 {
		page.WriteString("No player yet.\n")
		return page.String()
	}
	records.ReverseIterateByOffset(0, latestOnHome, func(key, encoded string) bool {
		player := decodePlayer(codec.Atou(key), encoded)
		page.WriteString("- [" + displayName(player) + "](:player/" + strconv.FormatUint(player.id, 10) + ")\n")
		return false
	})
	return page.String()
}

func renderPlayer(id uint64) string {
	player, ok := lookupPlayer(id)
	if !ok {
		return "# Player not found\n"
	}
	var page strings.Builder
	page.WriteString("# " + displayName(player) + "\n\n")
	if rankedFlag(player.id) {
		page.WriteString("- Ranked\n")
	} else {
		page.WriteString("- Unranked (guest or bot)\n")
	}
	// A format a later game realm adds shows as "format 2" (glossary.FormatName).
	if encoded, ok := ratings.Get(idKey(player.id)); ok {
		for format := 0; format*ratingWidth < len(encoded); format++ {
			page.WriteString("- Rating in " + glossary.FormatName(format) + ": " + strconv.FormatInt(eloOf(player.id, uint8(format)), 10) + "\n")
		}
	}
	return page.String()
}

func displayName(player playerRecord) string {
	if player.name == "" {
		return "Player #" + strconv.FormatUint(player.id, 10)
	}
	return sanitize.InlineText(player.name)
}
