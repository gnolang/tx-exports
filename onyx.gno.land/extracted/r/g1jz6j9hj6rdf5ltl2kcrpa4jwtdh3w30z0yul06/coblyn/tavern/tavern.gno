// Package tavern is a small example of building on Coblyn. It imports the
// Coblyn season realm, reads a player's season result with PlayerSeason
// and gives every badge a tavern title. Badge holders can sign the tavern
// wall.
//
// It writes nothing to the Coblyn realm and keeps no copy of its data:
// the wall stores addresses only, and every title is read live, so a
// title moves with the player's result while the season runs and is final
// once the season has ended.
package tavern

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	eco "gno.land/p/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/miner/v2"
	miner "gno.land/r/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/miner/v2"
)

// Titles[i] is the title of badge eco.Badges[i] (Copper … Diamond).
var Titles = []string{
	"Mug Washer",
	"Barrel Roller",
	"Tap Keeper",
	"Ale Steward",
	"Hearth Warden",
	"Lantern Bearer",
	"Cellar Master",
	"Voice of the Bench",
	"Guest of Honour",
	"Tavern Legend",
}

// Newcomer is the title of a player without a badge yet.
const Newcomer = "Newcomer at the Door"

// WallRows: signatures shown on the main page, newest first.
const WallRows = 20

var (
	wall   avl.Tree // address string -> sign order (int)
	signed []address
)

// Result is a player's latest Coblyn season result, as read from the
// season realm.
type Result struct {
	Season     int
	Projection int64
	Badge      string // "" for none
	Final      bool   // the season has ended: the badge is final
}

// ResultOf reads addr's latest season result from the Coblyn realm. ok is
// false for an address that has not joined Coblyn.
func ResultOf(addr address) (r Result, ok bool) {
	js := miner.PlayerSeason(addr)
	if js == "" {
		return r, false
	}
	r.Season, _ = strconv.Atoi(field(js, "season"))
	r.Projection, _ = strconv.ParseInt(field(js, "projection"), 10, 64)
	r.Badge = strings.Trim(field(js, "badge"), `"`)
	r.Final = field(js, "final") == "true"
	return r, true
}

// TitleOf is the tavern title of a badge name ("" for none).
func TitleOf(badge string) string {
	for i, b := range eco.Badges {
		if b.Name == badge {
			return Titles[i]
		}
	}
	return Newcomer
}

// Title is addr's tavern title, "" for an address that has not joined
// Coblyn.
func Title(addr address) string {
	r, ok := ResultOf(addr)
	if !ok {
		return ""
	}
	return TitleOf(r.Badge)
}

// Sign puts the caller on the tavern wall. Only players who hold a badge
// in their latest Coblyn season can sign, once per address.
func Sign(cur realm) string {
	if !cur.Previous().IsUserCall() {
		panic("sign directly from a wallet")
	}
	who := cur.Previous().Address()
	r, ok := ResultOf(who)
	if !ok {
		panic("play Coblyn first: https://coblyn.xyz")
	}
	if r.Badge == "" {
		panic("a badge is needed to sign the wall")
	}
	key := who.String()
	if wall.Has(key) {
		panic("already on the wall")
	}
	wall.Set(key, len(signed))
	signed = append(signed, who)
	title := TitleOf(r.Badge)
	chain.Emit("Sign", "player", key, "season", strconv.Itoa(r.Season), "badge", r.Badge, "title", title)
	return title
}

// Signed reports whether addr is on the wall.
func Signed(addr address) bool { return wall.Has(addr.String()) }

// Signatures is the number of addresses on the wall.
func Signatures() int { return len(signed) }

// field returns the raw value of key in a flat JSON object (strings keep
// their quotes), "" if absent. The Coblyn read functions return flat
// objects whose strings contain no commas or braces.
func field(js, key string) string {
	k := `"` + key + `":`
	i := strings.Index(js, k)
	if i < 0 {
		return ""
	}
	i += len(k)
	j := i
	for j < len(js) && js[j] != ',' && js[j] != '}' {
		j++
	}
	return js[i:j]
}

// Render shows the title table, the current season and the wall (path
// ""), or one player's title (path "<address>").
func Render(path string) string {
	if path != "" {
		return renderPlayer(path)
	}
	var b strings.Builder
	b.WriteString("# Coblyn Tavern\n\n")
	b.WriteString("A small example realm built on [Coblyn](https://coblyn.xyz). It imports the Coblyn season realm, " +
		"reads each player's result with `PlayerSeason` and gives every badge a tavern title. It writes nothing to " +
		"Coblyn and keeps no copy of its data: every title on this page is read live.\n\n")
	b.WriteString("## Titles\n\n| Badge | From | Title |\n|---|---:|---|\n")
	for i, bd := range eco.Badges {
		b.WriteString("| " + bd.Name + " | " + strconv.FormatInt(int64(bd.Min), 10) + " | " + Titles[i] + " |\n")
	}
	b.WriteString("| no badge yet | | " + Newcomer + " |\n\n")

	n, _ := strconv.Atoi(field(miner.Season(), "season"))
	if n > 0 {
		sr := miner.SeasonResult(n)
		b.WriteString("## Season " + strconv.Itoa(n) + "\n\n")
		b.WriteString("Read from `SeasonResult(" + strconv.Itoa(n) + ")`: " + field(sr, "players") + " farms, " +
			field(sr, "counted") + " with a badge, " + field(sr, "pearlPlus") + " at Pearl or above")
		if field(sr, "ended") == "true" {
			b.WriteString(" (final).\n\n")
		} else {
			b.WriteString(" (if the season ended now).\n\n")
		}
	}

	b.WriteString("## The wall\n\nBadge holders sign the wall with `Sign`. Look up anyone at `:<address>`.\n\n")
	if len(signed) == 0 {
		b.WriteString("The wall is waiting for its first signature.\n")
		return b.String()
	}
	b.WriteString("| Player | Badge | Title |\n|---|---|---|\n")
	shown := 0
	for i := len(signed) - 1; i >= 0 && shown < WallRows; i-- {
		a := signed[i]
		r, _ := ResultOf(a)
		badge := r.Badge
		if badge == "" {
			badge = "—"
		}
		b.WriteString("| [" + short(a.String()) + "](/r/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/tavern:" + a.String() + ") | " + badge + " | " + TitleOf(r.Badge) + " |\n")
		shown++
	}
	b.WriteString("\n" + strconv.Itoa(len(signed)) + " signatures.\n")
	return b.String()
}

func renderPlayer(path string) string {
	addr := address(path)
	if !addr.IsValid() {
		return "# Not found\n\nNot an address.\n"
	}
	r, ok := ResultOf(addr)
	if !ok {
		return "# " + short(path) + "\n\nNot a Coblyn player yet. Play free at https://coblyn.xyz.\n"
	}
	var b strings.Builder
	b.WriteString("# " + TitleOf(r.Badge) + "\n\n")
	b.WriteString("`" + path + "` · Coblyn season " + strconv.Itoa(r.Season) + " · result " +
		strconv.FormatInt(r.Projection, 10))
	if r.Badge != "" {
		b.WriteString(" · " + r.Badge + " badge")
	}
	if r.Final {
		b.WriteString(" (final)")
	} else {
		b.WriteString(" (if the season ended now)")
	}
	b.WriteString("\n\n")
	if Signed(addr) {
		b.WriteString("On the tavern wall.\n")
	}
	b.WriteString("\n[Back to the tavern](/r/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/tavern)\n")
	return b.String()
}

func short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
