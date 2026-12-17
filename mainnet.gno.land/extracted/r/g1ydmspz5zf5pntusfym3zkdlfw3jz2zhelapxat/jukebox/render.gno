package jukebox

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g1ydmspz5zf5pntusfym3zkdlfw3jz2zhelapxat/tune"
)

// StudioURL is the web studio, where songs are written and heard.
const StudioURL = "https://tavern-jukebox.vercel.app"

// Render draws the jukebox for gnoweb:
//
//	""                  the jukebox: now playing, queue, charts
//	"song/<id>"         one song: score, family tree, remixes
//	"composer/<addr>"   a composer's songs and royalties
//	"write"             how to write a tune, with a form to publish one
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "song":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return notFound()
		}
		return renderSong(id)
	case len(parts) == 2 && parts[0] == "composer":
		return renderComposer(parts[1])
	case path == "write":
		return renderWrite()
	}
	return notFound()
}

func renderHome() string {
	now := nowMs()
	playing, upcoming := split(now)
	var b strings.Builder
	b.WriteString("# The Tavern Jukebox\n\n")
	b.WriteString("A jukebox the whole chain shares. Drop a coin and every listener hears your song at the same moment. ")
	b.WriteString("Every coin goes to the people who wrote it, and remixes pay the songs they came from.\n\n")

	b.WriteString("## Now playing\n\n")
	if playing == nil {
		b.WriteString("The jukebox is quiet. Pick a song below and drop a coin to start it.\n\n")
	} else {
		s := mustSong(playing.Song)
		b.WriteString("### " + songLink(s) + "\n\n")
		b.WriteString("by " + composerLink(s.Composer) + " · played by " + who(playing.Patron) + "\n\n")
		if playing.Note != "" {
			b.WriteString("> " + quoteNote(playing.Note) + "\n\n")
		}
		b.WriteString(s.Tune.ScoreMarkdown("Score of "+safeTitle(s), pressing(s.Tune.Key)) + "\n\n")
		loop := int((now-playing.Start)/s.Tune.LoopMs()) + 1
		if loop > LoopsPerPlay {
			loop = LoopsPerPlay
		}
		b.WriteString(meter(loop, LoopsPerPlay) + " loop " + strconv.Itoa(loop) + " of " + strconv.Itoa(LoopsPerPlay))
		b.WriteString(" · " + strconv.Itoa(s.Tune.BPM) + " bpm · " + tune.KeyName(s.Tune.Key) + " " + tune.ScaleLabel(s.Tune.Scale) + "\n\n")
		b.WriteString(button(queueURL(s.ID), "Play it again · 1 GNOT") + "\n")
		b.WriteString(button(tipURL(s.ID), "Tip the composer · 0.1 GNOT") + "\n\n")
		b.WriteString("[Listen in the studio](" + StudioURL + ") to hear it in sync with everyone else.\n\n")
	}

	if len(upcoming) > 0 {
		b.WriteString("## Up next\n\n| Starts | Song | Composer | Played by | Dedication |\n|---|---|---|---|---|\n")
		for _, p := range upcoming {
			s := mustSong(p.Song)
			note := ""
			if p.Note != "" {
				note = quoteNote(p.Note)
			}
			b.WriteString("| in " + duration(p.Start-now) + " | " + songLink(s) + " | " + composerLink(s.Composer) + " | " + who(p.Patron) + " | " + note + " |\n")
		}
		b.WriteString("\n")
	}

	if len(feed) > 0 {
		b.WriteString("## At the bar\n\n")
		n := 0
		for i := len(feed) - 1; i >= 0 && n < 10; i-- {
			b.WriteString("- " + feedLine(feed[i]) + " · " + ago(now-feed[i].At) + "\n")
			n++
		}
		b.WriteString("\n")
	}

	top := listSongs("top", 0, 10)
	if len(top) > 0 {
		b.WriteString("## Most played\n\n| | Song | Composer | Plays | Tips | Remixes | |\n|---|---|---|---|---|---|---|\n")
		for i, s := range top {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + songLink(s) + " | " + composerLink(s.Composer) + " | " +
				strconv.Itoa(s.Plays) + " | " + gnot(s.Tips) + " | " + strconv.Itoa(s.Remixes) + " | [Queue](" + queueURL(s.ID) + ") |\n")
		}
		b.WriteString("\n")
	}

	if patrons.Size() > 0 {
		b.WriteString("## Regulars\n\n| | Patron | Songs played | Tips | Put in |\n|---|---|---|---|---|\n")
		for i, r := range topPatrons(5) {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + who(r.Addr) + " | " + strconv.Itoa(r.Plays) + " | " +
				strconv.Itoa(r.Tips) + " | " + gnot(r.Spent) + " |\n")
		}
		b.WriteString("\n")
	}

	fresh := listSongs("new", 0, 8)
	if len(fresh) > 0 {
		b.WriteString("## Fresh off the press\n\n")
		for _, s := range fresh {
			line := "- " + songLink(s) + " by " + composerLink(s.Composer)
			if s.Parent != 0 {
				line += ", a remix of " + songLink(mustSong(s.Parent))
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Write a song\n\n")
	b.WriteString("Write a two-bar loop in the [studio](" + StudioURL + "), or [type one in right here](" + local("write") + "). ")
	b.WriteString("Every note snaps to the key you choose, so nothing you write can sound out of tune.\n\n")

	b.WriteString("---\n\n")
	b.WriteString(strconv.Itoa(songs.Size()) + " songs · " + gnot(totalIn) + " paid to composers · ")
	b.WriteString("remixes pass " + strconv.FormatInt(RemixShare, 10) + "% up the family tree · no admin, no house cut\n")
	return b.String()
}

func renderSong(id int) string {
	s, ok := getSong(id)
	if !ok {
		return notFound()
	}
	var b strings.Builder
	b.WriteString("# " + safeTitle(s) + "\n\n")
	line := "Song #" + strconv.Itoa(s.ID) + " by " + composerLink(s.Composer)
	if s.Parent != 0 {
		line += " · a remix of " + songLink(mustSong(s.Parent))
	}
	b.WriteString(line + "\n\n")
	b.WriteString(s.Tune.ScoreMarkdown("Score of "+safeTitle(s), pressing(s.Tune.Key)) + "\n\n")
	b.WriteString(button(queueURL(s.ID), "Queue it · 1 GNOT") + "\n")
	b.WriteString(button(tipURL(s.ID), "Tip · 0.1 GNOT") + "\n")
	b.WriteString(button(StudioURL+"/song/"+strconv.Itoa(s.ID), "Hear it in the studio") + "\n")
	b.WriteString(button(StudioURL+"/remix/"+strconv.Itoa(s.ID), "Remix it") + "\n\n")

	b.WriteString("| Tempo | Key | Plays | Tips | Paid in | From remixes | Remixes |\n|---|---|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(s.Tune.BPM) + " bpm | " + tune.KeyName(s.Tune.Key) + " " + tune.ScaleLabel(s.Tune.Scale) +
		" | " + strconv.Itoa(s.Plays) + " | " + gnot(s.Tips) + " | " + gnot(s.Revenue) + " | " + gnot(s.Upstream) +
		" | " + strconv.Itoa(s.Remixes) + " |\n\n")

	if s.Parent != 0 {
		b.WriteString("## Family tree\n\n")
		var chain []*Song
		for p := s.Parent; p != 0 && len(chain) < MaxDepth; {
			ps := mustSong(p)
			chain = append(chain, ps)
			p = ps.Parent
		}
		for i := len(chain) - 1; i >= 0; i-- {
			b.WriteString(strings.Repeat("  ", len(chain)-1-i) + "- " + songLink(chain[i]) + " by " + composerLink(chain[i].Composer) + "\n")
		}
		b.WriteString(strings.Repeat("  ", len(chain)) + "- **" + safeTitle(s) + "**\n\n")
		b.WriteString("When this song earns, " + strconv.FormatInt(RemixShare, 10) + "% goes up to " + songLink(mustSong(s.Parent)) + ", which passes " +
			strconv.FormatInt(RemixShare, 10) + "% of that further up.\n\n")
	}

	if s.Remixes > 0 {
		b.WriteString("## Remixes\n\n")
		n := 0
		children.Iterate(pad(id)+"/", pad(id)+"0", func(_ string, v any) bool {
			c := mustSong(v.(int))
			b.WriteString("- " + songLink(c) + " by " + composerLink(c.Composer) + " · " + strconv.Itoa(c.Plays) + " plays\n")
			n++
			return n >= 50
		})
		b.WriteString("\n")
	}

	b.WriteString("## The tune\n\n```\n" + strings.ReplaceAll(s.Tune.String(), ";", "\n") + "\n```\n\n")
	b.WriteString("[Back to the jukebox](" + local("") + ")\n")
	return b.String()
}

func renderComposer(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return notFound()
	}
	var b strings.Builder
	name := nameOf(a)
	if name == "" {
		name = short(a)
	}
	b.WriteString("# " + sanitize.TableCell(name) + "\n\n")
	b.WriteString("Royalties earned: **" + gnot(earnedBy(a)) + "** · waiting to be claimed: **" + gnot(creditOf(a)) + "**\n\n")
	if p := patronOf(a); p != nil {
		b.WriteString("At the bar: played " + strconv.Itoa(p.Plays) + " songs and left " + strconv.Itoa(p.Tips) +
			" tips, " + gnot(p.Spent) + " in all.\n\n")
	}
	if creditOf(a) > 0 {
		b.WriteString(button(txlink.NewLink("Claim").URL(), "Claim (sign with this address)") + "\n\n")
	}
	b.WriteString("## Songs\n\n")
	n := 0
	byComposer.ReverseIterate(a.String()+"/", a.String()+"0", func(_ string, v any) bool {
		s := mustSong(v.(int))
		line := "- " + songLink(s) + " · " + strconv.Itoa(s.Plays) + " plays · " + gnot(s.Revenue) + " paid in"
		if s.Parent != 0 {
			line += " · remix of " + songLink(mustSong(s.Parent))
		}
		b.WriteString(line + "\n")
		n++
		return n >= 100
	})
	if n == 0 {
		b.WriteString("No songs yet.\n")
	}
	b.WriteString("\n[Back to the jukebox](" + local("") + ")\n")
	return b.String()
}

func renderWrite() string {
	var b strings.Builder
	b.WriteString("# Write a song\n\n")
	b.WriteString("A song is a two-bar loop on a grid of 32 steps. Write each track as 16 or 32 steps; 16 repeats to fill both bars. ")
	b.WriteString("Spaces and `|` are ignored, so you can write a bar as `x... x... | x... x...`.\n\n")
	b.WriteString("- **kick, snare, hat**: `.` rest, `x` hit, `X` accent\n")
	b.WriteString("- **bass, lead**: `.` rest, `1` to `9` a note of the scale, `-` hold the note before\n")
	b.WriteString("- **bpm** 60 to 180 · **key** C to B (`F#`, `Bb`) · **scale** `major`, `minor`, `dorian`, `penta`, `minpenta`\n\n")
	b.WriteString("Notes count up through the scale from the key, so `1` is the key note and `8` is an octave up in a seven-note scale. ")
	b.WriteString("Nothing you write can be out of key.\n\n")
	b.WriteString("```\nbpm=112;key=A;scale=minor\nkick=x...x...x...x...\nsnare=....x.......x...\nhat=..x...x...x...x.\nbass=1...1.5.4...4.3.\nlead=5-3-1...3-5-6...\n```\n\n")
	b.WriteString("## Publish\n\n")
	b.WriteString("<gno-form exec=\"Publish\">\n")
	b.WriteString("<gno-input name=\"title\" type=\"text\" placeholder=\"Song title\" />\n")
	b.WriteString("<gno-textarea name=\"text\" rows=\"7\" placeholder=\"bpm=112;key=A;scale=minor;kick=x...x...x...x...\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("To remix a song instead, call `Remix` with its number, or open it in the [studio](" + StudioURL + ").\n\n")
	b.WriteString("[Back to the jukebox](" + local("") + ")\n")
	return b.String()
}

func notFound() string {
	return "# Not found\n\nThere's nothing at this address. [Back to the jukebox](" + local("") + ")\n"
}

// feedLine says one line of the room's log in words.
func feedLine(e Event) string {
	var line string
	s, ok := getSong(e.Song)
	title := "a song"
	if ok {
		title = songLink(s)
	}
	switch e.Kind {
	case "play":
		line = who(e.Who) + " played " + title + " for the room"
	case "tip":
		line = who(e.Who) + " tipped " + gnot(e.Amount) + " on " + title
	case "press":
		line = who(e.Who) + " pressed a new record, " + title
	case "remix":
		line = who(e.Who) + " remixed " + title
		if ok && s.Parent != 0 {
			line = who(e.Who) + " pressed " + title + ", a remix of " + songLink(mustSong(s.Parent))
		}
	case "claim":
		line = who(e.Who) + " collected " + gnot(e.Amount) + " in royalties"
	default:
		line = who(e.Who)
	}
	if e.Note != "" {
		line += ": " + quoteNote(e.Note)
	}
	return line
}

// who names an address: its gno.land name when it has one.
func who(a address) string {
	label := nameOf(a)
	if label == "" {
		label = short(a)
	} else {
		label = "@" + label
	}
	return "[" + sanitize.TableCell(label) + "](" + local("composer/"+a.String()) + ")"
}

// quoteNote makes a dedication safe to print in markdown, tables included.
func quoteNote(note string) string {
	return "“" + sanitize.TableCell(note) + "”"
}

func songLink(s *Song) string {
	return "[" + safeTitle(s) + "](" + local("song/"+strconv.Itoa(s.ID)) + ")"
}

func composerLink(a address) string {
	label := nameOf(a)
	if label == "" {
		label = short(a)
	}
	return "[" + sanitize.TableCell(label) + "](" + local("composer/"+a.String()) + ")"
}

func safeTitle(s *Song) string {
	return sanitize.TableCell(s.Title)
}

// local links to a page of this realm.
func local(sub string) string {
	path := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	if sub == "" {
		return path
	}
	return path + ":" + sub
}

func queueURL(id int) string {
	return txlink.NewLink("Queue").AddArgs("id", strconv.Itoa(id), "note", "").SetSend(i64(QueuePrice) + "ugnot").URL()
}

func tipURL(id int) string {
	return txlink.NewLink("Tip").AddArgs("id", strconv.Itoa(id), "note", "").SetSend("100000ugnot").URL()
}

func button(href, label string) string {
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\" />"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

// gnot formats ugnot as GNOT with up to two decimals.
func gnot(u int64) string {
	whole := u / 1_000_000
	cents := (u % 1_000_000) / 10_000
	s := strconv.FormatInt(whole, 10)
	if cents != 0 {
		c := strconv.FormatInt(cents, 10)
		if cents < 10 {
			c = "0" + c
		}
		s += "." + strings.TrimRight(c, "0")
	}
	return s + " GNOT"
}

func duration(ms int64) string {
	if ms < 0 {
		ms = 0
	}
	sec := ms / 1000
	if sec < 60 {
		return strconv.FormatInt(sec, 10) + "s"
	}
	m := sec / 60
	r := sec % 60
	return strconv.FormatInt(m, 10) + "m " + strconv.FormatInt(r, 10) + "s"
}

func ago(ms int64) string {
	sec := ms / 1000
	switch {
	case sec < 60:
		return "just now"
	case sec < 3600:
		return strconv.FormatInt(sec/60, 10) + "m ago"
	case sec < 86400:
		return strconv.FormatInt(sec/3600, 10) + "h ago"
	}
	return strconv.FormatInt(sec/86400, 10) + "d ago"
}

func meter(n, total int) string {
	return strings.Repeat("▮", n) + strings.Repeat("▯", total-n)
}

// vinyl is the colour each key is pressed in, shared with the web studio.
var vinyl = []string{
	"#d9482b", "#1f6f8b", "#e3a72f", "#8a2f3f", "#2f5e9e", "#e57f5b",
	"#a0743a", "#3d7a4f", "#5b4a8e", "#b84a2a", "#2a8c8c", "#cf5f86",
}

// pressing returns the score palette for a song in key k: the melody takes
// the colour of its vinyl.
func pressing(k int) tune.Palette {
	p := tune.DefaultPalette
	if k >= 0 && k < len(vinyl) {
		p.Lead = vinyl[k]
		p.Accent = vinyl[k]
	}
	return p
}
