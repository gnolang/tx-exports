// Package pixelpub is a living pixel mural stored entirely on Gno.land.
//
// Anyone can paint pixels on a shared 32x32 canvas. Every pixel remembers
// who painted it, painters climb a live leaderboard, earn badges, and can
// raise a "toast" (a short public message) at the bar. The admin can close
// a season: the finished mural is archived forever on-chain, the season
// champion is crowned, and a fresh canvas opens with a new theme.
//
// State changes go through crossing functions in actions.gno.
// Read-only data for other realms and web clients lives in api.gno.
// The gnoweb interface lives in render.gno.
package pixelpub

import (
	"errors"
	"strconv"
	"strings"
)

const (
	Width       = 32 // canvas width in pixels
	Height      = 32 // canvas height in pixels
	NumColors   = 9  // palette size; colors are numbered 0..8
	MaxBatch    = 64 // max pixels per PaintMany call
	MaxToastLen = 140
	MaxThemeLen = 80
	MinNameLen  = 3
	MaxNameLen  = 20

	maxFeed   = 25 // events kept in the live feed
	maxToasts = 15 // toasts kept at the bar
)

var (
	errOutOfBounds = errors.New("pixel is outside the canvas (x and y must be 0-31)")
	errBadColor    = errors.New("color must be a number from 0 to 8")
	errEmptyBatch  = errors.New("no pixels given; use the format x,y,color;x,y,color")
	errBatchTooBig = errors.New("too many pixels in one call (max 64)")
	errBadBatch    = errors.New("bad pixel format; use x,y,color;x,y,color (example: 0,0,2;1,0,2)")
	errNoChange    = errors.New("nothing changed: those pixels already carry your paint in that color")
	errEmptyToast  = errors.New("a toast cannot be empty")
	errBadName     = errors.New("name must be 3-20 characters using letters, numbers, _ or -")
	errNameTaken   = errors.New("that name is already taken")
	errNotAdmin    = errors.New("only the PixelPub admin can do this")
	errEmptyTheme  = errors.New("theme cannot be empty")
)

// Row holds one horizontal line of the canvas. Rows are stored as separate
// objects so painting a pixel only rewrites one small row, keeping gas low.
type Row struct {
	Colors []int
	Owners []string
	Counts []int // how many times each pixel was painted this season
}

// Painter is everything PixelPub knows about one address.
type Painter struct {
	Addr         string
	Name         string
	Total        int // pixels painted, all time
	Owned        int // pixels currently showing this painter's paint
	SeasonPaints int // pixels painted this season
	ColorMask    int // bit i set = painter has used color i
	Toasts       int
	Crowns       int // seasons won
	JoinedAt     int // action number when first seen
	LastActive   int // action number of last activity
}

// Event is one entry of the live feed or the bar chatter.
type Event struct {
	Seq  int
	Addr string
	Kind string // "paint", "toast", "name", "season"
	Text string
}

// Season is an archived, finished mural.
type Season struct {
	Number     int
	Theme      string
	Canvas     string // Width*Height digits, one color per pixel
	Paints     int
	Painters   int
	Champion   string
	ChampOwned int
}

type pixelOp struct {
	X     int
	Y     int
	Color int
}

var (
	rows         = newRows()
	painters     = make(map[string]*Painter)
	painterOrder []string
	names        = make(map[string]string) // lowercase name -> address
	feed         []Event
	toasts       []Event
	archive      []Season
	seasonNumber = 1
	seasonTheme  = "Opening night: paint anything you like"
	actions      int // total successful actions, used as a logical clock
	totalPaints  int
	seasonPaints int
	totalToasts  int
)

func newRows() []*Row {
	rs := make([]*Row, Height)
	for y := 0; y < Height; y++ {
		rs[y] = &Row{
			Colors: make([]int, Width),
			Owners: make([]string, Width),
			Counts: make([]int, Width),
		}
	}
	return rs
}

func itoa(n int) string {
	return strconv.Itoa(n)
}

func getPainter(addr string) *Painter {
	p, ok := painters[addr]
	if ok {
		return p
	}
	p = &Painter{Addr: addr, JoinedAt: actions + 1}
	painters[addr] = p
	painterOrder = append(painterOrder, addr)
	return p
}

func validPixel(x, y, color int) error {
	if x < 0 || x >= Width || y < 0 || y >= Height {
		return errOutOfBounds
	}
	if color < 0 || color >= NumColors {
		return errBadColor
	}
	return nil
}

// paintPixel applies one pixel. It returns false (and no error) when the
// pixel already carries the caller's paint in that color.
func paintPixel(caller string, x, y, color int) (bool, error) {
	if err := validPixel(x, y, color); err != nil {
		return false, err
	}
	row := rows[y]
	prev := row.Owners[x]
	if prev == caller && row.Colors[x] == color {
		return false, nil
	}
	p := getPainter(caller)
	if prev != caller {
		if prev != "" {
			if old, ok := painters[prev]; ok && old.Owned > 0 {
				old.Owned--
			}
		}
		p.Owned++
	}
	row.Colors[x] = color
	row.Owners[x] = caller
	row.Counts[x]++
	p.Total++
	p.SeasonPaints++
	p.ColorMask = p.ColorMask | (1 << uint(color))
	totalPaints++
	seasonPaints++
	return true, nil
}

func paintOne(caller string, x, y, color int) error {
	changed, err := paintPixel(caller, x, y, color)
	if err != nil {
		return err
	}
	if !changed {
		return errNoChange
	}
	recordEvent(caller, "paint", "painted "+ColorEmoji(color)+" at ("+itoa(x)+", "+itoa(y)+")")
	painters[caller].LastActive = actions
	return nil
}

func parseBatch(input string) ([]pixelOp, error) {
	input = strings.TrimSpace(input)
	if input == "" {
		return nil, errEmptyBatch
	}
	parts := strings.Split(input, ";")
	ops := make([]pixelOp, 0, len(parts))
	for _, part := range parts {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		fields := strings.Split(part, ",")
		if len(fields) != 3 {
			return nil, errBadBatch
		}
		x, err1 := strconv.Atoi(strings.TrimSpace(fields[0]))
		y, err2 := strconv.Atoi(strings.TrimSpace(fields[1]))
		c, err3 := strconv.Atoi(strings.TrimSpace(fields[2]))
		if err1 != nil || err2 != nil || err3 != nil {
			return nil, errBadBatch
		}
		if err := validPixel(x, y, c); err != nil {
			return nil, err
		}
		ops = append(ops, pixelOp{X: x, Y: y, Color: c})
		if len(ops) > MaxBatch {
			return nil, errBatchTooBig
		}
	}
	if len(ops) == 0 {
		return nil, errEmptyBatch
	}
	return ops, nil
}

func paintBatch(caller string, input string) (int, error) {
	ops, err := parseBatch(input)
	if err != nil {
		return 0, err
	}
	changed := 0
	for _, op := range ops {
		ok, err := paintPixel(caller, op.X, op.Y, op.Color)
		if err != nil {
			return changed, err
		}
		if ok {
			changed++
		}
	}
	if changed == 0 {
		return 0, errNoChange
	}
	recordEvent(caller, "paint", "painted "+itoa(changed)+" pixels")
	painters[caller].LastActive = actions
	return changed, nil
}

func addToast(caller, msg string) error {
	clean := sanitize(msg, MaxToastLen)
	if clean == "" {
		return errEmptyToast
	}
	p := getPainter(caller)
	p.Toasts++
	totalToasts++
	recordEvent(caller, "toast", clean)
	p.LastActive = actions
	toasts = append(toasts, Event{Seq: actions, Addr: caller, Kind: "toast", Text: clean})
	toasts = trimEvents(toasts, maxToasts)
	return nil
}

func setName(caller, name string) error {
	name = strings.TrimSpace(name)
	if len(name) < MinNameLen || len(name) > MaxNameLen {
		return errBadName
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-'
		if !ok {
			return errBadName
		}
	}
	key := strings.ToLower(name)
	if owner, taken := names[key]; taken && owner != caller {
		return errNameTaken
	}
	p := getPainter(caller)
	if p.Name != "" {
		delete(names, strings.ToLower(p.Name))
	}
	names[key] = caller
	p.Name = name
	recordEvent(caller, "name", "is now known as @"+name)
	p.LastActive = actions
	return nil
}

func startSeason(caller, theme string) error {
	if caller != adminAddress {
		return errNotAdmin
	}
	clean := sanitize(theme, MaxThemeLen)
	if clean == "" {
		return errEmptyTheme
	}
	s := Season{
		Number:   seasonNumber,
		Theme:    seasonTheme,
		Canvas:   canvasString(),
		Paints:   seasonPaints,
		Painters: activeSeasonPainters(),
	}
	champ := champion()
	if champ != nil {
		s.Champion = champ.Addr
		s.ChampOwned = champ.Owned
		champ.Crowns++
	}
	archive = append(archive, s)
	for _, addr := range painterOrder {
		p := painters[addr]
		p.Owned = 0
		p.SeasonPaints = 0
	}
	rows = newRows()
	seasonNumber++
	seasonTheme = clean
	seasonPaints = 0
	recordEvent(caller, "season", "opened Season "+itoa(seasonNumber)+": "+clean)
	return nil
}

func setTheme(caller, theme string) error {
	if caller != adminAddress {
		return errNotAdmin
	}
	clean := sanitize(theme, MaxThemeLen)
	if clean == "" {
		return errEmptyTheme
	}
	seasonTheme = clean
	recordEvent(caller, "season", "set the Season "+itoa(seasonNumber)+" theme: "+clean)
	return nil
}

func recordEvent(addr, kind, text string) {
	actions++
	feed = append(feed, Event{Seq: actions, Addr: addr, Kind: kind, Text: text})
	feed = trimEvents(feed, maxFeed)
}

func trimEvents(list []Event, n int) []Event {
	if len(list) <= n {
		return list
	}
	out := make([]Event, n)
	copy(out, list[len(list)-n:])
	return out
}

// sanitize makes user text safe to show in Markdown: it drops characters
// that could build links, images, HTML or tables, collapses whitespace and
// limits the length (in characters, not bytes).
func sanitize(s string, maxRunes int) string {
	out := make([]rune, 0, len(s))
	lastSpace := true
	for _, r := range s {
		if r < 32 || r == '|' {
			r = ' '
		}
		if r == '[' || r == ']' || r == '<' || r == '>' || r == '`' || r == '\\' || r == '(' || r == ')' {
			continue
		}
		if r == ' ' {
			if lastSpace {
				continue
			}
			lastSpace = true
		} else {
			lastSpace = false
		}
		out = append(out, r)
		if len(out) >= maxRunes {
			break
		}
	}
	return strings.TrimSpace(string(out))
}

// canvasString encodes the current canvas as Width*Height digits.
func canvasString() string {
	b := make([]byte, 0, Width*Height)
	for y := 0; y < Height; y++ {
		row := rows[y]
		for x := 0; x < Width; x++ {
			b = append(b, byte('0'+row.Colors[x]))
		}
	}
	return string(b)
}

func activeSeasonPainters() int {
	n := 0
	for _, addr := range painterOrder {
		if painters[addr].SeasonPaints > 0 {
			n++
		}
	}
	return n
}

func countPainters() int {
	n := 0
	for _, addr := range painterOrder {
		if painters[addr].Total > 0 {
			n++
		}
	}
	return n
}

func better(a, b *Painter) bool {
	if a.Owned != b.Owned {
		return a.Owned > b.Owned
	}
	if a.SeasonPaints != b.SeasonPaints {
		return a.SeasonPaints > b.SeasonPaints
	}
	return a.Total > b.Total
}

// topPainters returns up to n painters who have painted at least once,
// best first. It only picks the top n, so it stays cheap with many painters.
func topPainters(n int) []*Painter {
	top := make([]*Painter, 0, n)
	for _, addr := range painterOrder {
		p := painters[addr]
		if p.Total == 0 {
			continue
		}
		// find where p goes in the sorted top list
		pos := len(top)
		for pos > 0 && better(p, top[pos-1]) {
			pos--
		}
		if pos >= n {
			continue
		}
		if len(top) < n {
			top = append(top, nil)
		}
		for i := len(top) - 1; i > pos; i-- {
			top[i] = top[i-1]
		}
		top[pos] = p
	}
	return top
}

func champion() *Painter {
	list := topPainters(1)
	if len(list) == 0 || list[0].Owned == 0 {
		return nil
	}
	return list[0]
}

// rankOf returns a painter's position on the leaderboard (1 = best),
// or 0 if the address has not painted yet.
func rankOf(addr string) int {
	me, ok := painters[addr]
	if !ok || me.Total == 0 {
		return 0
	}
	rank := 1
	for _, other := range painterOrder {
		p := painters[other]
		if other != addr && p.Total > 0 && better(p, me) {
			rank++
		}
	}
	return rank
}

type badge struct {
	Icon   string
	Name   string
	Desc   string
	Earned bool
}

func badgesFor(p *Painter) []badge {
	return []badge{
		{"🎨", "First Stroke", "Paint your first pixel", p.Total >= 1},
		{"🖌️", "Apprentice", "Paint 25 pixels", p.Total >= 25},
		{"🧑‍🎨", "Muralist", "Paint 100 pixels", p.Total >= 100},
		{"🏛️", "Old Master", "Paint 500 pixels", p.Total >= 500},
		{"🏰", "Landlord", "Hold 64 pixels at once", p.Owned >= 64},
		{"🌈", "Full Palette", "Use all 9 colors", p.ColorMask == (1<<NumColors)-1},
		{"🍻", "Regular", "Raise 5 toasts at the bar", p.Toasts >= 5},
		{"👑", "Season Champion", "Hold the most pixels when a season closes", p.Crowns >= 1},
	}
}

func badgeIcons(p *Painter) string {
	out := ""
	for _, b := range badgesFor(p) {
		if b.Earned {
			out += b.Icon
		}
	}
	return out
}

func displayName(addr string) string {
	if p, ok := painters[addr]; ok && p.Name != "" {
		return "@" + p.Name
	}
	return shortAddr(addr)
}

func shortAddr(addr string) string {
	if len(addr) <= 14 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
