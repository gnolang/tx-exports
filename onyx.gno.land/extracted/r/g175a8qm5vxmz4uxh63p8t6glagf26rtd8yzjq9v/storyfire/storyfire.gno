// Package storyfire is "Storyfire Tavern": a collaborative on-chain saga
// written one line at a time by the patrons of a tavern on Gno.land.
//
// Patrons join the tavern, take turns adding one line to the chapter that
// is currently being written around the fire, tip the lines they love
// (tips go straight to the line's author), and raise toasts that fill the
// chapter pot. When a chapter reaches ChapterSize lines it closes: the
// most-tipped line becomes the Legend of the Chapter and its author is
// paid the whole pot of toasts. The chapter is then archived and a new
// one opens. Ink fees stay in the tavern till (the realm's balance) and
// are never part of the pot, so a payout can never exceed what the
// toasters put in.
//
// Built for the Gnome Tavern Hackathon (DoraHacks, Dec 2026).
package storyfire

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// ---------------------------------------------------------------------------
// Parameters (fixed at deploy time; no governance surface by design).
// ---------------------------------------------------------------------------

const (
	// InkFee is the ugnot a patron must attach to AddLine.
	// 1 GNOT = 1_000_000 ugnot, so the fee is 0.01 GNOT.
	InkFee int64 = 10_000
	// ChapterSize is the number of lines that closes a chapter.
	ChapterSize = 20
	// MaxLineLen caps one story line, in characters.
	MaxLineLen = 140
	// MaxNameLen caps a patron's tavern name, in characters.
	MaxNameLen = 24
	// Denom is the only coin this realm accepts.
	Denom = "ugnot"
)

// ---------------------------------------------------------------------------
// State.
// ---------------------------------------------------------------------------

// Patron is one registered tavern guest.
type Patron struct {
	Addr     address
	Name     string
	Lines    int   // lines written, all chapters
	TipsRecv int64 // ugnot received in tips, all chapters
	Legends  int   // chapters won
	PotsWon  int64 // ugnot won from chapter pots
}

// Line is one line of the saga.
type Line struct {
	ID     int
	Author address
	Text   string
	Tips   int64 // ugnot tipped to this line in its chapter
}

// Chapter is one chapter of the saga, open or closed.
type Chapter struct {
	Number     int
	Lines      []*Line
	Pool       int64 // ugnot in the pot (toasts only), open chapter only
	LegendID   int   // winning line ID once closed; -1 while open
	LegendAuth address
	PotPaid    int64
	Closed     bool
}

var (
	patrons   = map[string]*Patron{} // keyed by address string
	patronSeq []*Patron              // join order, for stable rendering
	chapters  []*Chapter             // chapters[0] is chapter 1
	lineCount int                    // total lines ever written
)

// init opens chapter 1.
func init() {
	chapters = append(chapters, &Chapter{Number: 1, LegendID: -1})
}

func curChapter() *Chapter { return chapters[len(chapters)-1] }

func patronOf(addr address) *Patron { return patrons[string(addr)] }

// requireUserCall rejects anything but a direct end-user (maketx call)
// invocation: the payment checks below read the transaction-level coin
// envelope, which only describes coins that actually landed at this
// realm when the caller is a pure EOA (see chain/runtime/unsafe docs).
func requireUserCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("storyfire: only user-call (maketx call) accepted")
	}
	return cur.Previous().Address()
}

// sentAmount returns how much of Denom was attached to the transaction.
func sentAmount() int64 {
	return unsafe.OriginSend().AmountOf(Denom)
}

// requireJoined returns the caller's patron record or panics.
func requireJoined(caller address) *Patron {
	p := patronOf(caller)
	if p == nil {
		panic("storyfire: join the tavern first with Join(name)")
	}
	return p
}

// ---------------------------------------------------------------------------
// Public calls.
// ---------------------------------------------------------------------------

// Join registers the caller as a patron of the tavern under a tavern
// name. Free; one registration per address; names are display-only.
func Join(cur realm, name string) {
	caller := requireUserCall(cur)
	name = strings.TrimSpace(name)
	if name == "" {
		panic("storyfire: name must not be empty")
	}
	if len([]rune(name)) > MaxNameLen {
		panic("storyfire: name too long (max 24 characters)")
	}
	if patronOf(caller) != nil {
		panic("storyfire: this address has already joined the tavern")
	}
	p := &Patron{Addr: caller, Name: name}
	patrons[string(caller)] = p
	patronSeq = append(patronSeq, p)
}

// AddLine appends one line to the current chapter. The caller must
// attach exactly InkFee ugnot. A patron may not write two lines in a
// row. If this line completes the chapter, the chapter settles at once.
func AddLine(cur realm, text string) {
	caller := requireUserCall(cur)
	p := requireJoined(caller)
	text = strings.TrimSpace(text)
	if text == "" {
		panic("storyfire: a line must not be empty")
	}
	if len([]rune(text)) > MaxLineLen {
		panic("storyfire: line too long (max 140 characters)")
	}
	if sentAmount() != InkFee {
		panic("storyfire: attach exactly the ink fee of 10000ugnot (0.01 GNOT)")
	}
	ch := curChapter()
	if n := len(ch.Lines); n > 0 && ch.Lines[n-1].Author == caller {
		panic("storyfire: no two lines in a row — wait for another patron")
	}
	lineCount++
	ln := &Line{ID: lineCount, Author: caller, Text: text}
	ch.Lines = append(ch.Lines, ln)
	p.Lines++

	if len(ch.Lines) >= ChapterSize {
		settleChapter(cur, ch)
	}
}

// TipLine tips the author of a line of the CURRENT chapter. The whole
// attached amount (any positive amount of ugnot) is forwarded to the
// author immediately; the realm keeps nothing from tips.
func TipLine(cur realm, lineID int) {
	caller := requireUserCall(cur)
	requireJoined(caller)
	amt := sentAmount()
	if amt <= 0 {
		panic("storyfire: attach some ugnot to tip")
	}
	ch := curChapter()
	ln := findLine(ch, lineID)
	if ln == nil {
		panic("storyfire: no such line in the current chapter")
	}
	if ln.Author == caller {
		panic("storyfire: you cannot tip your own line")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), ln.Author, chain.NewCoins(chain.NewCoin(Denom, amt)))
	ln.Tips += amt
	patronOf(ln.Author).TipsRecv += amt
}

// Toast raises a toast: the attached ugnot goes into the current
// chapter's pot, paid in full to the Legend when the chapter closes.
func Toast(cur realm) {
	caller := requireUserCall(cur)
	requireJoined(caller)
	amt := sentAmount()
	if amt <= 0 {
		panic("storyfire: attach some ugnot to raise a toast")
	}
	curChapter().Pool += amt
}

// ---------------------------------------------------------------------------
// Chapter settlement.
// ---------------------------------------------------------------------------

func findLine(ch *Chapter, id int) *Line {
	for _, ln := range ch.Lines {
		if ln.ID == id {
			return ln
		}
	}
	return nil
}

// pickLegend returns the winning line of a full chapter: the most-tipped
// line; ties go to the earliest line that reached the top amount.
func pickLegend(ch *Chapter) *Line {
	var best *Line
	for _, ln := range ch.Lines {
		if best == nil || ln.Tips > best.Tips {
			best = ln
		}
	}
	return best
}

// settleChapter closes a full chapter: it records the Legend, pays the
// whole pot (toasts only) to the Legend's author, and opens the next
// chapter.
func settleChapter(cur realm, ch *Chapter) {
	legend := pickLegend(ch)
	ch.Closed = true
	ch.LegendID = legend.ID
	ch.LegendAuth = legend.Author
	ch.PotPaid = ch.Pool
	if ch.Pool > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), legend.Author,
			chain.NewCoins(chain.NewCoin(Denom, ch.Pool)))
	}
	if w := patronOf(legend.Author); w != nil {
		w.Legends++
		w.PotsWon += ch.Pool
	}
	chapters = append(chapters, &Chapter{Number: ch.Number + 1, LegendID: -1})
}

// ---------------------------------------------------------------------------
// Read helpers (used by Render and by tests).
// ---------------------------------------------------------------------------

// CurrentChapter returns the number of the chapter being written.
func CurrentChapter() int { return curChapter().Number }

// CurrentPool returns the ugnot currently in the open chapter's pot.
func CurrentPool() int64 { return curChapter().Pool }

// PatronCount returns how many patrons have joined.
func PatronCount() int { return len(patronSeq) }

// ---------------------------------------------------------------------------
// Rendering (gnoweb).
// ---------------------------------------------------------------------------

// Render serves the tavern's pages:
//
//	""               the open chapter, the pot, and the Hall of Legends
//	"chapter/<n>"    a chapter, open or archived
//	"patron/<addr>"  one patron's record
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "chapter":
		n, err := strconv.Atoi(parts[1])
		if err != nil || n < 1 || n > len(chapters) {
			return "# Storyfire Tavern\n\nNo such chapter."
		}
		return renderChapter(chapters[n-1])
	case len(parts) == 2 && parts[0] == "patron":
		return renderPatron(parts[1])
	default:
		return "# Storyfire Tavern\n\nUnknown page. Try the front door."
	}
}

func renderHome() string {
	ch := curChapter()
	var b strings.Builder
	b.WriteString("# 🔥 Storyfire Tavern\n\n")
	b.WriteString("A saga written together, one line at a time, around the fire.\n\n")
	b.WriteString("**Chapter " + strconv.Itoa(ch.Number) + "** — " +
		strconv.Itoa(len(ch.Lines)) + "/" + strconv.Itoa(ChapterSize) +
		" lines · pot: **" + strconv.FormatInt(ch.Pool, 10) + " ugnot** in toasts\n\n")
	b.WriteString("## The story so far\n\n")
	if len(ch.Lines) == 0 {
		b.WriteString("_The fire is lit. The first line is yours._\n\n")
	}
	for _, ln := range ch.Lines {
		b.WriteString(strconv.Itoa(ln.ID) + ". " + ln.Text + " — *" +
			nameOf(ln.Author) + "* (" + strconv.FormatInt(ln.Tips, 10) + " ugnot in tips)\n")
	}
	b.WriteString("\n## Hall of Legends\n\n")
	hasLegend := false
	for _, c := range chapters {
		if c.Closed {
			hasLegend = true
			b.WriteString("- Chapter " + strconv.Itoa(c.Number) + ": **" +
				nameOf(c.LegendAuth) + "** — line " + strconv.Itoa(c.LegendID) +
				", pot " + strconv.FormatInt(c.PotPaid, 10) + " ugnot\n")
		}
	}
	if !hasLegend {
		b.WriteString("_No legend yet. Finish a chapter to carve the first name._\n")
	}
	b.WriteString("\n## Patrons by the fire\n\n")
	for _, p := range patronSeq {
		b.WriteString("- **" + p.Name + "** — " + strconv.Itoa(p.Lines) +
			" lines · " + strconv.FormatInt(p.TipsRecv, 10) + " ugnot tipped · " +
			strconv.Itoa(p.Legends) + " legends\n")
	}
	b.WriteString("\n---\n")
	b.WriteString("Join with `Join(name)` · write with `AddLine(text)` + 10000ugnot ink fee · ")
	b.WriteString("tip with `TipLine(id)` · fill the pot with `Toast()`.\n")
	return b.String()
}

func renderChapter(ch *Chapter) string {
	var b strings.Builder
	b.WriteString("# Chapter " + strconv.Itoa(ch.Number) + "\n\n")
	for _, ln := range ch.Lines {
		marker := ""
		if ch.Closed && ln.ID == ch.LegendID {
			marker = " 👑"
		}
		b.WriteString(strconv.Itoa(ln.ID) + ". " + ln.Text + " — *" +
			nameOf(ln.Author) + "* (" + strconv.FormatInt(ln.Tips, 10) +
			" ugnot in tips)" + marker + "\n")
	}
	if ch.Closed {
		b.WriteString("\n**Legend:** " + nameOf(ch.LegendAuth) +
			" · pot paid: " + strconv.FormatInt(ch.PotPaid, 10) + " ugnot\n")
	} else {
		b.WriteString("\n_Still being written — pot so far: " +
			strconv.FormatInt(ch.Pool, 10) + " ugnot._\n")
	}
	return b.String()
}

func renderPatron(addrStr string) string {
	p := patrons[addrStr]
	if p == nil {
		return "# Storyfire Tavern\n\nNo patron at that address."
	}
	return "# " + p.Name + "\n\n" +
		"- Lines written: " + strconv.Itoa(p.Lines) + "\n" +
		"- Tips received: " + strconv.FormatInt(p.TipsRecv, 10) + " ugnot\n" +
		"- Chapters won: " + strconv.Itoa(p.Legends) + "\n" +
		"- Pots won: " + strconv.FormatInt(p.PotsWon, 10) + " ugnot\n"
}

func nameOf(addr address) string {
	if p := patronOf(addr); p != nil {
		return p.Name
	}
	return string(addr)
}
