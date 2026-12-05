package minstrel

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/r/sys/users"

	ct "gno.land/p/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/chiptune/v1"
)

const pageSize = 8

var router = newRouter()

func newRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("song/{id}", renderSong)
	r.HandleFunc("bard/{addr}", renderBard)
	r.HandleFunc("top", renderTop)
	r.HandleFunc("new", renderNew)
	r.HandleFunc("compose", renderCompose)
	r.HandleFunc("guide", renderGuide)
	r.NotFoundHandler = func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not found\n\nThere is no page called `" + sanitize.InlineText(req.Path) + "`. [Back to the songbook](" + home() + ")\n")
	}
	return r
}

// Render serves the songbook pages to gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func home() string { return ":" }

func nav() string {
	links := []string{
		"[🎻 Songbook](:)",
		"[✍️ Compose](:compose)",
	}
	if studioURL != "" {
		links = append(links, "[🎧 Studio]("+studioURL+"/)")
	}
	links = append(links, "[🏆 Top](:top)", "[🆕 New](:new)", "[📖 Notation](:guide)")
	return strings.Join(links, " · ") + "\n\n"
}

// bardName returns the registered username of addr, or a short address.
func bardName(addr address) string {
	if u := users.ResolveAddress(addr); u != nil {
		return "@" + u.Name()
	}
	s := addr.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// bardTitle is bardName without the mention sign, for headings: gnoweb
// turns "@name" into a user link and would split names that contain "-".
func bardTitle(addr address) string {
	return strings.TrimPrefix(bardName(addr), "@")
}

func bardLink(addr address) string {
	return "[" + bardName(addr) + "](:bard/" + addr.String() + ")"
}

func title(s *Song) string { return sanitize.InlineText(s.Title) }

func songLink(s *Song) string {
	return "[" + title(s) + "](:song/" + strconv.Itoa(s.ID) + ")"
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func seconds(ms int) string {
	s := (ms + 500) / 1000
	return strconv.Itoa(s/60) + ":" + strconv.Itoa(s%60/10) + strconv.Itoa(s%10)
}

func roll(s *Song, width, height int, head bool) string {
	tune, err := ct.NewSong(s.BPM, s.Lines[0], s.Lines[1], s.Lines[2], s.Lines[3])
	if err != nil {
		return "*(could not draw this tune: " + sanitize.InlineText(err.Error()) + ")*"
	}
	return "![piano roll of " + title(s) + "](" + tune.SVGDataURI(ct.SVGOptions{Width: width, Height: height, PlayHead: head}) + ")"
}

func meta(s *Song) string {
	bars := (s.Steps + ct.StepsPerBar - 1) / ct.StepsPerBar
	parts := []string{
		"by " + bardLink(s.Composer),
		strconv.Itoa(s.BPM) + " BPM",
		strconv.Itoa(bars) + " bars",
		"🍺 " + strconv.Itoa(s.Toasts),
	}
	if s.Tips > 0 {
		parts = append(parts, "💰 "+gnot(s.Tips))
	}
	if len(s.Remixes) > 0 {
		parts = append(parts, "🔁 "+strconv.Itoa(len(s.Remixes)))
	}
	return strings.Join(parts, " · ")
}

const legend = "🟨 lead · 🟥 harmony · 🟦 bass · 🟪 drums"

func card(s *Song) string {
	return "#### " + songLink(s) + "\n\n" + roll(s, 320, 160, false) + "\n\n" + meta(s) + "\n"
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# 🎻 Minstrel\n\n")
	b.WriteString("*A songbook of tiny chiptunes that live on gno.land. Every tune has four channels, like an old game console — two pulse waves, a triangle bass and a noise drum kit — and every note is stored on chain.*\n\n")
	b.WriteString(nav())
	b.WriteString("**" + strconv.Itoa(lastID) + "** tunes · **" + strconv.Itoa(bards.Size()) + "** bards · **" + strconv.Itoa(totalNote) + "** notes · **" + strconv.Itoa(totalToas) + "** toasts · **" + gnot(totalTips) + "** tipped\n\n")
	if lastID == 0 {
		b.WriteString("The stage is empty. [Compose the first tune](:compose)!\n")
		res.Write(b.String())
		return
	}
	// The newest tune gets the stage, with an animated play head.
	latest, _ := getSong(lastID)
	b.WriteString("## 🎤 On stage now\n\n### " + songLink(latest) + "\n\n" + roll(latest, 720, 300, true) + "\n\n" + legend + "\n\n" + meta(latest) + "\n\n")
	b.WriteString(actions(latest) + "\n\n")

	b.WriteString("## 🏆 Top of the tavern\n\n")
	b.WriteString(columns(topSongs(0, 3)))
	b.WriteString("\n[See the full chart →](:top)\n\n")

	b.WriteString("## 🆕 Fresh from the stage\n\n")
	b.WriteString(columns(newSongs(1, 3)))
	b.WriteString("\n[Every tune, newest first →](:new)\n\n")

	b.WriteString("---\n\n")
	b.WriteString("**How it works.** Write each channel as a line of notes such as `C4 E4 G4:4`, [publish it](:compose) with your wallet, and it joins the songbook. Others can 🍺 toast it, 💰 tip you in GNOT, or 🔁 remix it into their own tune. ")
	if studioURL != "" {
		b.WriteString("The [Studio](" + studioURL + "/) plays every tune out loud and has a click-to-compose piano roll. ")
	}
	b.WriteString("Other realms can read any tune with `GetSong`, and the notation and piano-roll renderer live in a reusable package, [`chiptune`](/p/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/chiptune/v1).\n")
	res.Write(b.String())
}

func columns(list []*Song) string {
	if len(list) == 0 {
		return "*Nothing here yet.*\n"
	}
	var b strings.Builder
	b.WriteString("<gno-columns>\n")
	for i, s := range list {
		if i > 0 {
			b.WriteString("<gno-columns-sep>\n")
		}
		b.WriteString(card(s))
	}
	b.WriteString("</gno-columns>\n")
	return b.String()
}

// topSongs returns up to n songs ordered by toasts, skipping the first offset.
func topSongs(offset, n int) []*Song {
	var out []*Song
	byToasts.IterateByOffset(offset, n, func(_ string, v any) bool {
		if s, ok := getSong(v.(int)); ok {
			out = append(out, s)
		}
		return false
	})
	return out
}

// newSongs returns up to n songs, newest first, skipping offset of them.
func newSongs(offset, n int) []*Song {
	var out []*Song
	songs.ReverseIterateByOffset(offset, n, func(_ string, v any) bool {
		out = append(out, v.(*Song))
		return false
	})
	return out
}

func actions(s *Song) string {
	id := strconv.Itoa(s.ID)
	links := []string{}
	if studioURL != "" {
		links = append(links, "[▶ Listen]("+studioURL+"/#/song/"+id+")")
	}
	links = append(links,
		"[🍺 Toast]("+txlink.Call("Toast", "id", id)+")",
		"[💰 Tip 1 GNOT]("+txlink.NewLink("Tip").AddArgs("id", id).SetSend("1000000ugnot").URL()+")",
		"[🔁 Remix](:compose?remix="+id+")",
	)
	return strings.Join(links, " · ")
}

func renderSong(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	s, ok := getSong(id)
	if err != nil || !ok {
		res.Write("# Not found\n\nThere is no tune number " + sanitize.InlineText(req.GetVar("id")) + ". [Back to the songbook](:)\n")
		return
	}
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("# " + title(s) + "\n\n")
	b.WriteString(meta(s) + "\n\n")
	b.WriteString(roll(s, 720, 300, true) + "\n\n" + legend + "\n\n")
	b.WriteString(actions(s) + "\n\n")
	if s.Parent != 0 {
		if p, ok := getSong(s.Parent); ok {
			b.WriteString("🔁 A remix of " + songLink(p) + " by " + bardLink(p.Composer) + ".\n\n")
		}
	}
	tune, _ := Tune(s.ID)
	if tune != nil {
		b.WriteString("| Length | Notes | Tempo | Published |\n|---|---|---|---|\n")
		b.WriteString("| " + seconds(tune.DurationMs()) + " per loop | " + strconv.Itoa(s.Notes) + " | " + strconv.Itoa(s.BPM) + " BPM | block " + strconv.FormatInt(s.Height, 10) + ", " + s.Time.UTC().Format("2006-01-02 15:04 UTC") + " |\n\n")
	}
	b.WriteString("## Score\n\n```\n")
	names := [ct.NumChannels]string{"lead   ", "harmony", "bass   ", "drums  "}
	first := true
	for ch, line := range s.Lines {
		if line == "" {
			continue
		}
		if !first {
			b.WriteString("\n")
		}
		first = false
		for i, row := range wrapScore(line, 46) {
			if i == 0 {
				b.WriteString(names[ch] + "  " + row + "\n")
			} else {
				b.WriteString("         " + row + "\n")
			}
		}
	}
	b.WriteString("```\n\n")
	if len(s.Remixes) > 0 {
		b.WriteString("## 🔁 Remixes\n\n")
		for _, rid := range s.Remixes {
			if r, ok := getSong(rid); ok {
				b.WriteString("- " + songLink(r) + " by " + bardLink(r.Composer) + " · 🍺 " + strconv.Itoa(r.Toasts) + "\n")
			}
		}
		b.WriteString("\n")
	}
	res.Write(b.String())
}

func renderBard(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write("# Not found\n\nThat is not a valid address. [Back to the songbook](:)\n")
		return
	}
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("# 🎶 " + sanitize.InlineText(bardTitle(addr)) + "\n\n`" + addr.String() + "`\n\n")
	v := bards.Get(addr.String())
	if v == nil {
		b.WriteString("This bard has not published, toasted or tipped anything yet.\n")
		res.Write(b.String())
		return
	}
	bd := v.(*Bard)
	b.WriteString("| Tunes | Toasts received | Toasts given | Tips received | Tips given |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(len(bd.Songs)) + " | " + strconv.Itoa(bd.ToastsReceived) + " | " + strconv.Itoa(bd.ToastsGiven) + " | " + gnot(bd.TipsReceived) + " | " + gnot(bd.TipsGiven) + " |\n\n")
	var list []*Song
	for i := len(bd.Songs) - 1; i >= 0; i-- {
		if s, ok := getSong(bd.Songs[i]); ok {
			list = append(list, s)
		}
	}
	if len(list) > 0 {
		b.WriteString("## Tunes\n\n")
		for i := 0; i < len(list); i += 3 {
			end := i + 3
			if end > len(list) {
				end = len(list)
			}
			b.WriteString(columns(list[i:end]))
		}
	}
	res.Write(b.String())
}

func page(req *mux.Request) int {
	p, err := strconv.Atoi(req.Query.Get("page"))
	if err != nil || p < 1 {
		return 1
	}
	return p
}

func pager(path string, p, total int) string {
	pages := (total + pageSize - 1) / pageSize
	if pages <= 1 {
		return ""
	}
	out := "\n"
	if p > 1 {
		out += "[← Newer](:" + path + "?page=" + strconv.Itoa(p-1) + ") · "
	}
	out += "page " + strconv.Itoa(p) + " of " + strconv.Itoa(pages)
	if p < pages {
		out += " · [Older →](:" + path + "?page=" + strconv.Itoa(p+1) + ")"
	}
	return out + "\n"
}

func listRows(list []*Song, rank int) string {
	var b strings.Builder
	for i, s := range list {
		prefix := "#" + strconv.Itoa(s.ID)
		if rank > 0 {
			prefix = strconv.Itoa(rank+i) + "."
		}
		b.WriteString("### " + prefix + " " + songLink(s) + "\n\n" + roll(s, 480, 200, false) + "\n\n" + meta(s) + "\n\n")
	}
	return b.String()
}

func renderTop(res *mux.ResponseWriter, req *mux.Request) {
	p := page(req)
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("# 🏆 Top of the tavern\n\nTunes with the most toasts. Ties go to the older tune.\n\n")
	b.WriteString(listRows(topSongs((p-1)*pageSize, pageSize), (p-1)*pageSize+1))
	b.WriteString(pager("top", p, lastID))
	res.Write(b.String())
}

func renderNew(res *mux.ResponseWriter, req *mux.Request) {
	p := page(req)
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString("# 🆕 Every tune, newest first\n\n")
	b.WriteString(listRows(newSongs((p-1)*pageSize, pageSize), 0))
	b.WriteString(pager("new", p, lastID))
	res.Write(b.String())
}

// wrapScore breaks a channel line into rows at bar lines so the score fits
// gnoweb's column without scrolling sideways.
func wrapScore(line string, width int) []string {
	bars := strings.Split(line, " | ")
	var rows []string
	row := ""
	for _, bar := range bars {
		switch {
		case row == "":
			row = bar
		case len(row)+3+len(bar) <= width:
			row += " | " + bar
		default:
			rows = append(rows, row+" |")
			row = bar
		}
	}
	if row != "" {
		rows = append(rows, row)
	}
	return rows
}
