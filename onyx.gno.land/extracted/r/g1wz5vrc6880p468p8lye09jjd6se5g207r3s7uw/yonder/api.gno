package yonder

import (
	"strconv"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// The JSON read API: the same records as the pages, as JSON, for apps such
// as a web front end. Read them through Render, for example with
// gno-js-client's getRenderOutput(pkgPath, "api/stats"):
//
//	"api/stats"               chain height, totals, today's bounty and star
//	"api/star/X/Y"            one star's discovery record and what it is worth
//	"api/leaderboard?n=10"    the top explorers (n up to 50)
//	"api/latest"              the newest discoveries
//	"api/explorer/ADDR?n=20"  one explorer: rank, ship, fuel, badges, classes, finds
//	"api/rules"               points, fuel, ranks, badges and bounty texts
//	"api/words"               the words star names are made of
//	"api/claims?after=K&n=500" every claimed star, compactly, a page at a time
//	"api/ships?after=K&n=200"  every explorer's ship, a page at a time
//	"api/news"                 the latest galaxy news, newest first
//	"api/records"              the Hall of records
//
// Star facts are not here: they are computed, so apps compute them with the
// cosmos package (compiled to WebAssembly, it is the very same code).

func renderAPI(route, query string, height int64) string {
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "api/stats":
		return apiStats(height)
	case len(parts) == 4 && parts[1] == "star":
		x, okx := parseCoord(parts[2])
		y, oky := parseCoord(parts[3])
		if okx && oky {
			return apiStar(x, y, height)
		}
		return apiError("coordinates must be whole numbers from -1000000 to 1000000")
	case route == "api/leaderboard":
		out := "{\"explorers\":["
		for i, e := range topExplorers(limit(query, 10)) {
			if i > 0 {
				out += ","
			}
			out += "{\"place\":" + strconv.Itoa(i+1) + "," + explorerFields(e) + "}"
		}
		return out + "]}"
	case route == "api/latest":
		out := "{\"discoveries\":["
		for i := len(recent) - 1; i >= 0; i-- {
			if i < len(recent)-1 {
				out += ","
			}
			out += discoveryJSON(recent[i])
		}
		return out + "]}"
	case len(parts) == 3 && parts[1] == "explorer":
		return apiExplorer(parts[2], limit(query, 20), height)
	case route == "api/rules":
		return apiRules()
	case route == "api/claims":
		return apiClaims(queryValue(query, "after"), pageSize(query, 500, 1000))
	case route == "api/ships":
		return apiShips(queryValue(query, "after"), pageSize(query, 200, 500))
	case route == "api/news":
		return apiNews()
	case route == "api/records":
		return apiRecords()
	case route == "api/words":
		return "{\"adjectives\":" + jlist(adjectives[:]) + ",\"nouns\":" + jlist(nouns[:]) + "}"
	}
	return apiError("no such API path: see api.gno in the realm's source")
}

func apiStats(height int64) string {
	day := dayOf(height)
	k := bountyOf(day)
	fx, fy := featured(day)
	star, _ := cosmos.SystemAt(fx, fy)
	out := "{\"height\":" + itoa(height) + ",\"chainId\":" + jstr(currentNetwork().chainID) + ",\"day\":" + itoa(day) +
		",\"blocksPerDay\":" + itoa(blocksPerDay) + ",\"discoveries\":" + strconv.Itoa(discoveries.Size()) + ",\"explorers\":" + strconv.Itoa(explorers.Size())
	out += ",\"fleets\":" + fleetsJSON() + ",\"season\":" + seasonJSON(height)
	out += ",\"bounty\":{\"kind\":" + strconv.Itoa(k) + ",\"text\":" + jstr(bountyTexts[k]) + ",\"endsAt\":" + itoa((day+1)*blocksPerDay) + "}"
	out += ",\"starOfDay\":{\"x\":" + itoa(fx) + ",\"y\":" + itoa(fy) + ",\"name\":" + jstr(star.Name) + ",\"discovered\":" + boolText(discoveryAt(fx, fy) != nil) + "}"
	return out + "}"
}

func apiStar(x, y, height int64) string {
	s, ok := cosmos.SystemAt(x, y)
	out := "{\"x\":" + itoa(x) + ",\"y\":" + itoa(y) + ",\"exists\":" + boolText(ok)
	if !ok {
		return out + "}"
	}
	out += ",\"name\":" + jstr(s.Name)
	if d := discoveryAt(x, y); d != nil {
		return out + ",\"discovered\":true,\"discovery\":" + discoveryJSON(d) + "}"
	}
	if day, ok := reservedFor(x, y, dayOf(height)); ok {
		out += ",\"reservedForDay\":" + itoa(day)
	}
	pts, bounty := worth(s, height)
	fx, fy := featured(dayOf(height))
	return out + ",\"discovered\":false,\"worth\":" + itoa(pts) + ",\"bounty\":" + boolText(bounty) + ",\"starOfDay\":" + boolText(fx == x && fy == y) + "}"
}

func apiExplorer(addr string, n int, height int64) string {
	v := explorers.Get(addr)
	if v == nil {
		if !address(addr).IsValid() {
			return apiError("not a wallet address")
		}
		return "{\"addr\":" + jstr(addr) + ",\"user\":" + jstr(username(address(addr))) + ",\"rank\":" + jstr(rankNames[0]) + ",\"points\":0,\"count\":0,\"fleet\":\"\",\"ship\":null,\"fuel\":0,\"tank\":" + itoa(tankSizes[0]) + ",\"streak\":0,\"bestStreak\":0,\"badges\":[],\"classes\":\"\",\"finds\":[]}"
	}
	e := v.(*Explorer)
	r := rankOf(e.Points)
	out := "{" + explorerFields(e)
	if r+1 < len(rankNames) {
		out += ",\"nextRank\":" + jstr(rankNames[r+1]) + ",\"nextRankAt\":" + itoa(rankPoints[r+1])
	}
	ship, _ := cosmos.SystemAt(e.ShipX, e.ShipY)
	next, full := refillIn(e, height)
	out += ",\"ship\":{\"x\":" + itoa(e.ShipX) + ",\"y\":" + itoa(e.ShipY) + ",\"name\":" + jstr(ship.Name) + "},\"fuel\":" + itoa(fuelAt(e, height)) +
		",\"tank\":" + itoa(tankOf(e)) + ",\"nextFuelIn\":" + itoa(next) + ",\"fullIn\":" + itoa(full) +
		",\"streak\":" + itoa(streakNow(e, height)) + ",\"streakDay\":" + itoa(e.StreakDay) + ",\"bestStreak\":" + itoa(e.BestStreak)
	classes := ""
	for c := 0; c < 7; c++ {
		if e.Classes&(1<<uint(c)) != 0 {
			classes += classLetters[c : c+1]
		}
	}
	out += ",\"classes\":" + jstr(classes) + ",\"badges\":["
	first := true
	for b := 0; b < badgeCount; b++ {
		if hasBadge(e, b) {
			if !first {
				out += ","
			}
			out += jstr(badgeNames[b])
			first = false
		}
	}
	out += "],\"finds\":["
	shown := 0
	for d := e.Latest; d != nil && shown < n; d = d.Prev {
		if shown > 0 {
			out += ","
		}
		out += discoveryJSON(d)
		shown++
	}
	return out + "]}"
}

func apiRules() string {
	out := "{\"classPoints\":{"
	for c := 0; c < 7; c++ {
		if c > 0 {
			out += ","
		}
		out += jstr(classLetters[c:c+1]) + ":" + itoa(classPoints[c])
	}
	out += "},\"habitableBonus\":10,\"bountyMultiplier\":2,\"fuel\":{\"cellsPerFuel\":" + itoa(cellsPerFuel) + ",\"blocksPerFuel\":" + itoa(fuelBlocks) +
		",\"firstClaimFree\":true,\"hyperjump\":\"takes a full tank\"},\"streakBadgeDays\":" + itoa(streakBadgeDays) + ",\"fleetGap\":" + itoa(fleetGap) + ",\"ranks\":["
	for i := range rankNames {
		if i > 0 {
			out += ","
		}
		out += "{\"name\":" + jstr(rankNames[i]) + ",\"points\":" + itoa(rankPoints[i]) + ",\"tank\":" + itoa(tankSizes[i]) + "}"
	}
	out += "],\"badges\":["
	for b := 0; b < badgeCount; b++ {
		if b > 0 {
			out += ","
		}
		out += "{\"name\":" + jstr(badgeNames[b]) + ",\"how\":" + jstr(badgeHow[b]) + "}"
	}
	return out + "],\"bounties\":" + jlist(bountyTexts[:]) + "}"
}

func explorerFields(e *Explorer) string {
	return "\"addr\":" + jstr(e.Addr.String()) + ",\"user\":" + jstr(username(e.Addr)) + ",\"rank\":" + jstr(rankNames[rankOf(e.Points)]) +
		",\"points\":" + itoa(e.Points) + ",\"count\":" + itoa(e.Count) + ",\"fleet\":" + jstr(fleetKeys[e.Fleet]) + ",\"badgeCount\":" + strconv.Itoa(badgeCountOf(e)) +
		",\"best\":" + discoveryJSON(e.Best)
}

func discoveryJSON(d *Discovery) string {
	if d == nil {
		return "null"
	}
	return "{\"x\":" + itoa(d.X) + ",\"y\":" + itoa(d.Y) + ",\"name\":" + jstr(d.Name) + ",\"class\":" + jstr(classLetters[d.Class:d.Class+1]) +
		",\"nickname\":" + jstr(d.Nickname) + ",\"by\":" + jstr(d.By.String()) + ",\"user\":" + jstr(username(d.By)) +
		",\"height\":" + itoa(d.Height) + ",\"points\":" + itoa(d.Points) + ",\"bounty\":" + boolText(d.Bounty) + ",\"starOfDay\":" + boolText(d.Featured) + ",\"found\":" + jstr(foundNames[d.Found]) + ",\"foundPoints\":" + itoa(foundPoints[d.Found]) + "}"
}

// apiClaims lists claimed stars in key order, for a map of the whole
// explored galaxy: each claim is [x, y, class, owner, height, points], with
// owner an index into "owners". "next" is the key to pass as ?after= for the
// following page, or null on the last page.
func apiClaims(after string, n int) string {
	owners := map[address]int{}
	ownerList := ""
	out := "{\"claims\":["
	count := 0
	next := "null"
	discoveries.Iterate(after, "", func(k string, v any) bool {
		if k == after {
			return false
		}
		if count == n {
			next = jstr(after)
			return true
		}
		d := v.(*Discovery)
		i, seen := owners[d.By]
		if !seen {
			i = len(owners)
			owners[d.By] = i
			if i > 0 {
				ownerList += ","
			}
			side := fleetNone
			if e := explorerOf(d.By); e != nil {
				side = e.Fleet
			}
			ownerList += "{\"addr\":" + jstr(d.By.String()) + ",\"user\":" + jstr(username(d.By)) + ",\"fleet\":" + jstr(fleetKeys[side]) + "}"
		}
		if count > 0 {
			out += ","
		}
		out += "[" + itoa(d.X) + "," + itoa(d.Y) + "," + itoa(int64(d.Class)) + "," + strconv.Itoa(i) + "," + itoa(d.Height) + "," + itoa(d.Points) + "]"
		after = k
		count++
		return false
	})
	return out + "],\"owners\":[" + ownerList + "],\"next\":" + next + "}"
}

// apiShips lists every explorer's ship, in address order, a page at a time.
func apiShips(after string, n int) string {
	out := "{\"ships\":["
	count := 0
	next := "null"
	explorers.Iterate(after, "", func(k string, v any) bool {
		if k == after {
			return false
		}
		if count == n {
			next = jstr(after)
			return true
		}
		e := v.(*Explorer)
		if count > 0 {
			out += ","
		}
		out += "{\"addr\":" + jstr(k) + ",\"user\":" + jstr(username(e.Addr)) + ",\"x\":" + itoa(e.ShipX) + ",\"y\":" + itoa(e.ShipY) +
			",\"points\":" + itoa(e.Points) + ",\"count\":" + itoa(e.Count) + ",\"last\":" + itoa(e.Last) + ",\"fleet\":" + jstr(fleetKeys[e.Fleet]) + "}"
		after = k
		count++
		return false
	})
	return out + "],\"next\":" + next + "}"
}

// newsKinds names each kind of news for apps.
var newsKinds = [...]string{"joined", "rare", "life", "starOfDay", "rank", "record", "streak", "spectrum", "named", "found", "fleet", "lead", "season"}

func apiNews() string {
	out := "{\"news\":["
	for i := len(news) - 1; i >= 0; i-- {
		ev := news[i]
		if i < len(news)-1 {
			out += ","
		}
		out += "{\"kind\":" + jstr(newsKinds[ev.Kind]) + ",\"by\":" + jstr(ev.By.String()) + ",\"user\":" + jstr(username(ev.By)) +
			",\"x\":" + itoa(ev.X) + ",\"y\":" + itoa(ev.Y) + ",\"star\":" + jstr(ev.Name) + ",\"arg\":" + jstr(ev.Arg) + ",\"height\":" + itoa(ev.Height) + "}"
	}
	return out + "]}"
}

func apiRecords() string {
	out := "{\"firstFind\":" + discoveryJSON(firstFind) + ",\"firstOfClass\":{"
	for c := 0; c < 7; c++ {
		if c > 0 {
			out += ","
		}
		out += jstr(classLetters[c:c+1]) + ":" + discoveryJSON(firstOfClass[c])
	}
	out += "},\"firstLife\":" + discoveryJSON(firstLife) + ",\"firstRelic\":" + discoveryJSON(firstRelic) + ",\"richest\":" + discoveryJSON(richest) + ",\"longestStreak\":"
	if streakDays > 0 {
		out += "{\"by\":" + jstr(streakBy.String()) + ",\"user\":" + jstr(username(streakBy)) + ",\"days\":" + itoa(streakDays) + "}"
	} else {
		out += "null"
	}
	return out + "}"
}

// pageSize reads ?n= from a query, between 1 and max.
func pageSize(query string, def, max int) int {
	n, err := strconv.Atoi(queryValue(query, "n"))
	if err != nil || n < 1 {
		return def
	}
	if n > max {
		return max
	}
	return n
}

func apiError(msg string) string { return "{\"error\":" + jstr(msg) + "}" }

// limit reads ?n= from a query, between 1 and 50.
func limit(query string, def int) int {
	n, err := strconv.Atoi(queryValue(query, "n"))
	if err != nil || n < 1 {
		return def
	}
	if n > 50 {
		return 50
	}
	return n
}

// jstr writes s as a JSON string.
func jstr(s string) string {
	out := "\""
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			out += "\\" + s[i:i+1]
		case c < 0x20:
			out += "\\u00" + "0123456789abcdef"[c>>4:c>>4+1] + "0123456789abcdef"[c&15:c&15+1]
		default:
			out += s[i : i+1]
		}
	}
	return out + "\""
}

func jlist(list []string) string {
	out := "["
	for i, s := range list {
		if i > 0 {
			out += ","
		}
		out += jstr(s)
	}
	return out + "]"
}
