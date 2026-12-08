// Package guestbook is the starter realm for Mugam builders: a guestbook
// anyone can sign, optionally with a GNOT tip that only the owner can
// withdraw.
//
// It shows the patterns a realm that holds money needs at gno v1.8.1: the
// caller is read from cur.Previous(), a tip counts only when this realm
// received it, every change emits an event, entries live in an avl.Tree read
// in bounded pages, Render escapes user text, and MugamHints describes the
// functions for clients that build forms.
//
// Status: v0, unaudited.
package guestbook

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// owner is the mugam-deploy key. It is written in the source rather than
// taken from init, so anyone reading the code knows who Withdraw pays, and
// tests see the same owner the chain does.
const owner address = "g1ruyz9ujtdpjlcdzxyscfnc6jqr04mzv8jzu8da"

// maxMessageRunes is the longest message Sign accepts, in characters.
const maxMessageRunes = 280

type entry struct {
	author  address
	message string
	tip     int64 // ugnot
	height  int64
}

var (
	// entries maps an id's big-endian bytes to *entry, so keys sort by id
	// and a page is one bounded reverse walk.
	entries     avl.Tree
	lastID      seqid.ID
	unwithdrawn int64 // ugnot tipped and not yet withdrawn
)

// Sign records message in the guestbook and returns its id. Ids start at 1
// and grow by one per entry.
//
// message must be valid UTF-8, 1 to 280 characters (runes) long, with no
// control characters; newlines count as control characters.
//
// When the caller is a user account calling directly, the tip is exactly
// the ugnot sent with the call, and sending any other coin panics. When the
// call comes through another realm, that realm is the author and no tip is
// recorded; such a call panics if the transaction carries coins, because
// those coins went to the first realm called, not to this one.
//
// Emits Signed with id, author and tip (in ugnot).
func Sign(cur realm, message string) int {
	checkMessage(message)
	caller := cur.Previous()
	tip := tipReceived(caller.IsUserCall())
	if tip > math.MaxInt64-unwithdrawn {
		panic("guestbook: tips would overflow")
	}

	id := lastID.Next()
	entries.Set(id.Binary(), &entry{
		author:  caller.Address(),
		message: message,
		tip:     tip,
		height:  runtime.ChainHeight(),
	})
	unwithdrawn += tip

	chain.Emit("Signed",
		"id", strconv.Itoa(int(id)),
		"author", caller.Address().String(),
		"tip", strconv.FormatInt(tip, 10),
	)
	return int(id)
}

func checkMessage(message string) {
	if message == "" {
		panic("guestbook: message is empty")
	}
	// Four bytes is the longest UTF-8 rune, so this bounds the work below.
	if len(message) > maxMessageRunes*utf8.UTFMax {
		panic("guestbook: message is longer than 280 characters")
	}
	if !utf8.ValidString(message) {
		panic("guestbook: message is not valid UTF-8")
	}
	if utf8.RuneCountInString(message) > maxMessageRunes {
		panic("guestbook: message is longer than 280 characters")
	}
	for _, r := range message {
		if unicode.IsControl(r) {
			panic("guestbook: message contains a control character (newlines included)")
		}
	}
}

// tipReceived returns the ugnot this realm received with the current call.
// The direct-user-call check and the OriginSend read only work as a pair:
// OriginSend describes the transaction, and only in a direct user call were
// those coins credited to this realm before Sign ran.
func tipReceived(directUserCall bool) int64 {
	sent := unsafe.OriginSend()
	if !directUserCall {
		if !sent.IsZero() {
			panic("guestbook: a call through another realm cannot carry coins")
		}
		return 0
	}
	for _, c := range sent {
		if c.Denom != "ugnot" {
			panic("guestbook: only ugnot can be sent with Sign")
		}
	}
	return sent.AmountOf("ugnot")
}

// Withdraw pays every tip not yet withdrawn to the owner and returns the
// amount in ugnot.
//
// Only the owner can call it, and only directly from their own account. The
// caller is judged by cur.Previous(), never by the transaction's origin, so
// a realm the owner calls cannot withdraw in the owner's name. Panics if
// there is nothing to withdraw.
//
// Emits Withdrawn with amount (in ugnot) and recipient.
func Withdraw(cur realm) int64 {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("guestbook: Withdraw must be called directly from the owner's account, not through a realm")
	}
	if caller.Address() != owner {
		panic("guestbook: only the owner can withdraw")
	}
	amount := unwithdrawn
	if amount == 0 {
		panic("guestbook: nothing to withdraw")
	}

	unwithdrawn = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), owner, chain.Coins{{"ugnot", amount}})

	chain.Emit("Withdrawn",
		"amount", strconv.FormatInt(amount, 10),
		"recipient", owner.String(),
	)
	return amount
}

// Count returns the number of entries signed so far.
func Count() int {
	return entries.Size()
}

// TotalTips returns the ugnot tipped and not yet withdrawn.
func TotalTips() int64 {
	return unwithdrawn
}

// Entry returns entry id: its author, its message, its tip in ugnot and the
// block height it was signed at. It panics if no entry has that id.
func Entry(id int) (author address, message string, tip int64, height int64) {
	// A zero or negative id converts to a key no entry has, so it panics below.
	v := entries.Get(seqid.ID(id).Binary())
	if v == nil {
		panic("guestbook: no entry " + strconv.Itoa(id))
	}
	e := v.(*entry)
	return e.author, e.message, e.tip, e.height
}

// Owner returns the address Withdraw pays. It is fixed in the source.
func Owner() address {
	return owner
}
