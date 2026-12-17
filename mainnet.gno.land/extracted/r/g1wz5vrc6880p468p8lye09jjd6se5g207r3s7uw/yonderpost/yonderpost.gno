// Package yonderpost is Yonder Post: send a postcard from any star to a
// friend's wallet.
//
// It is a separate realm built on Yonder, to show that Yonder's universe is
// shared. It imports the cosmos package to see exactly the same stars and
// planets, and asks the Yonder realm who discovered each one. It copies
// nothing: the star on a postcard is the star on Yonder, by construction.
//
// Postcards carry one of a few set messages rather than free text, so there
// is nothing to spam or moderate.
package yonderpost

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	"gno.land/p/nt/avl/v0"
)

const (
	postURL   = "/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonderpost"
	yonderURL = "/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder"
)

// Postcard is one card sent from a star.
type Postcard struct {
	ID       int64
	From, To address
	X, Y     int64
	Star     string
	Message  int
	Height   int64
}

// messages are the words a postcard can carry, two short lines each.
var messages = [6][2]string{
	{"Wish you were here.", "The view is unreal."},
	{"Thinking of you,", "light-years from home."},
	{"The sun here is nothing", "like ours. Come and see."},
	{"Greetings from the far", "edge of the map."},
	{"Found this one first.", "Your turn to explore!"},
	{"Wish I could send you", "the sunsets here."},
}

const recentMax = 8

var (
	// Trees rather than slices: a slice is saved whole each time it grows,
	// so every card would cost more than the last. Keys hold zero-padded
	// numbers so they sort in order.
	cards      = avl.NewTree() // "0000000012" -> card #12
	total      int64           // cards sent so far
	inbox      = avl.NewTree() // "address/0000000012" -> card #12, sent to address
	mailCounts = avl.NewTree() // address -> how many cards it has received
	lastSent   = avl.NewTree() // address -> block of their latest card
	recent     []*Postcard     // newest last
)

// Send posts a postcard from the star at (x, y) to the wallet `to` and
// returns the card's number. message picks the words on the card, from 0 to
// 5 (the write page shows them all). It must be called from a wallet, and
// each sender can post one card per block.
func Send(cur realm, to address, x, y int64, message int) int64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("postcards are sent by people: call Send from your wallet")
	}
	if !to.IsValid() {
		panic("that is not a wallet address: it should start with g1")
	}
	if message < 0 || message >= len(messages) {
		panic("pick a message from 0 to " + strconv.Itoa(len(messages)-1))
	}
	s, ok := cosmos.SystemAt(x, y)
	if !ok {
		panic("there is no star at (" + itoa(x) + ", " + itoa(y) + ") to send a postcard from")
	}
	from := prev.Address()
	height := runtime.ChainHeight()
	if v := lastSent.Get(from.String()); v != nil && v.(int64) == height {
		panic("one postcard per block: wait a few seconds and try again")
	}
	lastSent.Set(from.String(), height)

	total++
	c := &Postcard{ID: total, From: from, To: to, X: x, Y: y, Star: s.Name, Message: message, Height: height}
	cards.Set(pad(total), c)
	inbox.Set(to.String()+"/"+pad(total), c)
	mailCounts.Set(to.String(), mailCount(to.String())+1)
	recent = append(recent, c)
	if len(recent) > recentMax {
		recent = recent[len(recent)-recentMax:]
	}
	chain.Emit("Postcard", "id", itoa(c.ID), "from", from.String(), "to", to.String(), "star", s.Name)
	return c.ID
}

// Count is how many postcards have been sent.
func Count() int { return int(total) }

// cardByID returns card number id, or nil.
func cardByID(id int64) *Postcard {
	if v := cards.Get(pad(id)); v != nil {
		return v.(*Postcard)
	}
	return nil
}

// mailOf returns up to limit cards sent to a, newest first. "/" sorts just
// before "0", so a's cards are exactly the keys from "a/" up to "a0".
func mailOf(a string, limit int) []*Postcard {
	var box []*Postcard
	inbox.ReverseIterate(a+"/", a+"0", func(_ string, v any) bool {
		box = append(box, v.(*Postcard))
		return len(box) >= limit
	})
	return box
}

// mailCount is how many cards a has received.
func mailCount(a string) int64 {
	if v := mailCounts.Get(a); v != nil {
		return v.(int64)
	}
	return 0
}

// pad zero-pads a card number to ten digits, so keys sort in number order.
func pad(id int64) string {
	s := itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }

// shortAddr shows the start and end of an address: g1wz5v…s7uw.
func shortAddr(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
