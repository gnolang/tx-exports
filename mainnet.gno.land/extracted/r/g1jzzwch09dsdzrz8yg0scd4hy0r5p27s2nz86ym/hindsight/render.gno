package hindsight

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// sealMakerURL is the page that writes the fingerprint in your browser, so
// your prediction never leaves your device until you open it.
const sealMakerURL = "https://charliewonders.github.io/hindsight/"

const listSize = 5

// Render serves the realm pages:
//
//	""         home
//	"p/<id>"   one prediction
//	"u/<addr>" one person's predictions
//	"board"    the full Called-it board
//	"all"      every prediction, newest first
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	switch {
	case path == "":
		return renderHome()
	case path == "board":
		return renderBoard(0)
	case path == "all":
		return renderAll()
	case strings.HasPrefix(path, "p/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "p/"))
		if err != nil {
			return renderNotFound()
		}
		return renderPrediction(id)
	case strings.HasPrefix(path, "u/"):
		return renderPerson(strings.TrimPrefix(path, "u/"))
	}
	return renderNotFound()
}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func link(sub string) string { return base() + ":" + sub }

func renderHome() string {
	now := time.Now()
	var b strings.Builder
	b.WriteString("# Hindsight\n\n")
	b.WriteString("**Seal a prediction today. Open it later. Prove you called it.**\n\n")
	b.WriteString("Write down what you think will happen in 2027. Only a fingerprint goes on the chain, so nobody can read it and you cannot change it. When the day comes, open it, and let everyone judge: did you call it?\n\n")
	b.WriteString("[Seal a prediction](" + sealMakerURL + ") | [Called-it board](" + link("board") + ") | [Every prediction](" + link("all") + ")\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Seal.** The seal maker turns your prediction and a secret into a fingerprint in your browser. Only the fingerprint, a public topic and an opening date go on the chain.\n")
	b.WriteString("2. **Open.** After the opening date, send the text and the secret. The realm checks they match the fingerprint exactly.\n")
	b.WriteString("3. **Judge.** Anyone else marks it right or wrong. With " + strconv.Itoa(MinVotes) + " or more votes, the majority decides.\n\n")
	b.WriteString("Predictions not opened within 7 days of their date show as **Kept closed**, and count against you on the board. No hiding the misses.\n\n")

	sealed, opened, called := 0, 0, 0
	predictions.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Prediction)
		sealed++
		if p.Opened {
			opened++
		}
		if p.StatusAt(now) == StatusCalledIt {
			called++
		}
		return false
	})
	b.WriteString("**" + strconv.Itoa(sealed) + "** sealed | **" + strconv.Itoa(opened) + "** opened | **" + strconv.Itoa(called) + "** called it\n\n")

	if sealed == 0 {
		b.WriteString("## Be the first\n\nNo predictions yet. [Seal the first one](" + sealMakerURL + ").\n")
		return b.String()
	}

	soon := openingSoon(now, listSize)
	if len(soon) > 0 {
		b.WriteString("## Opening soon\n\n")
		for _, p := range soon {
			b.WriteString(cardLine(p, now))
		}
		b.WriteString("\n")
	}

	recent := recentlyOpened(listSize)
	if len(recent) > 0 {
		b.WriteString("## Just opened: your verdict\n\n")
		for _, p := range recent {
			b.WriteString(cardLine(p, now))
		}
		b.WriteString("\n")
	}

	b.WriteString(renderBoard(listSize))
	return b.String()
}

// cardLine is a one-line summary that links to the prediction page.
func cardLine(p *Prediction, now time.Time) string {
	s := p.StatusAt(now)
	line := "- " + s.Icon() + " " + s.Label() + ": [" + sanitize.InlineText(p.Topic) + "](" + link("p/"+strconv.Itoa(p.ID)) + ")"
	switch s {
	case StatusSealed:
		line += ", opens " + relative(now, p.OpensAt)
	case StatusAwaiting, StatusCalledIt, StatusMissed:
		line += ", " + strconv.Itoa(p.Right) + " right, " + strconv.Itoa(p.Wrong) + " wrong"
	}
	return line + " by " + who(p.Author) + "\n"
}

func renderPrediction(id int) string {
	v := predictions.Get(padID(id))
	if v == nil {
		return renderNotFound()
	}
	p := v.(*Prediction)
	now := time.Now()
	s := p.StatusAt(now)

	var b strings.Builder
	b.WriteString("[Hindsight](" + base() + ") / Prediction " + strconv.Itoa(p.ID) + "\n\n")
	b.WriteString("# " + sanitize.InlineText(p.Topic) + "\n\n")
	b.WriteString(s.Icon() + " **" + s.Label() + "**\n\n")
	b.WriteString("By " + who(p.Author) + "\n\n")
	b.WriteString("Sealed " + FormatTime(p.SealedAt) + ". Opens " + FormatTime(p.OpensAt))
	if s == StatusSealed {
		b.WriteString(" (" + relative(now, p.OpensAt) + ")")
	}
	b.WriteString(".\n\n")

	if p.Opened {
		b.WriteString("## The prediction\n\n")
		b.WriteString("> " + sanitize.InlineText(p.Text) + "\n\n")
		b.WriteString("Opened " + FormatTime(p.OpenedAt) + ". The text matches the fingerprint sealed on " + FormatTime(p.SealedAt) + ", so it was not changed.\n\n")
		b.WriteString("## Verdict\n\n")
		b.WriteString("**" + strconv.Itoa(p.Right) + "** right | **" + strconv.Itoa(p.Wrong) + "** wrong")
		if p.Right+p.Wrong < MinVotes {
			b.WriteString(" (needs " + strconv.Itoa(MinVotes-(p.Right+p.Wrong)) + " more to decide)")
		}
		b.WriteString("\n\n")
		right := txlink.NewLink("Judge").AddArgs("id", strconv.Itoa(p.ID), "verdict", verdictRight).URL()
		wrong := txlink.NewLink("Judge").AddArgs("id", strconv.Itoa(p.ID), "verdict", verdictWrong).URL()
		b.WriteString("Did they call it? [Mark as right](" + right + ") | [Mark as wrong](" + wrong + ")\n\n")
		b.WriteString("You can vote once, and not on your own prediction.\n\n")
	} else {
		b.WriteString("## Sealed fingerprint\n\n")
		b.WriteString("`" + p.Fingerprint + "`\n\n")
		b.WriteString("This is sha256 of the secret, a colon, and the prediction text. Nobody can read the prediction from it, and any change to the text would give a different fingerprint.\n\n")
		switch s {
		case StatusReady:
			open := txlink.NewLink("Open").URL()
			b.WriteString("It is time. The author can [open it here](" + open + ") with the text and secret, or from the [seal maker](" + sealMakerURL + "), which remembers them.\n\n")
		case StatusKeptClosed:
			b.WriteString("The author did not open this within 7 days of its date. It counts as kept closed on the board.\n\n")
		}
	}
	return b.String()
}

func renderPerson(addr string) string {
	t := byAuthor.Get(addr)
	if t == nil {
		return "[Hindsight](" + base() + ") / Person\n\n# No predictions yet\n\nThis address has not sealed anything. [Seal a prediction](" + sealMakerURL + ").\n"
	}
	now := time.Now()
	var b strings.Builder
	b.WriteString("[Hindsight](" + base() + ") / Person\n\n")
	b.WriteString("# Predictions by " + shortAddr(addr) + "\n\n")
	st := statsFor(t.(*avl.Tree), now)
	b.WriteString("**" + strconv.Itoa(st.called) + "** called it | **" + strconv.Itoa(st.missed) + "** missed | **" + strconv.Itoa(st.kept) + "** kept closed | **" + strconv.Itoa(st.sealed) + "** still sealed\n\n")
	t.(*avl.Tree).ReverseIterate("", "", func(_ string, v any) bool {
		b.WriteString(cardLine(v.(*Prediction), now))
		return false
	})
	return b.String()
}

func renderAll() string {
	now := time.Now()
	var b strings.Builder
	b.WriteString("[Hindsight](" + base() + ") / Every prediction\n\n# Every prediction\n\nNewest first.\n\n")
	n := 0
	predictions.ReverseIterate("", "", func(_ string, v any) bool {
		b.WriteString(cardLine(v.(*Prediction), now))
		n++
		return n >= 200
	})
	if n == 0 {
		b.WriteString("Nothing sealed yet. [Seal the first one](" + sealMakerURL + ").\n")
	}
	return b.String()
}

type personStats struct {
	addr                         string
	called, missed, kept, sealed int
}

// score: called predictions first, then fewer misses and fewer kept closed.
func (s personStats) better(o personStats) bool {
	if s.called != o.called {
		return s.called > o.called
	}
	if s.missed+s.kept != o.missed+o.kept {
		return s.missed+s.kept < o.missed+o.kept
	}
	return s.addr < o.addr
}

func statsFor(t *avl.Tree, now time.Time) personStats {
	st := personStats{}
	t.Iterate("", "", func(_ string, v any) bool {
		switch v.(*Prediction).StatusAt(now) {
		case StatusCalledIt:
			st.called++
		case StatusMissed:
			st.missed++
		case StatusKeptClosed:
			st.kept++
		case StatusSealed, StatusReady:
			st.sealed++
		}
		return false
	})
	return st
}

// renderBoard shows the Called-it board; limit 0 means everyone.
func renderBoard(limit int) string {
	now := time.Now()
	var rows []personStats
	byAuthor.Iterate("", "", func(addr string, v any) bool {
		st := statsFor(v.(*avl.Tree), now)
		st.addr = addr
		if st.called+st.missed+st.kept > 0 {
			rows = append(rows, st)
		}
		return false
	})
	// insertion sort: the board is small and this keeps the code obvious
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].better(rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}

	var b strings.Builder
	if limit == 0 {
		b.WriteString("[Hindsight](" + base() + ") / Board\n\n# Called-it board\n\n")
	} else {
		b.WriteString("## Called-it board\n\n")
	}
	if len(rows) == 0 {
		b.WriteString("No verdicts yet. The board fills up as predictions open and get judged.\n\n")
		return b.String()
	}
	b.WriteString("| Rank | Who | Called it | Missed | Kept closed |\n|---|---|---|---|---|\n")
	for i, r := range rows {
		if limit > 0 && i >= limit {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + "[" + shortAddr(r.addr) + "](" + link("u/"+r.addr) + ") | " +
			strconv.Itoa(r.called) + " | " + strconv.Itoa(r.missed) + " | " + strconv.Itoa(r.kept) + " |\n")
	}
	b.WriteString("\n")
	if limit > 0 && len(rows) > limit {
		b.WriteString("[See the full board](" + link("board") + ")\n\n")
	}
	return b.String()
}

func openingSoon(now time.Time, n int) []*Prediction {
	var out []*Prediction
	predictions.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Prediction)
		if p.StatusAt(now) != StatusSealed {
			return false
		}
		// keep out sorted by OpensAt, at most n items
		i := len(out)
		out = append(out, p)
		for i > 0 && out[i].OpensAt.Before(out[i-1].OpensAt) {
			out[i], out[i-1] = out[i-1], out[i]
			i--
		}
		if len(out) > n {
			out = out[:n]
		}
		return false
	})
	return out
}

func recentlyOpened(n int) []*Prediction {
	var out []*Prediction
	predictions.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Prediction)
		if !p.Opened {
			return false
		}
		i := len(out)
		out = append(out, p)
		for i > 0 && out[i].OpenedAt.After(out[i-1].OpenedAt) {
			out[i], out[i-1] = out[i-1], out[i]
			i--
		}
		if len(out) > n {
			out = out[:n]
		}
		return false
	})
	return out
}

func renderNotFound() string {
	return "# Not found\n\nThat page does not exist. [Back to Hindsight](" + base() + ")\n"
}

func who(a address) string {
	return "[" + shortAddr(a.String()) + "](" + link("u/"+a.String()) + ")"
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return sanitize.InlineText(a)
	}
	return sanitize.InlineText(a[:8] + "…" + a[len(a)-4:])
}

// relative says "in 3 days", "in 5 hours" or "in 12 minutes".
func relative(now, t time.Time) string {
	d := t.Sub(now)
	if d <= 0 {
		return "now"
	}
	switch {
	case d >= 48*time.Hour:
		return "in " + strconv.Itoa(int(d/(24*time.Hour))) + " days"
	case d >= 2*time.Hour:
		return "in " + strconv.Itoa(int(d/time.Hour)) + " hours"
	case d >= 2*time.Minute:
		return "in " + strconv.Itoa(int(d/time.Minute)) + " minutes"
	}
	return "in a moment"
}
