package emerge

import (
	"strconv"
	"strings"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v3/emerge_elo"
)

// Render renders Emerge's live leaderboards, player profiles, GRC721 trophy case, and GNOT wager rooms in gnoweb.
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")

	if path == "trophies" {
		return renderTrophies()
	}
	if path == "clans" {
		return renderClans()
	}
	if path == "bounty" {
		return renderBounty()
	}
	if path == "wagers" {
		return renderWagers()
	}
	if path == "matches" {
		return renderMatches(30)
	}
	if strings.HasPrefix(path, "map/") {
		m := strings.TrimPrefix(path, "map/")
		if !emerge_elo.IsValidMap(m) {
			return "# Unknown Arena Map\n\nValid maps: `garden`, `desk`, `maple`, `sunstone`, `saltworks`, `drill`, `sandpit`.\n"
		}
		return renderFilteredBoard("Arena Map: "+strings.ToUpper(m), "map:"+m)
	}
	if strings.HasPrefix(path, "mode/") {
		mo := strings.TrimPrefix(path, "mode/")
		if !emerge_elo.IsValidMode(mo) {
			return "# Unknown Mode\n\nValid modes: `zones`, `ffa`, `tdm`, `ctf`, `plant`, `br`.\n"
		}
		return renderFilteredBoard("Mode: "+strings.ToUpper(mo), "mode:"+mo)
	}
	if strings.HasPrefix(path, "player/") {
		addrStr := strings.TrimPrefix(path, "player/")
		return renderPlayer(addrStr)
	}
	if strings.HasPrefix(path, "wager/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "wager/"))
		if err != nil {
			return "# Invalid Wager ID\n"
		}
		return renderSingleWager(id)
	}

	var b strings.Builder
	b.WriteString("# Emerge Arena — On-Chain Leaderboard, Clans, Bounties & Wagers\n\n")
	b.WriteString("Fast-movement browser & Android arena shooter backed by Gno.land (`emerge_elo` + Clans + Daily Bounties + `GRC721` trophies + `GNOT` escrow rooms).\n\n")
	b.WriteString("Views: **Overview** · [Clans](?clans) · [Daily Bounty](?bounty) · [Matches](?matches) · [GRC721 Trophies](?trophies) · [GNOT Wager Rooms](?wagers) · ")
	b.WriteString("Maps: [Garden](?map/garden) / [Desk](?map/desk) / [Maple](?map/maple) / [Sunstone](?map/sunstone) / [Saltworks](?map/saltworks) / [Drill](?map/drill) / [Sandpit](?map/sandpit) · ")
	b.WriteString("Modes: [Takeover](?mode/zones) / [FFA](?mode/ffa) / [TDM](?mode/tdm) / [CTF](?mode/ctf) / [Plant](?mode/plant) / [Royale](?mode/br)\n\n")

	spec := activeBountyForDay(currentDayEpoch())
	b.WriteString("> **Today's Arena Bounty — " + spec.Title + " (+" + strconv.Itoa(spec.BonusELO) + " ELO):** " + spec.Desc + "\n\n")

	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString("| Tracked Players | " + strconv.Itoa(PlayerCount()) + " |\n")
	b.WriteString("| Active Clans | " + strconv.Itoa(ClanCount()) + " |\n")
	b.WriteString("| Recorded Matches | " + strconv.Itoa(MatchCount()) + " |\n")
	b.WriteString("| GRC721 Trophies Minted | " + strconv.FormatInt(TrophySupply(), 10) + " |\n")
	b.WriteString("| Total GNOT Wagered | " + formatGnot(TotalWageredUgnot()) + " |\n\n")

	b.WriteString("## Global Top 20 ELO Leaderboard\n\n")
	b.WriteString(renderLeaderboardTable(""))

	b.WriteString("\n## Active & Recent GNOT Wager Rooms\n\n")
	b.WriteString(renderWagerTable(5))

	b.WriteString("\n## Recent Arena Matches\n\n")
	b.WriteString(renderMatchTable(10))

	return b.String()
}

func renderFilteredBoard(title, filter string) string {
	var b strings.Builder
	b.WriteString("# Emerge — " + title + "\n\n")
	b.WriteString(renderLeaderboardTable(filter))
	return b.String()
}

func renderLeaderboardTable(filter string) string {
	top := topPlayers(filter, 20)
	if len(top) == 0 {
		return "_No matches recorded for this board yet. Play a round of Emerge and submit your result!_\n"
	}
	var b strings.Builder
	b.WriteString("| # | Callsign | Tier | ELO | W / M | K / D | Best Streak | Trophies |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	for i, p := range top {
		badge := ""
		if p.Verified {
			badge = " ✓"
		}
		clanPrefix := ""
		if p.ClanTag != "" {
			clanPrefix = "`[" + p.ClanTag + "]` "
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | ")
		b.WriteString(clanPrefix + "**" + p.Callsign + "**" + badge + " (`" + shortAddr(p.Addr.String()) + "`) | ")
		b.WriteString(emerge_elo.RankTier(p.Rating) + " | ")
		b.WriteString(strconv.Itoa(p.Rating) + " | ")
		b.WriteString(strconv.Itoa(p.Wins) + " / " + strconv.Itoa(p.Matches) + " | ")
		b.WriteString(strconv.Itoa(p.Kills) + " / " + strconv.Itoa(p.Deaths) + " | ")
		b.WriteString(strconv.Itoa(p.BestStreak) + " | ")
		b.WriteString(strconv.Itoa(len(p.Badges)) + " |\n")
	}
	return b.String()
}

func renderPlayer(addrStr string) string {
	v := players.Get(strings.TrimSpace(addrStr))
	if v == nil {
		return "# Player Not Found\n\nAddress `" + addrStr + "` has not registered a profile or recorded a match yet.\n"
	}
	p := v.(*PlayerProfile)
	var b strings.Builder
	ver := "Unverified"
	if p.Verified {
		ver = "Verified Callsign ✓"
	}
	b.WriteString("# " + p.Callsign + " (" + ver + ")\n\n")
	clanLine := "None"
	if p.ClanTag != "" {
		clanLine = "`[" + p.ClanTag + "]`"
	}
	b.WriteString("- **Address:** `" + p.Addr.String() + "`\n")
	b.WriteString("- **Clan:** " + clanLine + " · **Daily Bounties:** " + strconv.Itoa(p.BountiesDone) + " completed (streak " + strconv.Itoa(p.BountyStreak) + ")\n")
	b.WriteString("- **Rank:** **" + emerge_elo.RankTier(p.Rating) + "** (" + strconv.Itoa(p.Rating) + " ELO · Peak " + strconv.Itoa(p.PeakRating) + ")\n")
	b.WriteString("- **Loadout:** `" + strings.ToUpper(p.Primary) + "` + `" + strings.ToUpper(p.Secondary) + "` · Skin `" + p.Color + "`\n")
	b.WriteString("- **Record:** " + strconv.Itoa(p.Wins) + " wins / " + strconv.Itoa(p.Matches) + " matches · " + strconv.Itoa(p.Kills) + " kills / " + strconv.Itoa(p.Deaths) + " deaths · Best streak " + strconv.Itoa(p.BestStreak) + "\n\n")

	b.WriteString("## Earned GRC721 Trophy Skins (" + strconv.Itoa(len(p.Badges)) + "/6)\n\n")
	if len(p.Badges) == 0 {
		b.WriteString("_No GRC721 trophies unlocked yet._\n")
	} else {
		b.WriteString("| Token ID | Badge | Unlocked Skin |\n|---|---|---|\n")
		for i, key := range p.Badges {
			spec, _ := findAchievement(key)
			tid := ""
			if i < len(p.TokenIDs) {
				tid = p.TokenIDs[i]
			}
			b.WriteString("| #" + tid + " | **" + spec.Name + "** — " + spec.Desc + " | `" + spec.SkinName + "` (`" + spec.SkinColor + "`) |\n")
		}
	}
	return b.String()
}

func renderTrophies() string {
	var b strings.Builder
	b.WriteString("# Emerge Trophies ($EMTROPHY — GRC721)\n\n")
	b.WriteString("Total Minted: **" + strconv.FormatInt(TrophySupply(), 10) + "**\n\n")
	b.WriteString("| Badge | Milestone | Unlocked In-Game Skin | Minted |\n|---|---|---|---|\n")
	for _, spec := range achievementCatalog {
		cnt := 0
		if badgeMintCount != nil {
			cnt = badgeMintCount[spec.Key]
		}
		b.WriteString("| **" + spec.Name + "** | " + spec.Desc + " | " + spec.SkinName + " (`" + spec.SkinColor + "`) | " + strconv.Itoa(cnt) + " |\n")
	}
	return b.String()
}

func renderClans() string {
	var b strings.Builder
	b.WriteString("# Emerge Clans & Squad Leaderboard\n\n")
	top := topClans(25)
	if len(top) == 0 {
		b.WriteString("_No clans registered yet. Create a `[TAG]` squad in-game to rank on the clan board!_\n")
		return b.String()
	}
	b.WriteString("| # | Tag | Clan Name | Members | Combined ELO | Avg ELO | Wins | Kills |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	for i, cs := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `[" + cs.clan.Tag + "]` | **" + cs.clan.Name + "** | ")
		b.WriteString(strconv.Itoa(len(cs.clan.Members)) + " | " + strconv.Itoa(cs.totalELO) + " | ")
		b.WriteString(strconv.Itoa(cs.avgELO) + " | " + strconv.Itoa(cs.totalWins) + " | " + strconv.Itoa(cs.totalKills) + " |\n")
	}
	return b.String()
}

func renderBounty() string {
	day := currentDayEpoch()
	spec := activeBountyForDay(day)
	var b strings.Builder
	b.WriteString("# Emerge Daily Arena Bounty (Day #" + strconv.Itoa(day) + ")\n\n")
	b.WriteString("- **Active Objective:** **" + spec.Title + "**\n")
	b.WriteString("- **Requirement:** " + spec.Desc + "\n")
	b.WriteString("- **Reward:** **+" + strconv.Itoa(spec.BonusELO) + " Bonus ELO** + On-Chain Daily Streak\n\n")
	b.WriteString("## Full Rotating 7-Day Bounty Schedule\n\n")
	b.WriteString("| Key | Title | Objective | Bonus ELO |\n|---|---|---|---|\n")
	for _, item := range dailyBounties {
		b.WriteString("| `" + item.Key + "` | **" + item.Title + "** | " + item.Desc + " | +" + strconv.Itoa(item.BonusELO) + " |\n")
	}
	return b.String()
}

func renderWagers() string {
	var b strings.Builder
	b.WriteString("# Emerge GNOT Wager & Tournament Rooms\n\n")
	b.WriteString("Total Escrowed Volume: **" + formatGnot(TotalWageredUgnot()) + "**\n\n")
	b.WriteString(renderWagerTable(25))
	return b.String()
}

func renderWagerTable(limit int) string {
	if len(wagerRooms) == 0 {
		return "_No wager rooms created yet._\n"
	}
	var b strings.Builder
	b.WriteString("| ID | Room | Arena | Stake | Pot | Players | Status | Winner |\n|---|---|---|---|---|---|---|---|")
	b.WriteByte('\n')
	count := 0
	for i := len(wagerRooms) - 1; i >= 0 && count < limit; i-- {
		w := wagerRooms[i]
		count++
		winStr := "—"
		if w.Winner != "" {
			winStr = "`" + shortAddr(w.Winner.String()) + "`"
		}
		b.WriteString("| #" + strconv.Itoa(w.ID) + " | `" + w.RoomCode + "` | " + strings.ToUpper(w.MapID) + " · " + strings.ToUpper(w.Mode) + " | ")
		b.WriteString(formatGnot(w.Stake) + " | " + formatGnot(w.Pool) + " | ")
		b.WriteString(strconv.Itoa(len(w.Participants)) + "/" + strconv.Itoa(w.MaxPlayers) + " | **" + w.Status + "** | " + winStr + " |\n")
	}
	return b.String()
}

func renderSingleWager(id int) string {
	for _, w := range wagerRooms {
		if w.ID == id {
			var b strings.Builder
			b.WriteString("# Wager Room #" + strconv.Itoa(w.ID) + " (`" + w.RoomCode + "`)\n\n")
			b.WriteString("- **Status:** **" + w.Status + "**\n")
			b.WriteString("- **Arena:** " + strings.ToUpper(w.MapID) + " (" + strings.ToUpper(w.Mode) + ")\n")
			b.WriteString("- **Entry Stake:** " + formatGnot(w.Stake) + "\n")
			b.WriteString("- **Total Pot:** " + formatGnot(w.Pool) + "\n")
			b.WriteString("- **Participants (" + strconv.Itoa(len(w.Participants)) + "/" + strconv.Itoa(w.MaxPlayers) + "):**\n")
			for _, part := range w.Participants {
				b.WriteString("  - `" + part.String() + "`\n")
			}
			if w.Winner != "" {
				b.WriteString("- **Winner:** `" + w.Winner.String() + "`\n")
			}
			return b.String()
		}
	}
	return "# Wager Room Not Found\n"
}

func renderMatches(limit int) string {
	return "# Emerge Recent Matches\n\n" + renderMatchTable(limit)
}

func renderMatchTable(limit int) string {
	if len(matchLog) == 0 {
		return "_No matches recorded yet._\n"
	}
	var b strings.Builder
	b.WriteString("| # | Player | Arena | K / D | Streak | Result | ELO |\n|---|---|---|---|---|---|---|\n")
	count := 0
	for i := len(matchLog) - 1; i >= 0 && count < limit; i-- {
		m := matchLog[i]
		count++
		res := "LOSS"
		if m.Won {
			res = "**WIN**"
		}
		sign := ""
		if m.RatingDiff >= 0 {
			sign = "+"
		}
		b.WriteString("| #" + strconv.Itoa(m.ID) + " | **" + m.Callsign + "** (`" + shortAddr(m.Player.String()) + "`) | ")
		b.WriteString(strings.ToUpper(m.MapID) + " · " + strings.ToUpper(m.Mode) + " | ")
		b.WriteString(strconv.Itoa(m.Kills) + " / " + strconv.Itoa(m.Deaths) + " | ")
		b.WriteString(strconv.Itoa(m.BestStreak) + " | " + res + " | ")
		b.WriteString(strconv.Itoa(m.NewRating) + " (" + sign + strconv.Itoa(m.RatingDiff) + ") |\n")
	}
	return b.String()
}

func shortAddr(a string) string {
	if len(a) <= 13 {
		return a
	}
	return a[:7] + "..." + a[len(a)-4:]
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	rem := (ugnot % 1_000_000) / 10_000
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	remStr := strconv.FormatInt(rem, 10)
	if rem < 10 {
		remStr = "0" + remStr
	}
	return strconv.FormatInt(whole, 10) + "." + remStr + " GNOT"
}
