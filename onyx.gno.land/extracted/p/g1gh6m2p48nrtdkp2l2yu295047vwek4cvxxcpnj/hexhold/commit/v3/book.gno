package commit

import (
	"errors"
	"strconv"
	"strings"
)

// Book keeps the commitments of every epoch still open, as text, one line per
// player and epoch:
//
//	epoch player hash
//	epoch player hash 12:orders 16:salt    once revealed
//
// A realm that stored a Round per epoch would pay for a new object every
// epoch; a Book is one string that grows by a line per commitment. Commit and
// Reveal touch only the caller's line. Close rebuilds the epoch's Round, so
// the outcome is the one a Round gives.
type Book struct {
	scope string
	text  string
}

// NewBook starts an empty book for one game.
func NewBook(scope string) Book { return Book{scope: scope} }

type line struct {
	epoch, player int
	hash          string
	revealed      bool
	orders, salt  string
}

func (l line) String() string {
	s := strconv.Itoa(l.epoch) + " " + strconv.Itoa(l.player) + " " + l.hash
	if l.revealed {
		s += " " + strconv.Itoa(len(l.orders)) + ":" + l.orders + strconv.Itoa(len(l.salt)) + ":" + l.salt
	}
	return s + "\n"
}

func parse(text string) line {
	f := strings.SplitN(text, " ", 4)
	l := line{hash: f[2]}
	l.epoch, _ = strconv.Atoi(f[0])
	l.player, _ = strconv.Atoi(f[1])
	if len(f) == 4 {
		l.revealed = true
		l.orders, f[3] = sized(f[3])
		l.salt, _ = sized(f[3])
	}
	return l
}

// sized splits "n:" and the n bytes after it from the front of s.
func sized(s string) (string, string) {
	i := strings.Index(s, ":")
	n, _ := strconv.Atoi(s[:i])
	return s[i+1 : i+1+n], s[i+1+n:]
}

// locate returns where a player's line for an epoch starts and ends (after its
// line break), or -1.
func (b *Book) locate(epoch, player int) (int, int) {
	i := strings.Index("\n"+b.text, "\n"+strconv.Itoa(epoch)+" "+strconv.Itoa(player)+" ")
	if i < 0 {
		return -1, -1
	}
	return i, i + strings.Index(b.text[i:], "\n") + 1
}

// put writes l in place of the text from i to j, or at the end.
func (b *Book) put(i, j int, l line) {
	if i < 0 {
		i, j = len(b.text), len(b.text)
	}
	b.text = b.text[:i] + l.String() + b.text[j:]
}

// Commit records a player's commitment for an epoch, as Round.Commit does.
func (b *Book) Commit(epoch, player int, hash string) error {
	if err := NewRound(b.scope, epoch).Commit(player, hash); err != nil {
		return err
	}
	i, j := b.locate(epoch, player)
	if i >= 0 && parse(b.text[i:j-1]).revealed {
		return errors.New("commit: these orders are already revealed")
	}
	b.put(i, j, line{epoch: epoch, player: player, hash: hash})
	return nil
}

// Reveal opens a player's commitment for an epoch, as Round.Reveal does.
// Orders and salt cannot hold line breaks.
func (b *Book) Reveal(epoch, player int, orders, salt string) error {
	i, j := b.locate(epoch, player)
	if i < 0 {
		return errors.New("commit: nothing to reveal for epoch " + strconv.Itoa(epoch))
	}
	l := parse(b.text[i : j-1])
	if l.revealed {
		return errors.New("commit: these orders are already revealed")
	}
	if strings.Contains(orders+salt, "\n") {
		return errors.New("commit: orders and salt cannot hold line breaks")
	}
	r := NewRound(b.scope, epoch)
	r.Commit(player, l.hash)
	if err := r.Reveal(player, orders, salt); err != nil {
		return err
	}
	l.revealed, l.orders, l.salt = true, orders, salt
	b.put(i, j, l)
	return nil
}

// Drop forgets every commitment of a player, as Round.Drop does.
func (b *Book) Drop(player int) {
	b.keep(func(l line) bool { return l.player != player })
}

// Close removes an epoch's commitments and returns their outcome, as
// Round.Outcome gives it.
func (b *Book) Close(epoch int, extra []byte) Outcome {
	r := NewRound(b.scope, epoch)
	for _, l := range b.keep(func(l line) bool { return l.epoch != epoch }) {
		r.Commit(l.player, l.hash)
		if l.revealed {
			r.Reveal(l.player, l.orders, l.salt)
		}
	}
	return r.Outcome(extra)
}

// keep keeps the lines that pass and returns the others.
func (b *Book) keep(pass func(line) bool) []line {
	kept, gone := "", []line(nil)
	for _, text := range strings.SplitAfter(b.text, "\n") {
		if text == "" {
			continue
		}
		if l := parse(text[:len(text)-1]); pass(l) {
			kept += text
		} else {
			gone = append(gone, l)
		}
	}
	b.text = kept
	return gone
}
