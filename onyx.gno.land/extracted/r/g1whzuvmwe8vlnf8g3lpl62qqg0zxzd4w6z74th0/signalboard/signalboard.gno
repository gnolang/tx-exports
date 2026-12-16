// Package signalboard is an on-chain paper-trading signal ledger.
//
// Traders publish a signal (symbol, direction, entry / target / stop)
// before the move, then close it with an exit price. The realm — not
// the author — computes the result in basis points, so a track record
// cannot be edited after the fact: signals are append-only, only the
// author can close their own signal, and closing is final.
//
// Prices are integers in micro-units (price * 1_000_000), e.g. BTC at
// 97,500.25 is 97500250000. This is paper trading only: no funds are
// held, sent, or wagered by this realm.
package signalboard

import (
	"chain"
	"strconv"
	"strings"
)

const (
	SideLong  = "LONG"
	SideShort = "SHORT"

	StatusOpen   = "OPEN"
	StatusClosed = "CLOSED"

	maxNoteLen   = 140
	maxSymbolLen = 16
	renderLimit  = 20
)

type Signal struct {
	ID          int
	Author      address
	Symbol      string
	Side        string
	EntryMicro  int64
	TargetMicro int64
	StopMicro   int64
	Note        string
	Status      string
	ExitMicro   int64
	PnlBps      int64 // basis points, set on close; 100 bps = 1%
}

type AuthorStats struct {
	Author      address
	Posted      int
	Closed      int
	Wins        int
	TotalPnlBps int64
	BestPnlBps  int64
}

var (
	signals []Signal
	stats   = map[address]*AuthorStats{}
	authors []address
)

// PostSignal publishes a new paper-trading signal and returns its ID.
// Target and stop may be 0 for "none"; when set they must sit on the
// correct side of entry for the chosen direction.
func PostSignal(cur realm, symbol, side string, entryMicro, targetMicro, stopMicro int64, note string) int {
	if !cur.Previous().IsUserCall() {
		panic("only a user account can post a signal")
	}
	return postAs(cur.Previous().Address(), symbol, side, entryMicro, targetMicro, stopMicro, note)
}

func postAs(author address, symbol, side string, entryMicro, targetMicro, stopMicro int64, note string) int {
	symbol = strings.ToUpper(strings.TrimSpace(symbol))
	if len(symbol) < 2 || len(symbol) > maxSymbolLen || !validSymbol(symbol) {
		panic("symbol must be 2-16 chars of A-Z 0-9 / - _")
	}
	side = strings.ToUpper(strings.TrimSpace(side))
	if side != SideLong && side != SideShort {
		panic("side must be LONG or SHORT")
	}
	if entryMicro <= 0 {
		panic("entry price must be positive")
	}
	if targetMicro < 0 || stopMicro < 0 {
		panic("target/stop cannot be negative")
	}
	if side == SideLong {
		if targetMicro != 0 && targetMicro <= entryMicro {
			panic("LONG target must be above entry")
		}
		if stopMicro != 0 && stopMicro >= entryMicro {
			panic("LONG stop must be below entry")
		}
	} else {
		if targetMicro != 0 && targetMicro >= entryMicro {
			panic("SHORT target must be below entry")
		}
		if stopMicro != 0 && stopMicro <= entryMicro {
			panic("SHORT stop must be above entry")
		}
	}
	if len(note) > maxNoteLen {
		panic("note too long (max 140 chars)")
	}

	id := len(signals) + 1
	signals = append(signals, Signal{
		ID: id, Author: author, Symbol: symbol, Side: side,
		EntryMicro: entryMicro, TargetMicro: targetMicro, StopMicro: stopMicro,
		Note: note, Status: StatusOpen,
	})
	st := statsFor(author)
	st.Posted++
	chain.Emit("SignalPosted", "id", strconv.Itoa(id), "author", author.String(),
		"symbol", symbol, "side", side)
	return id
}

// CloseSignal closes the caller's own open signal at exitMicro and
// returns the result in basis points. Closing is final.
func CloseSignal(cur realm, id int, exitMicro int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only a user account can close a signal")
	}
	if id < 1 || id > len(signals) {
		panic("no such signal")
	}
	return closeAs(cur.Previous().Address(), id, exitMicro)
}

func closeAs(author address, id int, exitMicro int64) int64 {
	if id < 1 || id > len(signals) {
		panic("no such signal")
	}
	if exitMicro <= 0 {
		panic("exit price must be positive")
	}
	s := &signals[id-1]
	if s.Author != author {
		panic("only the author can close this signal")
	}
	if s.Status != StatusOpen {
		panic("signal already closed")
	}
	var diff int64
	if s.Side == SideLong {
		diff = exitMicro - s.EntryMicro
	} else {
		diff = s.EntryMicro - exitMicro
	}
	s.ExitMicro = exitMicro
	s.PnlBps = diff * 10000 / s.EntryMicro
	s.Status = StatusClosed

	st := statsFor(s.Author)
	st.Closed++
	st.TotalPnlBps += s.PnlBps
	if s.PnlBps > 0 {
		st.Wins++
	}
	if st.Closed == 1 || s.PnlBps > st.BestPnlBps {
		st.BestPnlBps = s.PnlBps
	}
	chain.Emit("SignalClosed", "id", strconv.Itoa(id),
		"pnlBps", strconv.FormatInt(s.PnlBps, 10))
	return s.PnlBps
}

func statsFor(author address) *AuthorStats {
	st, ok := stats[author]
	if !ok {
		st = &AuthorStats{Author: author}
		stats[author] = st
		authors = append(authors, author)
	}
	return st
}

func validSymbol(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '/' || c == '-' || c == '_' {
			continue
		}
		return false
	}
	return true
}

// Count returns how many signals have ever been posted.
func Count() int { return len(signals) }

// GetSignal returns a one-line summary, or "" if the ID is unknown.
func GetSignal(id int) string {
	if id < 1 || id > len(signals) {
		return ""
	}
	return describe(signals[id-1])
}

// AuthorRecord returns "posted closed wins totalPnlBps bestPnlBps"
// for an author, or "" if they have never posted.
func AuthorRecord(author address) string {
	st, ok := stats[author]
	if !ok {
		return ""
	}
	return strconv.Itoa(st.Posted) + " " + strconv.Itoa(st.Closed) + " " +
		strconv.Itoa(st.Wins) + " " + strconv.FormatInt(st.TotalPnlBps, 10) +
		" " + strconv.FormatInt(st.BestPnlBps, 10)
}

func describe(s Signal) string {
	out := "#" + strconv.Itoa(s.ID) + " " + s.Side + " " + s.Symbol +
		" entry " + formatMicro(s.EntryMicro)
	if s.TargetMicro != 0 {
		out += " target " + formatMicro(s.TargetMicro)
	}
	if s.StopMicro != 0 {
		out += " stop " + formatMicro(s.StopMicro)
	}
	out += " [" + s.Status + "]"
	if s.Status == StatusClosed {
		out += " exit " + formatMicro(s.ExitMicro) +
			" pnl " + formatBps(s.PnlBps)
	}
	out += " by " + s.Author.String()
	if s.Note != "" {
		out += " — " + escapeInline(s.Note)
	}
	return out
}

// formatMicro renders micro-units as a decimal with up to 6 places,
// trailing zeros trimmed: 97500250000 -> "97500.25".
func formatMicro(v int64) string {
	whole := v / 1000000
	frac := v % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}

// formatBps renders basis points as a signed percent: 250 -> "+2.50%".
func formatBps(bps int64) string {
	sign := "+"
	v := bps
	if bps < 0 {
		sign = "-"
		v = -bps
	}
	frac := v % 100
	fs := strconv.FormatInt(frac+100, 10)[1:]
	return sign + strconv.FormatInt(v/100, 10) + "." + fs + "%"
}

// escapeInline keeps user text from breaking the markdown table/list.
func escapeInline(s string) string {
	r := strings.NewReplacer("\n", " ", "\r", " ", "|", "/", "<", "(", ">", ")",
		"[", "(", "]", ")", "`", "'")
	return r.Replace(s)
}

// Render shows the board: latest signals first, then the leaderboard
// by total closed PnL.
func Render(path string) string {
	out := "# SignalBoard\n\n" +
		"On-chain paper-trading signal ledger. Signals are posted before " +
		"the move and cannot be edited; the realm computes PnL on close. " +
		"Paper only — no funds held or wagered.\n\n" +
		"**" + strconv.Itoa(len(signals)) + " signals** by **" +
		strconv.Itoa(len(authors)) + " traders**\n\n## Latest signals\n\n"
	if len(signals) == 0 {
		out += "_No signals yet. Post the first one from the Actions tab: " +
			"`PostSignal(symbol, side, entryMicro, targetMicro, stopMicro, note)` " +
			"with prices in micro-units (price x 1,000,000)._\n"
		return out
	}
	shown := 0
	for i := len(signals) - 1; i >= 0 && shown < renderLimit; i-- {
		out += "- " + describe(signals[i]) + "\n"
		shown++
	}
	out += "\n## Leaderboard (closed PnL)\n\n" +
		"| Trader | Posted | Closed | Wins | Total PnL | Best |\n" +
		"|---|---|---|---|---|---|\n"
	// Insertion sort authors by total PnL desc; author count is small
	// and Render is a free read-only query.
	ranked := make([]address, len(authors))
	copy(ranked, authors)
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && stats[ranked[j]].TotalPnlBps > stats[ranked[j-1]].TotalPnlBps; j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	for _, a := range ranked {
		st := stats[a]
		out += "| " + a.String() + " | " + strconv.Itoa(st.Posted) + " | " +
			strconv.Itoa(st.Closed) + " | " + strconv.Itoa(st.Wins) + " | " +
			formatBps(st.TotalPnlBps) + " | " + formatBps(st.BestPnlBps) + " |\n"
	}
	out += "\n_Prices are micro-units (x1,000,000). PnL in basis points " +
		"computed by the realm at close; authors cannot edit or delete signals._\n"
	return out
}
