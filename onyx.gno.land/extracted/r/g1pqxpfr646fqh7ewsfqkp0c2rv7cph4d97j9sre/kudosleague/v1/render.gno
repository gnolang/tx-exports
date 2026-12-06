package kudosleague

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudos/v0"
)

// Render serves the KudosLeague pages on gnoweb:
//
//	""              home: season leaderboards, latest tips, how to play
//	"user/<addr>"   player profile: stats, badges, recent tips
//	"badges"        the badge catalogue and holder counts
//	"season/<n>"    one season: live standings or the archived result
//	"tip/<id>"      one tip in detail
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "badges":
		return renderBadges()
	case strings.HasPrefix(path, "user/"):
		return renderUser(address(strings.TrimPrefix(path, "user/")))
	case strings.HasPrefix(path, "season/"):
		n, err := strconv.ParseInt(strings.TrimPrefix(path, "season/"), 10, 64)
		if err != nil || n < 0 {
			return renderNotFound(path)
		}
		return renderSeason(n)
	case strings.HasPrefix(path, "tip/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tip/"))
		if err != nil || id < 1 {
			return renderNotFound(path)
		}
		return renderTip(id)
	}
	return renderNotFound(path)
}

// link builds a gnoweb link to a render path of this realm.
func link(path string) string {
	base := "/r/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudosleague/v1"
	if path == "" {
		return base
	}
	return base + ":" + path
}

func userLink(a address) string {
	return "[" + displayName(a) + "](" + link("user/"+a.String()) + ")"
}

func displayName(a address) string {
	if n := NameOf(a); n != "" {
		return n
	}
	return shortAddr(a)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// fmtTime renders a Unix time as "2026-12-06 07:30 UTC".
func fmtTime(unix int64) string {
	t := time.Unix(unix, 0).UTC()
	return pad4(t.Year()) + "-" + pad2(int(t.Month())) + "-" + pad2(t.Day()) +
		" " + pad2(t.Hour()) + ":" + pad2(t.Minute()) + " UTC"
}

func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

func pad4(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}

func renderHome() string {
	season := CurrentSeason()
	var b strings.Builder
	b.WriteString("# KudosLeague\n\n")
	b.WriteString("The seasonal tipping league of Gno.land. Tip anyone in GNOT, climb the season leaderboard, keep your streak alive, and earn soulbound achievement badges. Every 7 days the season closes and its top tipper is crowned champion on-chain.\n\n")
	b.WriteString("**Season " + strconv.FormatInt(season, 10) + "** ends " + fmtTime(kudos.SeasonEnd(season)) +
		" · " + strconv.Itoa(PlayerCount()) + " players · " + strconv.Itoa(TipCount()) +
		" tips · " + kudos.FormatGNOT(TotalVolume()) + " tipped all time\n\n")

	b.WriteString("## Top tippers, season " + strconv.FormatInt(season, 10) + "\n\n")
	b.WriteString(boardTable(leaderboard(season, false), false))
	b.WriteString("\n## Most loved, season " + strconv.FormatInt(season, 10) + "\n\n")
	b.WriteString(boardTable(leaderboard(season, true), true))

	b.WriteString("\n## Latest tips\n\n")
	b.WriteString(tipFeed(10))

	b.WriteString("\n## Badges\n\n")
	b.WriteString("Nine soulbound badges, from First Tip to Season Champion. See the [badge catalogue](" + link("badges") + ").\n\n")
	for _, bd := range kudos.Badges {
		b.WriteString("- **" + bd.Name + "** — " + bd.Description + " (" + strconv.Itoa(BadgeHolders(bd.ID)) + " holders)\n")
	}

	b.WriteString("\n## How to play\n\n")
	b.WriteString("Tip someone (the realm forwards your GNOT to them instantly):\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + PkgPath + "\" -func Tip \\\n  -args <recipient-g1-address> -args \"great work\" \\\n  -send 500000ugnot -gas-fee 30000ugnot -gas-wanted 20000000 \\\n  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <your-key>\n```\n\n")
	b.WriteString("Set your display name with `SetName`, and once a season ends anyone can crown its champion with `CloseSeason`. Full API: `StatsJSON`, `LeaderboardJSON`, `TipJSON`, `SeasonJSON`, `HasBadge`.\n\n")
	b.WriteString("Past seasons: [season " + strconv.FormatInt(season, 10) + "](" + link("season/"+strconv.FormatInt(season, 10)) + ")")
	if season > 0 {
		b.WriteString(" · [season " + strconv.FormatInt(season-1, 10) + "](" + link("season/"+strconv.FormatInt(season-1, 10)) + ")")
	}
	b.WriteString("\n")
	return b.String()
}

func boardTable(entries []boardEntry, byReceived bool) string {
	if len(entries) == 0 {
		return "No tips yet this season. Be the first.\n"
	}
	var b strings.Builder
	if byReceived {
		b.WriteString("| # | Player | Received | Tips in |\n|---|---|---|---|\n")
	} else {
		b.WriteString("| # | Player | Tipped | Tips out |\n|---|---|---|---|\n")
	}
	for i, e := range entries {
		if i >= 10 {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + userLink(e.addr) + " | ")
		if byReceived {
			b.WriteString(kudos.FormatGNOT(e.stat.Received) + " | " + strconv.Itoa(e.stat.ReceivedCount) + " |\n")
		} else {
			b.WriteString(kudos.FormatGNOT(e.stat.Sent) + " | " + strconv.Itoa(e.stat.SentCount) + " |\n")
		}
	}
	return b.String()
}

// tipFeed renders the newest n tips.
func tipFeed(n int) string {
	if totalTips == 0 {
		return "No tips yet.\n"
	}
	var b strings.Builder
	for id := nextTipID; id >= 1 && n > 0; id-- {
		v := tips.Get(padID(id))
		if v == nil {
			continue
		}
		b.WriteString(tipLine(v.(*TipRecord)) + "\n")
		n--
	}
	return b.String()
}

func tipLine(t *TipRecord) string {
	s := "- [#" + strconv.Itoa(t.ID) + "](" + link("tip/"+strconv.Itoa(t.ID)) + ") " +
		userLink(t.From) + " tipped " + userLink(t.To) + " **" + kudos.FormatGNOT(t.Amount) + "**"
	if t.Message != "" {
		s += " — \"" + t.Message + "\""
	}
	s += " · " + fmtTime(t.At)
	return s
}

func renderUser(addr address) string {
	v := users.Get(addr.String())
	if v == nil {
		return "# Unknown player\n\n`" + addr.String() + "` has not played KudosLeague yet. Tip them to put them on the board.\n\n[Back to the league](" + link("") + ")\n"
	}
	u := v.(*User)
	var b strings.Builder
	b.WriteString("# " + displayName(addr) + "\n\n")
	b.WriteString("`" + addr.String() + "`\n\n")
	b.WriteString("| Stat | Value |\n|---|---|\n")
	b.WriteString("| Tipped (all time) | " + kudos.FormatGNOT(u.SentTotal) + " in " + strconv.Itoa(u.SentCount) + " tips |\n")
	b.WriteString("| Received (all time) | " + kudos.FormatGNOT(u.ReceivedTotal) + " in " + strconv.Itoa(u.ReceivedCount) + " tips |\n")
	b.WriteString("| People tipped | " + strconv.Itoa(u.DistinctRecipients) + " |\n")
	b.WriteString("| Current streak | " + strconv.Itoa(u.CurStreak) + " days (best " + strconv.Itoa(u.BestStreak) + ") |\n")
	b.WriteString("| Championships | " + strconv.Itoa(u.Championships) + " |\n")
	b.WriteString("| Playing since | " + fmtTime(u.FirstSeenAt) + " |\n")

	season := CurrentSeason()
	if sv := seasonStats.Get(seasonKey(season, addr)); sv != nil {
		st := sv.(*SeasonStat)
		b.WriteString("\n## Season " + strconv.FormatInt(season, 10) + "\n\n")
		b.WriteString("Tipped " + kudos.FormatGNOT(st.Sent) + " (" + strconv.Itoa(st.SentCount) + " tips) · received " +
			kudos.FormatGNOT(st.Received) + " (" + strconv.Itoa(st.ReceivedCount) + " tips).\n")
	}

	b.WriteString("\n## Badges\n\n")
	earned := 0
	for _, bd := range kudos.Badges {
		if av := badges.Get(addr.String() + "/" + bd.ID); av != nil {
			aw := av.(*BadgeAward)
			b.WriteString("- **" + bd.Name + "** — " + bd.Description + " Earned " + fmtTime(aw.At) + " (season " + strconv.FormatInt(aw.Season, 10) + ").\n")
			earned++
		}
	}
	if earned == 0 {
		b.WriteString("No badges yet. The first one is one tip away.\n")
	}

	b.WriteString("\n## Recent tips\n\n")
	b.WriteString(userTipFeed(addr, 10))
	b.WriteString("\n[Back to the league](" + link("") + ")\n")
	return b.String()
}

// userTipFeed scans the newest 100 tips for ones involving addr.
func userTipFeed(addr address, n int) string {
	var b strings.Builder
	found := 0
	for id := nextTipID; id >= 1 && id > nextTipID-100 && found < n; id-- {
		v := tips.Get(padID(id))
		if v == nil {
			continue
		}
		t := v.(*TipRecord)
		if t.From == addr || t.To == addr {
			b.WriteString(tipLine(t) + "\n")
			found++
		}
	}
	if found == 0 {
		return "No recent tips.\n"
	}
	return b.String()
}

func renderBadges() string {
	var b strings.Builder
	b.WriteString("# Badge catalogue\n\n")
	b.WriteString("Badges are soulbound records: earned once, held forever, never transferable.\n\n")
	b.WriteString("| Badge | How to earn | Holders |\n|---|---|---|\n")
	for _, bd := range kudos.Badges {
		b.WriteString("| **" + bd.Name + "** (`" + bd.ID + "`) | " + bd.Description + " | " + strconv.Itoa(BadgeHolders(bd.ID)) + " |\n")
	}
	b.WriteString("\nCheck any player with `HasBadge(address, badgeID)` or read their profile. [Back to the league](" + link("") + ")\n")
	return b.String()
}

func renderSeason(season int64) string {
	var b strings.Builder
	b.WriteString("# Season " + strconv.FormatInt(season, 10) + "\n\n")
	b.WriteString("Runs " + fmtTime(kudos.SeasonStart(season)) + " to " + fmtTime(kudos.SeasonEnd(season)) + ".\n\n")
	agg := seasonAggGet(season)
	b.WriteString(strconv.Itoa(agg.Tips) + " tips · " + kudos.FormatGNOT(agg.Volume) + " tipped.\n\n")
	if v := seasons.Get(padSeason(season)); v != nil {
		r := v.(*SeasonResult)
		b.WriteString("## Result (closed " + fmtTime(r.ClosedAt) + ")\n\n")
		if r.Champion != "" {
			b.WriteString("- **Champion:** " + userLink(r.Champion) + " — tipped " + kudos.FormatGNOT(r.ChampionSent) + "\n")
			b.WriteString("- **Most loved:** " + userLink(r.MostLoved) + " — received " + kudos.FormatGNOT(r.MostLovedReceived) + "\n")
		} else {
			b.WriteString("Nobody tipped this season, so no champion was crowned.\n")
		}
	} else if season == CurrentSeason() {
		b.WriteString("## Live standings\n\n")
		b.WriteString(boardTable(leaderboard(season, false), false))
		b.WriteString("\n")
		b.WriteString(boardTable(leaderboard(season, true), true))
		b.WriteString("\nWhen the season ends, anyone can crown the champion with `CloseSeason(" + strconv.FormatInt(season, 10) + ")`.\n")
	} else if season < CurrentSeason() {
		b.WriteString("This season has ended but is not closed yet. Crown its champion with `CloseSeason(" + strconv.FormatInt(season, 10) + ")`.\n\n")
		b.WriteString(boardTable(leaderboard(season, false), false))
	} else {
		b.WriteString("This season has not started yet.\n")
	}
	b.WriteString("\n[Back to the league](" + link("") + ")\n")
	return b.String()
}

func renderTip(id int) string {
	v := tips.Get(padID(id))
	if v == nil {
		return renderNotFound("tip/" + strconv.Itoa(id))
	}
	t := v.(*TipRecord)
	var b strings.Builder
	b.WriteString("# Tip #" + strconv.Itoa(t.ID) + "\n\n")
	b.WriteString(userLink(t.From) + " tipped " + userLink(t.To) + " **" + kudos.FormatGNOT(t.Amount) + "**")
	if t.Message != "" {
		b.WriteString(" — \"" + t.Message + "\"")
	}
	b.WriteString("\n\n| Field | Value |\n|---|---|\n")
	b.WriteString("| From | `" + t.From.String() + "` |\n")
	b.WriteString("| To | `" + t.To.String() + "` |\n")
	b.WriteString("| Amount | " + strconv.FormatInt(t.Amount, 10) + " ugnot |\n")
	b.WriteString("| Season | " + strconv.FormatInt(t.Season, 10) + " |\n")
	b.WriteString("| Block height | " + strconv.FormatInt(t.Height, 10) + " |\n")
	b.WriteString("| Time | " + fmtTime(t.At) + " |\n")
	b.WriteString("\n[Back to the league](" + link("") + ")\n")
	return b.String()
}

func renderNotFound(path string) string {
	return "# Not found\n\nThere is no KudosLeague page at `" + path + "`.\n\n[Back to the league](" + link("") + ")\n"
}
