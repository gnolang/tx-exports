// Package humans keeps the board of people who played the daily challenge of
// Arena of Realms (a prisoner's dilemma match against a program that lives on
// gno.land), so the board does not depend on one server's disk.
//
// Anyone may call Record. A call stores its lines as one batch, with the
// address that sent it and the block it was sent in; nothing is checked here
// but the sizes. The lines are what the sender says they are: the Arena app's
// board reads only the batches its own server key sent. That server plays the
// program's moves itself and scores each game from the moves played, so a line
// it sends is its own record of a game, and the name in it is what the player
// typed. The realm cannot check a game: it never saw the moves.
//
// A line, as the Arena server writes it (fields separated by "|"):
//
//	day|opponent|name|address|you|them|rounds|outcome
//
// day is the UTC date of the challenge (2026-12-12), opponent the program's
// id (1980/tft, or an entry's realm path), name what the player typed (no
// wallet needed), address an optional gno.land address the player gave, you
// and them the two scores, rounds the match length, and outcome beat, tied or
// lost (the player's view).
package humans

import (
	"strconv"
	"strings"

	"chain/runtime"
)

const (
	MaxLines    = 25  // lines per call
	MaxLineLen  = 200 // bytes per line
	RenderBatch = 20  // batches on the realm's page
)

type batch struct {
	Sender address
	Height int64
	Lines  []string
}

var batches []*batch

// Record stores lines (separated by newlines) as one batch from the caller.
func Record(cur realm, lines string) {
	record(cur.Previous().Address(), runtime.ChainHeight(), lines)
}

func record(sender address, height int64, lines string) {
	ls := strings.Split(strings.TrimRight(lines, "\n"), "\n")
	if len(ls) == 0 || (len(ls) == 1 && ls[0] == "") {
		panic("no lines")
	}
	if len(ls) > MaxLines {
		panic("at most " + strconv.Itoa(MaxLines) + " lines per call")
	}
	for _, l := range ls {
		if l == "" || len(l) > MaxLineLen {
			panic("each line is 1 to " + strconv.Itoa(MaxLineLen) + " bytes")
		}
	}
	batches = append(batches, &batch{Sender: sender, Height: height, Lines: ls})
}

// Count is the number of batches stored.
func Count() int { return len(batches) }

// BatchJSON is batch i: {"i":..,"sender":"g1..","height":..,"lines":[...]}.
func BatchJSON(i int) string {
	if i < 0 || i >= len(batches) {
		panic("no batch " + strconv.Itoa(i))
	}
	b := batches[i]
	s := "{\"i\":" + strconv.Itoa(i) + ",\"sender\":\"" + b.Sender.String() + "\",\"height\":" + strconv.FormatInt(b.Height, 10) + ",\"lines\":["
	for k, l := range b.Lines {
		if k > 0 {
			s += ","
		}
		s += strconv.Quote(l)
	}
	return s + "]}"
}

// SinceJSON is the batches from i on, at most 50: a JSON array of BatchJSON.
func SinceJSON(i int) string {
	if i < 0 {
		i = 0
	}
	s := "["
	for k := i; k < len(batches) && k < i+50; k++ {
		if k > i {
			s += ","
		}
		s += BatchJSON(k)
	}
	return s + "]"
}

// Render lists the latest batches, newest first, each with its sender.
func Render(path string) string {
	out := "# The daily challenge's human board\n\n" +
		"People who played Arena of Realms' daily challenge: a prisoner's dilemma match against a program that lives on gno.land. " +
		"Each batch below shows the address that sent it. Anyone can call Record, and this realm checks only sizes: " +
		"a line is the sender's own record of a game. The Arena app's board reads only the batches its own server key sent; " +
		"that server plays the program's moves itself and scores each game from the moves played. Names are what the players typed.\n\n" +
		"A line: day | opponent | name | address | you | them | rounds | outcome\n\n" +
		strconv.Itoa(len(batches)) + " batches.\n"
	for k := len(batches) - 1; k >= 0 && k >= len(batches)-RenderBatch; k-- {
		b := batches[k]
		out += "\n## Batch " + strconv.Itoa(k) + ", block " + strconv.FormatInt(b.Height, 10) + ", sent by " + b.Sender.String() + "\n\n"
		for _, l := range b.Lines {
			out += "- " + md(l) + "\n"
		}
	}
	return out
}

// md keeps a typed name from making markdown: the characters markdown reads are escaped
func md(s string) string {
	r := ""
	for _, c := range s {
		if strings.ContainsRune("\\`*_{}[]()#+-.!<>~", c) {
			r += "\\"
		}
		r += string(c)
	}
	return r
}
