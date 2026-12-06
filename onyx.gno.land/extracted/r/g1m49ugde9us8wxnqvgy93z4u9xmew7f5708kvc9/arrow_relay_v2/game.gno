// Package arrow_relay_v2 verifies Arrow Relay puzzles and tap histories. It does not collect funds.
package arrow_relay_v2

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

type board struct {
	n     int
	paths [][]int
	cells []int
}
type snapshot struct {
	active  []bool
	left    int
	strikes int
}
type record struct {
	Kind      string
	BoardWire string
	Prefix    string
	Finished  string
}

var links = map[string]record{}

func number(s string, max int) int {
	if len(s) == 0 || len(s) > 3 {
		panic("invalid number")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			panic("invalid number")
		}
	}
	v, e := strconv.Atoi(s)
	if e != nil || v > max || strconv.Itoa(v) != s {
		panic("invalid number")
	}
	return v
}
func positiveDifference(a, b int) int {
	if a > b {
		return a - b
	}
	return b - a
}
func readBoard(w string) board {
	if len(w) > 700 {
		panic("board too long")
	}
	a := strings.Split(w, ";")
	if len(a) < 2 || len(a) > 33 {
		panic("invalid ribbon count")
	}
	n := number(a[0], 12)
	if n < 4 {
		panic("board too small")
	}
	b := board{n: n, cells: make([]int, n*n)}
	for i := range b.cells {
		b.cells[i] = -1
	}
	for i, raw := range a[1:] {
		p := strings.Split(raw, ",")
		if len(p) < 2 || len(p) > 25 {
			panic("invalid ribbon length")
		}
		path := make([]int, 0, len(p))
		for j, part := range p {
			v := number(part, n*n-1)
			if b.cells[v] != -1 {
				panic("overlapping ribbons")
			}
			if j > 0 {
				q := path[j-1]
				if positiveDifference(v%n, q%n)+positiveDifference(v/n, q/n) != 1 {
					panic("disconnected ribbon")
				}
			}
			b.cells[v] = i
			path = append(path, v)
		}
		b.paths = append(b.paths, path)
	}
	return b
}
func direction(p []int, n int) (int, int) {
	h := p[len(p)-1]
	prev := p[len(p)-2]
	return h%n - prev%n, h/n - prev/n
}
func escape(b board, active []bool, i int) bool {
	p := b.paths[i]
	h := p[len(p)-1]
	dx, dy := direction(p, b.n)
	for x, y := h%b.n+dx, h/b.n+dy; x >= 0 && y >= 0 && x < b.n && y < b.n; x, y = x+dx, y+dy {
		j := b.cells[y*b.n+x]
		if j >= 0 && active[j] {
			return false
		}
	}
	return true
}
func initialize(b board) snapshot {
	s := snapshot{active: make([]bool, len(b.paths)), left: len(b.paths)}
	for i := range s.active {
		s.active[i] = true
	}
	return s
}
func solvable(b board) bool {
	s := initialize(b)
	for s.left > 0 {
		next := -1
		for i, on := range s.active {
			if on && escape(b, s.active, i) {
				next = i
				break
			}
		}
		if next < 0 {
			return false
		}
		s.active[next] = false
		s.left--
	}
	return true
}
func taps(raw string, count int) []int {
	if raw == "" {
		return nil
	}
	if len(raw) > 110 {
		panic("taps too long")
	}
	parts := strings.Split(raw, ",")
	if len(parts) > count+4 {
		panic("too many taps")
	}
	out := make([]int, 0, len(parts))
	for _, s := range parts {
		out = append(out, number(s, count-1))
	}
	return out
}
func replayChecked(b board, a []int) (snapshot, bool) {
	s := initialize(b)
	if len(a) > len(b.paths)+4 {
		return s, false
	}
	for _, i := range a {
		if s.left == 0 || s.strikes == 4 || i < 0 || i >= len(s.active) || !s.active[i] {
			return s, false
		}
		if escape(b, s.active, i) {
			s.active[i] = false
			s.left--
		} else {
			s.strikes++
		}
	}
	if s.strikes == 4 {
		return s, false
	}
	return s, true
}
func replay(b board, a []int) snapshot {
	s, ok := replayChecked(b, a)
	if !ok {
		panic("tap is not part of an active run")
	}
	return s
}
func eligibleTrap(before, after board, order []int) bool {
	s := replay(before, order)
	if s.left != 0 || s.strikes != 0 || before.n != after.n || len(before.paths) != len(after.paths) {
		return false
	}
	changes := 0
	for i, old := range before.paths {
		revised := after.paths[i]
		if len(revised) != len(old) && len(revised) != len(old)+1 {
			return false
		}
		for j, v := range old {
			if revised[j] != v {
				return false
			}
		}
		if len(revised) > len(old) {
			x, y := direction(old, before.n)
			u, v := direction(revised, after.n)
			if x*u+y*v != 0 {
				return false
			}
			changes++
		}
	}
	if changes != 1 || !solvable(after) {
		return false
	}
	active := initialize(after).active
	for _, i := range order {
		if !escape(after, active, i) {
			return true
		}
		active[i] = false
	}
	return false
}
func key(kind, wire, history string) string {
	hash := sha256.Sum256([]byte(kind + "|" + wire + "|" + history))
	return hex.EncodeToString(hash[:])
}

// PublishRun records a still-active handoff; it derives strikes from taps.
func PublishRun(cur realm, wire string, history string) string {
	b := readBoard(wire)
	s := replay(b, taps(history, len(b.paths)))
	if !solvable(b) || s.left == 0 || s.strikes == 4 {
		panic("only an active, solvable run can be shared")
	}
	id := key("run", wire, history)
	if _, ok := links[id]; !ok {
		links[id] = record{Kind: "run", BoardWire: wire, Prefix: history}
	}
	return id
}

// PublishTrap verifies that exactly one tip bends, a former clean route fails,
// and at least one clean route still clears every ribbon.
func PublishTrap(cur realm, oldWire string, oldOrder string, newWire string) string {
	before, after := readBoard(oldWire), readBoard(newWire)
	if !eligibleTrap(before, after, taps(oldOrder, len(before.paths))) {
		panic("invalid trap")
	}
	id := key("trap", newWire, "")
	if _, ok := links[id]; !ok {
		links[id] = record{Kind: "trap", BoardWire: newWire}
	}
	return id
}

// Finish records the first valid clear from the exact stored handoff state.
func Finish(cur realm, id string, added string) bool {
	rec, ok := links[id]
	if !ok {
		panic("unknown handoff")
	}
	if rec.Finished != "" {
		panic("handoff already finished")
	}
	if added == "" {
		panic("finish needs at least one tap")
	}
	b := readBoard(rec.BoardWire)
	all := append(taps(rec.Prefix, len(b.paths)), taps(added, len(b.paths))...)
	s := replay(b, all)
	if s.left != 0 || s.strikes >= 4 {
		panic("not a valid finish")
	}
	rec.Finished = added
	links[id] = rec
	return true
}

// Render shows verified states without a wallet. Wallet-free viewing is not
// the same as a guest browser link being an on-chain record.
func Render(path string) string {
	if path == "" {
		return "# Arrow Relay\n\nA record of verified ribbon traps, handoffs and finishes.\n\nSupply a handoff ID in the page path to view its proof."
	}
	rec, ok := links[path]
	if !ok {
		return "# No proof found"
	}
	b := readBoard(rec.BoardWire)
	s := replay(b, taps(rec.Prefix, len(b.paths)))
	text := "# Verified " + rec.Kind + "\n\nRibbons at handoff: " + strconv.Itoa(s.left) + "  •  Strikes used: " + strconv.Itoa(s.strikes) + " / 4\n\nBoard: `" + rec.BoardWire + "`\n\nStarting taps: `" + rec.Prefix + "`"
	if rec.Finished != "" {
		return text + "\n\n**Finish verified.** Additional taps: `" + rec.Finished + "`"
	}
	return text + "\n\nNot yet finished."
}
