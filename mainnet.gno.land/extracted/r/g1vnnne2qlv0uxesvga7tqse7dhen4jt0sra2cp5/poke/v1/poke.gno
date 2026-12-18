// Package poke lets anyone poke a friend on Gno.land with a short message.
//
// It knows nothing about Bellcote: it only emits an event. That is the whole
// point. A user who watches Poked where "to" is their address gets the poke
// on Telegram or Discord, through Bellcote, with no import and no integration.
//
//	chain.Emit("Poked", "to", to, "from", caller, "message", message, "count", n)
//
// One poke from the same person to the same friend every CooldownBlocks, so
// it can't be used to flood someone.
package poke

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxMessage     = 100
	CooldownBlocks = 30
)

var (
	total    int
	received = avl.NewTree() // address -> int
	lastPoke = avl.NewTree() // from|to -> int64 block
)

// Poke sends a friend a poke with an optional one-line message.
func Poke(cur realm, to address, message string) {
	caller := cur.Previous().Address()
	message = strings.TrimSpace(message)
	key := caller.String() + "|" + to.String()
	now := runtime.ChainHeight()
	last := int64(-1)
	if v := lastPoke.Get(key); v != nil {
		last = v.(int64)
	}
	if msg := check(caller, to, message, last, now); msg != "" {
		panic("poke: " + msg)
	}
	lastPoke.Set(key, now)

	n := 1
	if v := received.Get(to.String()); v != nil {
		n = v.(int) + 1
	}
	received.Set(to.String(), n)
	total++

	chain.Emit("Poked",
		"to", to.String(),
		"from", caller.String(),
		"message", message,
		"count", strconv.Itoa(n),
	)
}

// check says why a poke is refused, or "" if it may go ahead. last is the
// block of the previous poke between the same two people, or -1.
func check(caller, to address, message string, last, now int64) string {
	if !to.IsValid() {
		return "not a valid address"
	}
	if to == caller {
		return "you can't poke yourself"
	}
	if len(message) > MaxMessage {
		return "message must be at most 100 characters"
	}
	for _, c := range message {
		if c < 0x20 || c == 0x7f {
			return "message must be one line"
		}
	}
	if last >= 0 && now-last < CooldownBlocks {
		return "you just poked them, try again in a minute"
	}
	return ""
}

// Received returns how many pokes an address has had.
func Received(addr address) int {
	if v := received.Get(addr.String()); v != nil {
		return v.(int)
	}
	return 0
}

// Total returns how many pokes have been sent.
func Total() int { return total }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Poke\n\nPoke a friend on Gno.land. They get it on Telegram or Discord through [Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4), and this realm has no Bellcote code at all: it only emits a `Poked` event.\n\n")
	b.WriteString(ufmt.Sprintf("Pokes sent so far: **%d**\n\n", total))
	if path != "" && address(path).IsValid() {
		b.WriteString(ufmt.Sprintf("%s has been poked %d times.\n\n", sanitize.InlineText(path), Received(address(path))))
	}
	b.WriteString("## Try it\n\n1. Link a chat: send /start to [@BellcoteBot](https://t.me/BellcoteBot)\n2. Watch your pokes: [one approval](https://bellcote.vercel.app/sign/?action=watch&pkg=gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/poke/v1&event=Poked&attr=to)\n3. Ask a friend to [poke you](https://bellcote.vercel.app/sign/?action=poke)\n")
	return b.String()
}
