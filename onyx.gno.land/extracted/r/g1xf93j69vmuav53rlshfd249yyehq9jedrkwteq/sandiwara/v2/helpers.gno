package sandiwara

import (
	"chain/runtime"
)

// copyBytes returns an independent copy of b. Every byte slice that enters
// realm state goes through here, so a caller cannot mutate stored state by
// keeping a reference to the slice they passed in.
func copyBytes(b []byte) []byte {
	if b == nil {
		return nil
	}
	out := make([]byte, len(b))
	copy(out, b)
	return out
}

// bytesEqual reports whether a and b hold the same bytes.
func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// shortAddr renders an address as its first 10 characters, which is enough to
// tell seats apart on the board without printing 40 characters per seat.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 10 {
		return s
	}
	return s[:10]
}

// shortHex renders a hash as its first 8 bytes in hex.
func shortHex(b []byte) string {
	const hexdigits = "0123456789abcdef"
	if len(b) > 8 {
		b = b[:8]
	}
	out := make([]byte, 0, len(b)*2)
	for _, c := range b {
		out = append(out, hexdigits[c>>4], hexdigits[c&0x0f])
	}
	return string(out)
}

// fullHex renders a hash as lowercase hex.
func fullHex(b []byte) string {
	const hexdigits = "0123456789abcdef"
	out := make([]byte, 0, len(b)*2)
	for _, c := range b {
		out = append(out, hexdigits[c>>4], hexdigits[c&0x0f])
	}
	return string(out)
}

// chainHeight is the current block height.
//
// It is deliberately not used by the card table: a height in the picture would
// make the output change every block, which would break the filetest's golden
// output and tell a player nothing. It stays exported here because the render
// test asserts the SVG does not contain it, and because the phase machine reads
// it through setPhase.
func chainHeight() int64 {
	return runtime.ChainHeight()
}

// seatsFilled returns how many seats are taken.
func seatsFilled(g *Game) int {
	return len(g.Seats)
}

// envelopesOpened returns how many role envelopes the dealer has opened so far.
//
// It counts recorded claims, not verified ones: during REVEAL each RevealRole
// call fills one slot, and the realm only knows whether the whole map holds
// together at the end. The UI reports the count it can actually see.
func envelopesOpened(g *Game) int {
	n := 0
	for i := range g.Revealed {
		if len(g.Revealed[i].Leaf) != 0 {
			n++
		}
	}
	return n
}

// gameCount returns the number of games ever opened.
func gameCount() int {
	return len(games)
}
