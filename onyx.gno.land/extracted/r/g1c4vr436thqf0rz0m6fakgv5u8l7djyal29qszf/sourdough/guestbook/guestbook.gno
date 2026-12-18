// Package guestbook is a public guestbook. Anyone can sign it, and only the
// author of a message can remove it.
package guestbook

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxMessage = 280 // characters
	Cooldown   = 5   // blocks between two messages from one address
)

type entry struct {
	id      int
	author  address
	message string
	height  int64
}

var (
	entries  avl.Tree // padded id -> *entry
	lastSign avl.Tree // address -> height of the latest message
	nextID   = 1
	self     string // path of this realm, so links keep working in copies
)

func init(cur realm) {
	self = cur.PkgPath()
}

// Sign adds a message and returns its id.
func Sign(cur realm, message string) int {
	text, err := crumb.Clean(message, MaxMessage)
	if err != nil {
		panic(err.Error())
	}
	author := cur.Previous().Address()
	height := runtime.ChainHeight()
	if last := lastSign.Get(author.String()); last != nil {
		if wait := last.(int64) + Cooldown - height; wait > 0 {
			panic("please wait " + strconv.FormatInt(wait, 10) + " more blocks before signing again")
		}
	}

	id := nextID
	nextID++
	entries.Set(key(id), &entry{id: id, author: author, message: text, height: height})
	lastSign.Set(author.String(), height)
	chain.Emit("Signed", "id", strconv.Itoa(id), "author", author.String())
	return id
}

// Remove deletes a message. Only its author can do this.
func Remove(cur realm, id int) {
	value := entries.Get(key(id))
	if value == nil {
		panic("message not found")
	}
	author := cur.Previous().Address()
	if value.(*entry).author != author {
		panic("only the author can remove this message")
	}
	entries.Remove(key(id))
	chain.Emit("Removed", "id", strconv.Itoa(id), "author", author.String())
}

// Count returns how many messages are in the book.
func Count() int {
	return entries.Size()
}

// key pads the id so that the tree sorts by number.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
