package lutebox

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"

	"gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/chiptune"
)

const pageSize = 10

// Render serves every page of the app. gnoweb is the whole UI.
//
//	""                  home: charts, fresh tunes, composers
//	"songs[/page]"      all songs, newest first
//	"song/<id>"         song page: piano roll, tracks, edit forms, lineage
//	"song/<id>/abc"     ABC sheet music
//	"song/<id>/json"    raw JSON for players (no Markdown)
//	"song/<id>/tree"    the whole remix family tree
//	"composer/<addr>"   a composer's songs and earnings
//	"guide"             notation cheat-sheet
func Render(path string) string {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "songs":
		page := 1
		if len(parts) > 1 {
			page = atoiOr(parts[1], 1)
		}
		return renderSongs(page)
	case "song":
		if len(parts) < 2 {
			return notFound()
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil || songs.Get(songKey(id)) == nil {
			return notFound()
		}
		s := mustGet(id)
		if len(parts) == 2 {
			return renderSong(s)
		}
		switch parts[2] {
		case "abc":
			return renderABC(s)
		case "json":
			return songJSON(s)
		case "tree":
			return renderTree(s)
		}
		return notFound()
	case "composer":
		if len(parts) < 2 {
			return notFound()
		}
		return renderComposer(address(parts[1]))
	case "guide":
		return renderGuide()
	}
	return notFound()
}

// ------------------------------------------------------------------ pages

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎻 Lutebox\n\n")
	b.WriteString("*Compose chiptunes on-chain. Remix anyone. Tips flow back to the original composers.*\n\n")
	b.WriteString("🎼 **" + strconv.Itoa(songs.Size()) + "** songs · 🧑‍🎤 **" + strconv.Itoa(composers.Size()) +
		"** composers · 💰 **" + gnot(totalTips) + "** tipped\n\n")
	b.WriteString(button(composeLink("My first tune", "D", "dorian", 120), "🎼 Compose a new song") + " " +
		button(link("guide"), "📖 How to write music") + "\n\n")

	if top := topSongs(1); len(top) > 0 {
		s := top[0]
		b.WriteString("## 🔥 Tavern favourite\n\n")
		b.WriteString("### [" + s.Title + "](" + link("song/"+idStr(s.ID)) + ")\n\n")
		b.WriteString(s.Music.SVGImage(s.Title) + "\n\n")
		b.WriteString(songByline(s) + "\n\n")
	}

	b.WriteString("## 🆕 Fresh tunes\n\n")
	b.WriteString(songTable(latest(0, 8)))
	if songs.Size() > 8 {
		b.WriteString("\n[All songs →](" + link("songs") + ")\n")
	}

	b.WriteString("\n## 🏆 Top composers\n\n")
	b.WriteString(composerTable(5))

	b.WriteString("\n## How it works\n\n")
	b.WriteString("1. **Compose** a song: pick a key, a scale and a tempo. Every note is a scale degree, so it is always in tune.\n")
	b.WriteString("2. **Write** notes from the song page, one step at a time or a whole track at once. Open it as a **jam** to let anyone play along.\n")
	b.WriteString("3. **Remix** any song to make it yours. The family tree is kept on-chain.\n")
	b.WriteString("4. **Tip** songs you love. The composer keeps " + strconv.Itoa(100-UpstreamPercent) + "%, and " +
		strconv.Itoa(UpstreamPercent) + "% flows to the song it remixed, generation after generation.\n")
	b.WriteString("5. **Press** a finished song to freeze it forever.\n\n")
	b.WriteString("Music engine: [chiptune](/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/chiptune), a stateless package any realm can import.\n")
	return b.String()
}

func renderSongs(page int) string {
	total := songs.Size()
	pages := (total + pageSize - 1) / pageSize
	if pages == 0 {
		pages = 1
	}
	if page < 1 || page > pages {
		page = 1
	}
	var b strings.Builder
	b.WriteString("# 🎼 All songs\n\n[← Lutebox](" + link("") + ")\n\n")
	b.WriteString(songTable(latest((page-1)*pageSize, pageSize)))
	b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
	if page > 1 {
		b.WriteString(" · [← newer](" + link("songs/"+strconv.Itoa(page-1)) + ")")
	}
	if page < pages {
		b.WriteString(" · [older →](" + link("songs/"+strconv.Itoa(page+1)) + ")")
	}
	b.WriteString("\n")
	return b.String()
}

func renderSong(s *Song) string {
	id := idStr(s.ID)
	var b strings.Builder
	b.WriteString("# 🎵 " + s.Title + "\n\n")
	b.WriteString("[← Lutebox](" + link("") + ") · song #" + id + "\n\n")
	b.WriteString(songByline(s) + "\n\n")
	b.WriteString(statusLine(s) + "\n\n")
	b.WriteString(s.Music.SVGImage(s.Title) + "\n\n")

	// action bar
	if playerURL != "" {
		b.WriteString(button(playerURL+"?id="+id, "▶ Play") + " ")
	}
	b.WriteString(button(txlink.NewLink("Applaud").AddArgs("id", id).URL(), "👏 Applaud ("+strconv.Itoa(s.Applause)+")") + " ")
	b.WriteString(button(txlink.NewLink("Remix").AddArgs("id", id, "title", "").URL(), "🔀 Remix") + " ")
	b.WriteString(button(txlink.NewLink("Tip").AddArgs("id", id).SetSend("1000000ugnot").URL(), "💰 Tip 1 GNOT") + " ")
	b.WriteString(button(link("song/"+id+"/abc"), "🎼 Sheet music") + "\n\n")
	if playerURL == "" {
		b.WriteString("> 🔊 Listen: open the Lutebox web player and load song #" + id +
			", or paste the [ABC sheet music](" + link("song/"+id+"/abc") + ") into any ABC player.\n\n")
	}

	// tracks as tab notation
	b.WriteString("## Tracks\n\n```\n")
	b.WriteString("         |1   2   3   4   |1   2   3   4   |\n")
	for t := 0; t < chiptune.NumTracks; t++ {
		p := s.Music.Tracks[t]
		name := chiptune.TrackNames[t]
		b.WriteString(name + strings.Repeat(" ", 9-len(name)) + "|" + p[:16] + "|" + p[16:] + "|\n")
	}
	b.WriteString("```\n\n")
	b.WriteString("Lead contour: `" + s.Music.Contour() + "` · " + strconv.Itoa(s.Music.NoteCount()) +
		" notes · " + strconv.Itoa(s.Edits) + " edits · [notation guide](" + link("guide") + ")\n\n")

	if !s.Pressed {
		b.WriteString(renderEditForms(s))
	}

	// lineage
	b.WriteString("## 🌳 Family tree\n\n")
	if s.Parent == 0 && len(s.Remixes) == 0 {
		b.WriteString("An original with no remixes yet. Be the first to remix it!\n\n")
	} else {
		if anc := Lineage(s.ID); len(anc) > 0 {
			b.WriteString("**Remix of:** ")
			for i, a := range anc {
				if i > 0 {
					b.WriteString(" ← ")
				}
				b.WriteString(songLink(mustGet(a)))
			}
			b.WriteString("\n\n")
		}
		if len(s.Remixes) > 0 {
			b.WriteString("**Remixed as:** ")
			for i, r := range s.Remixes {
				if i > 0 {
					b.WriteString(", ")
				}
				b.WriteString(songLink(mustGet(r)))
			}
			b.WriteString("\n\n")
		}
		b.WriteString("[See the whole family tree →](" + link("song/"+id+"/tree") + ")\n\n")
	}

	// money
	b.WriteString("## 💰 Royalties\n\n")
	b.WriteString("| Tipped directly | Royalties from remixes |\n| ---: | ---: |\n")
	b.WriteString("| " + gnot(s.TipsDirect) + " | " + gnot(s.RoyaltiesIn) + " |\n\n")
	if s.Parent != 0 {
		b.WriteString("A tip of 1 GNOT here is split like this:\n\n")
		for _, sh := range Royalties(s.ID, 1_000_000) {
			b.WriteString("- " + gnot(sh.Amount) + " → " + addrLink(sh.To) + " for " + songLink(mustGet(sh.SongID)) + "\n")
		}
		b.WriteString("\n")
	}

	// contributors
	if s.contributors.Size() > 0 {
		b.WriteString("## 🎚️ Played by\n\n")
		s.contributors.Iterate("", "", func(k string, v any) bool {
			b.WriteString("- " + addrLink(address(k)) + " · " + strconv.Itoa(v.(int)) + " edits\n")
			return false
		})
		b.WriteString("\n")
	}
	return b.String()
}

func renderEditForms(s *Song) string {
	id := idStr(s.ID)
	var b strings.Builder
	b.WriteString("## ✏️ Write music\n\n")
	if s.Jam {
		b.WriteString("🎪 **Open jam:** anyone can edit this song.\n\n")
	} else {
		b.WriteString("Only the composer can edit. Everyone else can [remix](" +
			txlink.NewLink("Remix").AddArgs("id", id, "title", "").URL() + ") it.\n\n")
	}
	b.WriteString("Change one step. Steps go from 0 to 31. Tracks are 0 lead, 1 harmony, 2 bass, 3 drums. " +
		"A note is `0`-`9`/`a`-`e` (scale degree), `-` hold, `.` rest, or `k` `s` `h` `o` on drums.\n\n")
	b.WriteString("<gno-form exec=\"Edit\">\n")
	b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
	b.WriteString("<gno-input name=\"track\" type=\"number\" placeholder=\"track: 0 lead, 1 harmony, 2 bass, 3 drums\" />\n")
	b.WriteString("<gno-input name=\"step\" type=\"number\" placeholder=\"step: 0-31\" />\n")
	b.WriteString("<gno-input name=\"note\" type=\"text\" placeholder=\"note: 0-9 a-e - . or k s h o\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Or rewrite a whole track with exactly 32 symbols (copy a line from the tracks box above):\n\n")
	b.WriteString("<gno-form exec=\"Write\">\n")
	b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
	b.WriteString("<gno-input name=\"track\" type=\"number\" placeholder=\"track: 0 lead, 1 harmony, 2 bass, 3 drums\" />\n")
	b.WriteString("<gno-input name=\"pattern\" type=\"text\" placeholder=\"32 symbols, e.g. 0-2-4-..7---4-2-0...............\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Composer tools: " +
		mdLink("retune", txlink.NewLink("Retune").AddArgs("id", id, "key", chiptune.KeyName(s.Music.Key), "scale", s.Music.Scale, "tempo", strconv.Itoa(s.Music.Tempo)).URL()) + " · " +
		mdLink("rename", txlink.NewLink("Rename").AddArgs("id", id, "title", s.Title).URL()) + " · " +
		mdLink(jamLabel(s), txlink.NewLink("SetJam").AddArgs("id", id, "open", strconv.FormatBool(!s.Jam)).URL()) + " · " +
		mdLink("press (freeze forever)", txlink.NewLink("Press").AddArgs("id", id).URL()) + "\n\n")
	return b.String()
}

func renderABC(s *Song) string {
	id := idStr(s.ID)
	return "# 🎼 " + s.Title + ": sheet music\n\n[← back to the song](" + link("song/"+id) + ")\n\n" +
		"This is [ABC notation](https://abcnotation.com). Paste it into any ABC player or editor to hear it or print it.\n\n" +
		"```\n" + SongABC(s.ID) + "```\n"
}

func renderTree(s *Song) string {
	root := s
	for root.Parent != 0 {
		root = mustGet(root.Parent)
	}
	var b strings.Builder
	b.WriteString("# 🌳 Family tree of " + root.Title + "\n\n[← back to " + s.Title + "](" + link("song/"+idStr(s.ID)) + ")\n\n")
	count := 0
	var walk func(n *Song, depth int)
	walk = func(n *Song, depth int) {
		if count >= 200 {
			return
		}
		count++
		mark := ""
		if n.ID == s.ID {
			mark = " ⬅ you are here"
		}
		b.WriteString(strings.Repeat("  ", depth) + "- " + songLink(n) + " by " + addrLink(n.Composer) +
			" · 👏 " + strconv.Itoa(n.Applause) + mark + "\n")
		for _, r := range n.Remixes {
			walk(mustGet(r), depth+1)
		}
	}
	walk(root, 0)
	if count >= 200 {
		b.WriteString("\n*(tree truncated at 200 songs)*\n")
	}
	return b.String()
}

func renderComposer(addr address) string {
	var b strings.Builder
	b.WriteString("# 🧑‍🎤 Composer " + shortAddr(addr) + "\n\n[← Lutebox](" + link("") + ") · [profile](/u/" + addr.String() + ")\n\n")
	v := composers.Get(addr.String())
	if v == nil {
		b.WriteString("No songs yet.\n")
		return b.String()
	}
	c := v.(*Composer)
	b.WriteString("🎼 **" + strconv.Itoa(len(c.Songs)) + "** songs · 👏 **" + strconv.Itoa(c.Applause) +
		"** applause · ✏️ **" + strconv.Itoa(c.Edits) + "** notes written · 💰 **" + gnot(c.Earned) + "** earned\n\n")
	var list []*Song
	for i := len(c.Songs) - 1; i >= 0 && len(list) < 50; i-- {
		list = append(list, mustGet(c.Songs[i]))
	}
	b.WriteString(songTable(list))
	return b.String()
}

func renderGuide() string {
	var b strings.Builder
	b.WriteString("# 📖 Lutebox notation guide\n\n[← Lutebox](" + link("") + ")\n\n")
	b.WriteString("Every song has **4 tracks of 32 steps** (two bars of 16th notes). Each step is one symbol.\n\n")
	b.WriteString("| Symbol | Meaning |\n| --- | --- |\n")
	b.WriteString("| `.` | rest |\n| `-` | hold the previous note one more step |\n")
	b.WriteString("| `0`-`9`, `a`-`e` | scale degree 0-14: `0` is the root, `7` is the root an octave up in a 7-note scale |\n")
	b.WriteString("| `k` `s` `h` `o` | drums only: kick, snare, closed hat, open hat |\n\n")
	b.WriteString("Tracks: **0 Lead** (square wave, high), **1 Harmony** (pulse, middle), **2 Bass** (triangle, low), **3 Drums** (noise).\n\n")
	b.WriteString("Notes are scale degrees, so you cannot play a wrong note, and retuning the song to another key or scale transposes everything.\n\n")
	b.WriteString("## Scales\n\n| Scale | Mood |\n| --- | --- |\n")
	for _, sc := range chiptune.Scales() {
		b.WriteString("| `" + sc.Name + "` | " + sc.Mood + " |\n")
	}
	b.WriteString("\n## Starter patterns\n\n```\n")
	b.WriteString("Lead     0-2-4-..7-6-4-2-0-......4-2-0...   a little jig\n")
	b.WriteString("Bass     0---....4---....5---....4---....   root, fifth, sixth, fifth\n")
	b.WriteString("Drums    k.h.s.h.k.h.s.h.k.h.s.h.k.hks.ho   four-on-the-floor tavern beat\n")
	b.WriteString("```\n\n")
	b.WriteString("## From the command line\n\n```sh\n")
	b.WriteString("gnokey maketx call -pkgpath " + pkgPath() + " -func Compose \\\n  -args \"Mead Hall Jig\" -args D -args dorian -args 132 ...\n")
	b.WriteString("gnokey maketx call -pkgpath " + pkgPath() + " -func Write \\\n  -args 1 -args 0 -args \"0-2-4-..7-6-4-2-0-......4-2-0...\" ...\n")
	b.WriteString("gnokey maketx call -pkgpath " + pkgPath() + " -func Tip -args 1 -send 1000000ugnot ...\n")
	b.WriteString("```\n")
	return b.String()
}

// --------------------------------------------------------------- pieces

func songTable(list []*Song) string {
	if len(list) == 0 {
		return "*No songs yet. Compose the first one!*\n"
	}
	var b strings.Builder
	b.WriteString("| # | Song | Melody | Key | Composer | 👏 | 🔀 |\n| ---: | --- | --- | --- | --- | ---: | ---: |\n")
	for _, s := range list {
		title := songLink(s)
		if s.Pressed {
			title += " 💿"
		} else if s.Jam {
			title += " 🎪"
		}
		b.WriteString("| " + idStr(s.ID) + " | " + title + " | `" + s.Music.Contour() + "` | " + s.Music.KeyLabel() +
			" | " + addrLink(s.Composer) + " | " + strconv.Itoa(s.Applause) + " | " + strconv.Itoa(len(s.Remixes)) + " |\n")
	}
	return b.String()
}

func composerTable(n int) string {
	type row struct {
		c     *Composer
		score int64
	}
	var rows []row
	composers.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Composer)
		rows = append(rows, row{c, c.Earned + int64(c.Applause)*100_000 + int64(len(c.Songs))*10_000})
		return false
	})
	// insertion sort: composer lists are short, and this keeps gas predictable
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].score > rows[j-1].score; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) == 0 {
		return "*Nobody yet. The stage is yours.*\n"
	}
	var b strings.Builder
	b.WriteString("| Composer | Songs | 👏 | Earned |\n| --- | ---: | ---: | ---: |\n")
	for i := 0; i < len(rows) && i < n; i++ {
		c := rows[i].c
		b.WriteString("| " + addrLink(c.Addr) + " | " + strconv.Itoa(len(c.Songs)) + " | " + strconv.Itoa(c.Applause) +
			" | " + gnot(c.Earned) + " |\n")
	}
	return b.String()
}

// latest returns up to n songs, newest first, skipping offset.
func latest(offset, n int) []*Song {
	var out []*Song
	songs.ReverseIterateByOffset(offset, n, func(_ string, v any) bool {
		out = append(out, v.(*Song))
		return false
	})
	return out
}

// topSongs returns the n most applauded songs (ties: newest first),
// scanning at most the 500 newest songs.
func topSongs(n int) []*Song {
	var out []*Song
	songs.ReverseIterateByOffset(0, 500, func(_ string, v any) bool {
		s := v.(*Song)
		if s.Applause == 0 && s.Music.NoteCount() == 0 {
			return false
		}
		out = append(out, s)
		for j := len(out) - 1; j > 0 && out[j].Applause > out[j-1].Applause; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
		if len(out) > n {
			out = out[:n]
		}
		return false
	})
	return out
}

func songByline(s *Song) string {
	line := "by " + addrLink(s.Composer) + " · " + s.Music.KeyLabel() + " · " + strconv.Itoa(s.Music.Tempo) + " bpm · " +
		strconv.Itoa(s.Music.DurationMillis()/100/10) + "." + strconv.Itoa(s.Music.DurationMillis()/100%10) + "s loop"
	if s.Parent != 0 {
		line += " · remix of " + songLink(mustGet(s.Parent))
	}
	return line
}

func statusLine(s *Song) string {
	switch {
	case s.Pressed:
		return "💿 **Pressed:** this song is final and can only be remixed."
	case s.Jam:
		return "🎪 **Open jam:** anyone can write notes."
	}
	return "✏️ **Work in progress:** only the composer edits."
}

func jamLabel(s *Song) string {
	if s.Jam {
		return "close the jam"
	}
	return "open as a jam"
}

func songJSON(s *Song) string {
	return s.Music.JSON(
		`"id":`+idStr(s.ID),
		`"title":`+chiptune.Quote(s.Title),
		`"composer":`+chiptune.Quote(s.Composer.String()),
		`"parent":`+idStr(s.Parent),
		`"applause":`+strconv.Itoa(s.Applause),
		`"pressed":`+strconv.FormatBool(s.Pressed),
	)
}

func songLink(s *Song) string {
	return "[" + s.Title + "](" + link("song/"+idStr(s.ID)) + ")"
}

func addrLink(a address) string {
	return "[" + shortAddr(a) + "](" + link("composer/"+a.String()) + ")"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func button(href, label string) string {
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\" />"
}

func mdLink(label, href string) string { return "[" + label + "](" + href + ")" }

func composeLink(title, key, scale string, tempo int) string {
	return txlink.NewLink("Compose").AddArgs("title", title, "key", key, "scale", scale, "tempo", strconv.Itoa(tempo)).URL()
}

// link builds a gnoweb link to a page of this realm.
func link(page string) string {
	p := "/" + strings.TrimPrefix(pkgPath(), "gno.land/")
	if page == "" {
		return p
	}
	return p + ":" + page
}

// pkgPath is this realm's package path, read at runtime so the code works
// unchanged under any namespace.
func pkgPath() string {
	return unsafe.CurrentRealm().PkgPath()
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

func atoiOr(s string, def int) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return def
	}
	return n
}

func notFound() string {
	return "# 🎻 Lutebox\n\nThat page does not exist. [Back to the tavern](" + link("") + ")\n"
}
