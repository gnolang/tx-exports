package tengen

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/kifu"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

const (
	lobbyGameSlug = "ear-reddening-1846"
	earMove       = 127
)

// lobbyAnimation is the ear-reddening game drawn once on chain as a
// self-playing SVG; the lobby shows it on every visit.
var lobbyAnimation string

// DrawLobbyBoard replays the ear-reddening game through p/goban and stores it as
// the lobby's self-playing board. Drawing costs about 1.6 billion gas, too much
// for a package's init, so it is its own transaction: the first call draws, any
// later call does nothing.
func DrawLobbyBoard(cur realm) {
	_ = cur
	if lobbyAnimation != "" {
		return
	}
	buildLobbyAnimation()
	if lobbyAnimation == "" {
		panic("tengen: the lobby board could not be drawn")
	}
}

func buildLobbyAnimation() {
	rec, err := kifu.Get(lobbyGameSlug)
	if err != nil {
		return
	}
	svg, err := kifu.AnimatedSVG(rec.SGF, kifu.AnimOptions{
		MillisPerMove: 220,
		HoldMillis:    6000,
		Highlights:    []kifu.Highlight{{Move: earMove, Label: "Move 127: the ear-reddening move"}},
	})
	if err != nil {
		return
	}
	lobbyAnimation = "![Shusaku vs Gennan Inseki, 1846, playing itself move by move](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func classicLink(r kifu.Record, label string) string {
	return md.Link(label, gRealmPath+":classic/"+r.Slug)
}

func renderClassics(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Classic Games on Chain"))
	res.Write(renderNav())
	res.Write(strconv.Itoa(kifu.Count()) + " public-domain games of Honinbo Shusaku (1829-1862), the most celebrated player of the Edo period, are stored on chain in `p/kifu`. " +
		"Every page below replays the record through the same `p/goban` rules engine that referees live games: if a single capture or ko in these records disagreed with the engine, the tests would fail.\n\n")

	res.Write(md.H2("Start here"))
	for _, r := range kifu.Featured() {
		res.Write("- **" + classicLink(r, sanitize.InlineText(r.Title())) + "** (" + sanitize.InlineText(r.Date) + ", " + sanitize.InlineText(r.Result) + ")")
		if r.Note != "" {
			res.Write(": " + sanitize.InlineText(r.Note))
		}
		res.Write(" " + md.Link("Jump to move 127", gRealmPath+":classic/"+r.Slug+"?move=127") + "\n")
	}
	res.Write("\n")

	res.Write(md.H2("All games"))
	res.Write("| # | Black | White | Date | Result |\n|---|---|---|---|---|\n")
	for i := 0; i < kifu.Count(); i++ {
		r, _ := kifu.At(i)
		res.Write("| " + classicLink(r, strconv.Itoa(i+1)) +
			" | " + sanitize.InlineText(r.Black) +
			" | " + sanitize.InlineText(r.White) +
			" | " + sanitize.InlineText(r.Date) +
			" | " + sanitize.InlineText(r.Result) + " |\n")
	}
	res.Write("\nSource: the Shusaku collection at homepages.cwi.nl/~aeb/go/games (public domain).\n")
}

func renderClassic(res *mux.ResponseWriter, req *mux.Request) {
	slug := req.GetVar("slug")
	rec, err := kifu.Get(slug)
	if err != nil {
		res.Write(md.H1("Game Not Found"))
		res.Write("No classic game is called `" + sanitize.InlineText(slug) + "`. " + md.Link("All classic games", gRealmPath+":classics"))
		return
	}
	_, total, err := kifu.Replay(rec.SGF, 0)
	if err != nil {
		res.Write(md.H1("Record Error"))
		res.Write(sanitize.InlineText(err.Error()))
		return
	}
	move := total
	if q := req.Query.Get("move"); q != "" {
		if n, perr := strconv.Atoi(q); perr == nil {
			move = n
		}
	}
	if move < 0 {
		move = 0
	}
	if move > total {
		move = total
	}
	b, _, err := kifu.Replay(rec.SGF, move)
	if err != nil {
		res.Write(md.H1("Record Error"))
		res.Write(sanitize.InlineText(err.Error()))
		return
	}

	res.Write(md.H1(sanitize.InlineText(rec.Title())))
	res.Write(renderNav())
	res.Write("**" + sanitize.InlineText(rec.Date) + "** · Result **" + sanitize.InlineText(rec.Result) + "** · " + strconv.Itoa(total) + " moves")
	if rec.Note != "" {
		res.Write("\n\n> " + sanitize.InlineText(rec.Note))
	}
	res.Write("\n\n")

	base := gRealmPath + ":classic/" + rec.Slug + "?move="
	step := func(n int, label string) string {
		if n < 0 {
			n = 0
		}
		if n > total {
			n = total
		}
		return md.Link(label, base+strconv.Itoa(n))
	}

	var markers []goban.Marker
	if rec.Slug == lobbyGameSlug && move == earMove {
		res.Write("**This is it: move 127, the ear-reddening move** (Black, " + goban.FormatCoord(b.LastMove.Point, b.Size) + ").\n\n")
	}
	nav := step(0, "⏮ Start") + " · " + step(move-10, "−10") + " · " + step(move-1, "◀ Back") + " · " +
		step(move+1, "Next ▶") + " · " + step(move+10, "+10") + " · " + step(total, "End ⏭")
	res.Write(md.H3("Move " + strconv.Itoa(move) + " of " + strconv.Itoa(total)))
	res.Write(nav + "\n\n")
	res.Write(goban.RenderSVGMarkdown(b, rec.Title()+" after move "+strconv.Itoa(move), goban.SVGOptions{ShowCoords: true, Markers: markers}) + "\n\n")
	if move > 0 && b.HasLastMove {
		last := "pass"
		if !b.LastMove.Pass {
			last = goban.FormatCoord(b.LastMove.Point, b.Size)
		}
		res.Write(b.LastMove.Color.String() + " played **" + last + "**. ")
	}
	res.Write("Captures: Black " + strconv.Itoa(b.BlackCaptures) + ", White " + strconv.Itoa(b.WhiteCaptures) + ".\n\n")
	res.Write(nav + "\n\n")
	res.Write(md.Link("▶ Watch the whole game play itself", gRealmPath+":classic/"+rec.Slug+"/play") + " · " +
		md.Link("SGF record", gRealmPath+":classic/"+rec.Slug+"/sgf") + " · " +
		md.Link("All classic games", gRealmPath+":classics") + "\n")
}

func renderClassicPlay(res *mux.ResponseWriter, req *mux.Request) {
	slug := req.GetVar("slug")
	rec, err := kifu.Get(slug)
	if err != nil {
		res.Write(md.H1("Game Not Found"))
		res.Write(md.Link("All classic games", gRealmPath+":classics"))
		return
	}
	res.Write(md.H1(sanitize.InlineText(rec.Title()) + ", playing itself"))
	res.Write(renderNav())
	if rec.Slug == lobbyGameSlug && lobbyAnimation != "" {
		res.Write(lobbyAnimation + "\n\n")
	} else {
		svg, aerr := kifu.AnimatedSVG(rec.SGF, kifu.AnimOptions{MillisPerMove: 220, HoldMillis: 6000})
		if aerr != nil {
			res.Write(sanitize.InlineText(aerr.Error()))
			return
		}
		res.Write("![" + sanitize.InlineText(rec.Title()) + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n")
	}
	res.Write("Every stone appears on its move and leaves the board when it is captured; the red dot is the last move. No JavaScript: the animation is plain SVG built on chain from the record.\n\n")
	res.Write(md.Link("Step through it move by move", gRealmPath+":classic/"+rec.Slug) + " · " + md.Link("All classic games", gRealmPath+":classics") + "\n")
}

func renderClassicSGF(res *mux.ResponseWriter, req *mux.Request) {
	rec, err := kifu.Get(req.GetVar("slug"))
	if err != nil {
		res.Write(md.H1("Game Not Found"))
		return
	}
	res.Write(md.H1(sanitize.InlineText(rec.Title()) + ": SGF"))
	res.Write(renderNav())
	res.Write(md.LanguageCodeBlock("sgf", strings.TrimSpace(rec.SGF)) + "\n")
}
