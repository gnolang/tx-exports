// Package guestbook is the starter realm for Mugam builders: a guestbook
// anyone can sign, optionally with a GNOT tip that only the owner can
// withdraw. GNOT that reaches the realm any other way, such as a plain
// transfer, is not a tip; the owner can sweep it out without touching tips.
//
// It shows the patterns a realm that holds money needs at gno v1.8.1: the
// caller is read from cur.Previous(), a tip counts only when this realm
// received it, every change emits an event, entries live in an avl.Tree read
// in bounded pages, Render escapes user text, and MugamHints describes the
// functions for clients that build forms.
//
// Status: v1, unaudited.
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
// control characters (newlines count as control characters) and no
// bidirectional control characters.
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
		if isBidiControl(r) {
			panic("guestbook: message contains a bidirectional control character, which can reorder how text displays")
		}
	}
}

// isBidiControl reports whether r has the Unicode Bidi_Control property, which
// names exactly the invisible marks that reorder the text around them: U+061C,
// U+200E, U+200F, U+202A to U+202E and U+2066 to U+2069. It leaves
// right-to-left letters and the zero-width joiner that emoji need alone.
//
// The table lookup cost about 22,000 gas per character, 6.2 million on a
// 280-character Tamil message, so only U+061C and U+200E to U+2069, where all
// twelve members lie, reach it. The table still decides inside that window,
// and TestBidiFastPathMatchesTable checks the answer equals the table's for
// every rune up to U+FFFF.
func isBidiControl(r rune) bool {
	if r != 0x061C && (r < 0x200E || r > 0x2069) {
		return false
	}
	return unicode.Is(unicode.Bidi_Control, r)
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
	requireOwnerCall(caller.IsUserCall(), caller.Address(), "Withdraw", "withdraw")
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

// Sweep pays the owner every ugnot this realm holds beyond the tips not yet
// withdrawn, and returns the amount in ugnot. Such coins arrived without a
// Sign call, for example by a plain bank send, so no entry records them and
// Withdraw never pays them.
//
// Only the owner can call it, and only directly from their own account, by
// the same rule as Withdraw. It pays exactly the realm's ugnot balance minus
// TotalTips and never changes TotalTips, so it cannot touch tips. Other coins
// are left where they are. Panics if the realm holds no ugnot beyond
// TotalTips.
//
// Emits Swept with amount (in ugnot) and recipient.
func Sweep(cur realm) int64 {
	caller := cur.Previous()
	requireOwnerCall(caller.IsUserCall(), caller.Address(), "Sweep", "sweep")
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	// The balance is never below the tips while every tip is coins this realm
	// received. If it ever were, the difference is negative and Sweep pays
	// nothing rather than reach into the tips.
	amount := bank.GetCoin(cur.Address(), "ugnot") - unwithdrawn
	if amount <= 0 {
		panic("guestbook: nothing to sweep")
	}

	bank.SendCoins(cur.Address(), owner, chain.Coins{{"ugnot", amount}})

	chain.Emit("Swept",
		"amount", strconv.FormatInt(amount, 10),
		"recipient", owner.String(),
	)
	return amount
}

// requireOwnerCall is the one owner check, shared by Withdraw and Sweep. Its
// callers pass what cur.Previous() reports, never the transaction's origin,
// so a realm the owner calls cannot act in the owner's name. name is the
// function and verb what it does, for the panic message.
func requireOwnerCall(directUserCall bool, caller address, name, verb string) {
	if !directUserCall {
		panic("guestbook: " + name + " must be called directly from the owner's account, not through a realm")
	}
	if caller != owner {
		panic("guestbook: only the owner can " + verb)
	}
}

// Count returns the number of entries signed so far.
func Count() int {
	return entries.Size()
}

// TotalTips returns the ugnot tipped and not yet withdrawn. After every call
// the realm's ugnot balance is at least this much. It can be more, because
// anyone can send the realm coins outside Sign, and Sweep pays those out.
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

// Owner returns the address Withdraw and Sweep pay. It is fixed in the source.
func Owner() address {
	return owner
}
