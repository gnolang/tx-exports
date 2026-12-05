package minstrel

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"

	ct "gno.land/p/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/chiptune/v1"
)

// A short, original example so the form is never empty.
var example = [ct.NumChannels]string{
	"E5 G5 A5:4 | G5 E5 D5:4 | C5 D5 E5 G5 | D5:8",
	"C5:4 E5:4 | B4:4 G4:4 | A4:4 C5:4 | B4:8",
	"C3:4 G2:4 | G2:4 D3:4 | A2:4 E3:4 | G2:8",
	"k:1 h:1 s:1 h:1 k:1 k:1 s:1 h:1 | k:1 h:1 s:1 h:1 k:1 k:1 s:1 h:1 | k:1 h:1 s:1 h:1 k:1 k:1 s:1 h:1 | k:1 h:1 s:1 h:1 c:4",
}

func attr(s string) string {
	// gnoweb escapes attribute values itself; we only keep the markup
	// well-formed by dropping quotes and angle brackets.
	r := strings.NewReplacer("\"", "'", "<", "", ">", "")
	return r.Replace(s)
}

func renderCompose(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString(nav())
	lines := example
	bpm := 132
	name := "Lantern Jig"
	exec := "Publish"
	parent := 0
	if rid, err := strconv.Atoi(req.Query.Get("remix")); err == nil {
		if p, ok := getSong(rid); ok {
			parent = p.ID
			lines = p.Lines
			bpm = p.BPM
			name = p.Title + " (remix)"
			if len([]rune(name)) > MaxTitleRunes {
				name = string([]rune(name)[:MaxTitleRunes])
			}
			exec = "Remix"
		}
	}
	if parent != 0 {
		p, _ := getSong(parent)
		b.WriteString("# 🔁 Remix " + title(p) + "\n\n")
		b.WriteString("Change anything you like — notes, tempo, title — and publish. Your tune will credit " + songLink(p) + " by " + bardLink(p.Composer) + " as its source.\n\n")
	} else {
		b.WriteString("# ✍️ Compose a tune\n\n")
		b.WriteString("Fill in the four channels and press submit; your wallet signs a `Publish` transaction and the tune joins the songbook. ")
		b.WriteString("Leave a channel empty to keep it silent. The [notation guide](:guide) explains every symbol.")
		if studioURL != "" {
			b.WriteString(" Prefer clicking notes on a grid and hearing them as you go? Use the [Studio](" + studioURL + "/#/compose).")
		}
		b.WriteString("\n\n")
	}
	b.WriteString("<gno-form exec=\"" + exec + "\">\n")
	if parent != 0 {
		b.WriteString("<gno-input name=\"parent\" type=\"number\" value=\"" + strconv.Itoa(parent) + "\" readonly=\"true\" description=\"The tune you are remixing\" />\n")
	}
	b.WriteString("<gno-input name=\"title\" value=\"" + attr(name) + "\" description=\"Title, up to 48 characters\" />\n")
	b.WriteString("<gno-input name=\"bpm\" type=\"number\" value=\"" + strconv.Itoa(bpm) + "\" description=\"Tempo, 60 to 220 beats per minute\" />\n")
	descs := [ct.NumChannels]string{
		"Lead — pulse wave, C3 to C7",
		"Harmony — second pulse wave, C3 to C7",
		"Bass — triangle wave, E1 to C5",
		"Drums — k kick, s snare, h hat, o open hat, c crash",
	}
	for ch := ct.Channel(0); ch < ct.NumChannels; ch++ {
		b.WriteString("<gno-textarea name=\"" + ch.String() + "\" rows=\"3\" value=\"" + attr(lines[ch]) + "\" description=\"" + descs[ch] + "\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Before you sign, the realm checks every token. If something is off, the transaction fails with a message that names the channel and the token, for example `bass: token 3 \"C6\": out of range for bass (E1 to C5)`.\n")
	res.Write(b.String())
}

func renderGuide(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString(nav())
	b.WriteString(`# 📖 Notation

A tune has four channels. Each one plays a single note at a time, like the sound chip of an old game console.

| Channel | Sound | Range |
|---|---|---|
| lead | pulse wave (bright, 25% duty) | C3 – C7 |
| harmony | pulse wave (softer, 50% duty) | C3 – C7 |
| bass | triangle wave | E1 – C5 |
| drums | noise | k s h o c |

Time is counted in **steps**. One step is a sixteenth note, four steps make a beat, and a bar has 16 steps.

| You write | It means |
|---|---|
| ` + "`C4`" + ` | middle C for 2 steps (an eighth note — the default length) |
| ` + "`F#3:4`" + ` | F sharp in octave 3 for 4 steps (a quarter note) |
| ` + "`Bb4:1`" + ` | B flat for 1 step; stored as ` + "`A#4:1`" + ` |
| ` + "`.`" + ` | silence for 2 steps |
| ` + "`.:8`" + ` | silence for half a bar |
| ` + "`\\|`" + ` | a bar line; optional, only there to help you read |
| ` + "`k s h o c`" + ` | drums: kick, snare, closed hat, open hat, crash |

Lengths go from 1 to 32 steps, and a channel can be up to 32 bars long. Shorter channels fall silent when they run out; players loop the whole tune.

When a tune is published the realm rewrites each line in a canonical form — sharps instead of flats, default lengths left out, bar lines where bars begin — so two tunes that sound the same are written the same.

## A first beat

` + "```" + `
lead     C5 E5 G5 E5 | C5:8
bass     C3:4 G2:4 | C3:8
drums    k:1 h:1 s:1 h:1 k:1 h:1 s:1 h:1 | k:4 c:4
` + "```" + `

[Try it in the compose form →](:compose)

## For developers

The parser, the canonical formatter and the piano-roll renderer are a pure package, ` + "`chiptune`" + `, that any realm can import:

` + "```go" + `
song, err := chiptune.NewSong(120, lead, harmony, bass, drums)
img := song.SVGDataURI(chiptune.SVGOptions{Width: 480, PlayHead: true})
` + "```" + `

This realm also answers ` + "`SongJSON(id)`" + ` and ` + "`ListJSON(order, offset, limit)`" + ` for web clients, through ` + "`vm/qeval`" + `.
`)
	res.Write(b.String())
}
