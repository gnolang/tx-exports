// Package btcwall is a message wall that takes payment in bitcoin.
//
// It is the smallest useful example of a realm accepting bitcoin with btcspv
// and btcrelay. Anyone posts a short message and an amount of sats; the realm
// asks them to pay exactly that amount to the wall's Bitcoin address within a
// few blocks. Once the payment is in a block the relay has verified, anyone
// submits the transaction and its Merkle proof, and the message is published.
// No bridge, no wrapped token, no oracle: the realm checks Bitcoin itself.
//
// Each pending post holds its amount alone, so one payment can only ever
// publish one post.
package btcwall

import (
	"chain/runtime/unsafe"
	"encoding/hex"
	"errors"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

const (
	// PayTo receives every payment. Set at deploy time; a deployment on
	// another network or for another owner changes this line.
	PayTo = "bc1quqdpftkvcztnudnr0de44phe556a6uwv59xfq9"

	MinSats       = 1_000                 // smallest payment a post can ask for
	MaxSats       = 2_100_000_000_000_000 // all bitcoin: a sanity bound only
	MaxPostSats   = 10_000                // most a post may ask for in real bitcoin (maxPost)
	PayWindow     = 12                    // blocks of work after posting in which the payment must be mined (~2 h; window.gno)
	ClaimGrace    = 36                    // blocks of work after the window during which a mined payment can still be submitted
	Confirmations = 1                     // a message wall needs no more; counted by work on testnet4
	MaxMessage    = 280                   // characters
	MaxPending    = 200                   // posts waiting for payment at any one time
)

var (
	ErrMessage     = errors.New("btcwall: message must be 1 to 280 characters")
	ErrAmount      = errors.New("btcwall: amount must be at least 1,000 sats, and at most 10,000 in real bitcoin")
	ErrRelayStale  = errors.New("btcwall: the Bitcoin relay is behind; try again once it has caught up")
	ErrAmountTaken = errors.New("btcwall: another post is waiting for that exact amount; pick another")
	ErrFull        = errors.New("btcwall: too many posts are waiting for payment; try again later")
	ErrNoPost      = errors.New("btcwall: no such post")
	ErrNotPending  = errors.New("btcwall: post is not waiting for payment")
	ErrWindow      = errors.New("btcwall: payment is outside the post's window")
	ErrTxUsed      = errors.New("btcwall: transaction already published a post")
	ErrAmountPaid  = errors.New("btcwall: transaction does not pay the exact amount to the wall")
	ErrConfirmed   = errors.New("btcwall: payment is not confirmed by the relay yet")
	ErrNoCoins     = errors.New("btcwall: this call takes no coins")
	ErrClosed      = errors.New("btcwall: the wall has no valid Bitcoin address for this network")
)

// Note is one message. It is "pending" until its payment is proven, then "paid".
type Note struct {
	ID       uint64
	Author   address
	Message  string
	Sats     uint64
	After    uint64 // relay tip when posted: the payment must be in a later block
	Window    uint64 // blocks of work after After in which the payment must be mined (PayWindow, plus the relay's lag)
	afterHash string // that block's hash, where the payment window starts (window.gno)
	PaidTx   string
	Height   uint64 // block of the payment
}

var (
	posts     = avl.NewTree() // id -> *Note
	pending   = avl.NewTree() // sats -> id, for posts still waiting
	usedTxs   = avl.NewTree() // txid -> id
	count     uint64
	paidCount uint64
	payTo     = PayTo
	payScript string
)

func init() {
	// An address for the wrong network leaves the wall closed (Post refuses) instead of
	// failing the deployment; ConfigJSON reports "open":false.
	_ = setPayTo(PayTo)
}

// setPayTo checks the address against the relay's network. Tests call it with a mainnet address.
func setPayTo(addr string) error {
	params := btcspv.Mainnet()
	if btcrelay.Network() == btcspv.Testnet4().Name {
		params = btcspv.Testnet4()
	}
	script, err := btcspv.AddressScript(addr, params)
	if err != nil {
		return err
	}
	payTo, payScript = addr, string(script)
	return nil
}

// Post asks to publish message for sats. It returns the post's id; pay exactly
// sats to PayTo in one transaction mined within the post's window, about PayWindow blocks of work.
func Post(cur realm, message string, sats uint64) uint64 {
	if len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
	if payScript == "" {
		panic(ErrClosed)
	}
	message = clean(message)
	if n := utf8.RuneCountInString(message); n == 0 || n > MaxMessage {
		panic(ErrMessage)
	}
	if sats < MinSats || sats > maxPost() {
		panic(ErrAmount)
	}
	window, ok := windowFor(PayWindow)
	if !ok {
		panic(ErrRelayStale)
	}
	tip, tipHash := btcrelay.Tip()
	if v := pending.Get(amountKey(sats)); v != nil {
		if p := mustPost(v.(uint64)); statusOf(p) != "expired" {
			panic(ErrAmountTaken)
		}
		// That post's window and grace are over: free the amount for this one.
		pending.Remove(amountKey(sats))
	}
	if pending.Size() >= MaxPending {
		panic(ErrFull)
	}
	count++
	posts.Set(idKey(count), &Note{
		ID: count, Author: cur.Previous().Address(), Message: message, Sats: sats,
		After: tip, Window: window, afterHash: tipHash,
	})
	pending.Set(amountKey(sats), count)
	return count
}

// Confirm publishes post id, given its payment: the raw transaction, its block
// height and its Merkle proof in mempool.space's format. Anyone may call it.
func Confirm(_ realm, id uint64, rawTxHex string, height uint64, proofHex string, index uint32) {
	if len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
	p := mustPost(id)
	if p.PaidTx != "" {
		panic(ErrNotPending)
	}
	if height <= p.After || statusOf(p) == "expired" {
		panic(ErrWindow)
	}
	raw, err := hex.DecodeString(rawTxHex)
	if err != nil {
		panic(err)
	}
	tx, err := btcspv.ParseTx(raw)
	if err != nil {
		panic(err)
	}
	if usedTxs.Has(string(tx.TxID[:])) {
		panic(ErrTxUsed)
	}
	if tx.PaidTo([]byte(payScript)) != p.Sats {
		panic(ErrAmountPaid)
	}
	if ok, late := checkPaid(tx.TxID.Hex(), height, proofHex, index, p.After, p.afterHash, p.Window, Confirmations); !ok {
		if late {
			panic(ErrWindow)
		}
		panic(ErrConfirmed)
	}
	usedTxs.Set(string(tx.TxID[:]), id)
	p.PaidTx = tx.TxID.Hex()
	p.Height = height
	paidCount++
	if v := pending.Get(amountKey(p.Sats)); v != nil && v.(uint64) == id {
		pending.Remove(amountKey(p.Sats))
	}
}

// maxPost is the most a post may ask for: real bitcoin is capped, because one forged block could pay
// every waiting post at once. Test coins need no cap.
func maxPost() uint64 {
	if realBitcoin() {
		return MaxPostSats
	}
	return MaxSats
}

func realBitcoin() bool { return btcrelay.Network() == btcspv.Mainnet().Name }

// Address is where payments go.
func Address() string { return payTo }

// Stats returns how many posts were made and how many were paid.
func Stats() (posts, paid uint64) { return count, paidCount }

// Recent returns up to max paid notes, newest first.
func Recent(max int) []Note {
	out := []Note{}
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		if p := v.(*Note); p.PaidTx != "" {
			out = append(out, *p)
		}
		return len(out) >= max
	})
	return out
}

// PostsJSON returns up to max posts, newest first. status is "paid",
// "pending" (still waiting, window or grace not over) or "" for all.
func PostsJSON(status string, max int) string {
	if max <= 0 || max > 100 {
		max = 100
	}
	parts := []string{}
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Note)
		s := statusOf(p)
		if status == "" || s == status {
			parts = append(parts, postJSON(p, s))
		}
		return len(parts) >= max
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// ConfigJSON describes the wall's rules for clients.
func ConfigJSON() string {
	tip, _ := btcrelay.Tip()
	open := "false"
	if payScript != "" {
		open = "true"
	}
	return `{"network":"` + btcrelay.Network() + `","address":"` + payTo + `","open":` + open + `,"relay_tip":` + u64(tip) +
		`,"min_sats":` + u64(MinSats) + `,"max_sats":` + u64(maxPost()) + `,"pay_window":` + u64(PayWindow) +
		`,"claim_grace":` + u64(ClaimGrace) + `,"confirmations":` + u64(Confirmations) +
		`,"max_message":` + u64(MaxMessage) + `,"posts":` + u64(count) + `,"paid":` + u64(paidCount) + `}`
}

func statusOf(p *Note) string {
	switch {
	case p.PaidTx != "":
		return "paid"
	case used(p.After, p.afterHash) > p.Window+ClaimGrace:
		return "expired"
	default:
		return "pending"
	}
}

// deadline estimates the last block the payment may be in: the relay tip plus the blocks of work
// left. Minimum-difficulty blocks push it further out as they arrive.
func deadline(p *Note, status string) (estimate, left uint64) {
	if status != "pending" {
		return p.After + p.Window, 0
	}
	tip, _ := btcrelay.Tip()
	left = blocksLeft(p.After, p.afterHash, p.Window)
	return tip + left, left
}

// BlocksLeft returns about how many Bitcoin blocks remain for paying post id (0 once its window
// has passed). They are blocks of work: minimum-difficulty blocks don't count (window.gno).
func BlocksLeft(id uint64) uint64 {
	p := mustPost(id)
	return blocksLeft(p.After, p.afterHash, p.Window)
}

func postJSON(p *Note, status string) string {
	est, left := deadline(p, status)
	return `{"id":` + u64(p.ID) + `,"author":"` + p.Author.String() + `","message":` + jsonString(p.Message) +
		`,"sats":` + u64(p.Sats) + `,"after":` + u64(p.After) + `,"window":` + u64(p.Window) + `,"deadline":` + u64(est) + `,"blocks_left":` + u64(left) +
		`,"status":"` + status + `","paid_tx":"` + p.PaidTx + `","height":` + u64(p.Height) + `}`
}

// clean trims the message and drops control characters, so it stays one line.
func clean(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			b.WriteRune(' ')
		case r < 0x20 || r == 0x7f || r == utf8.RuneError:
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func mustPost(id uint64) *Note {
	v := posts.Get(idKey(id))
	if v == nil {
		panic(ErrNoPost)
	}
	return v.(*Note)
}

func idKey(id uint64) string    { return be(id) }
func amountKey(s uint64) string { return be(s) }
func u64(v uint64) string       { return utoa(v) }

func be(v uint64) string {
	b := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return string(b)
}

func utoa(v uint64) string {
	if v == 0 {
		return "0"
	}
	var b [20]byte
	i := len(b)
	for v > 0 {
		i--
		b[i] = byte('0' + v%10)
		v /= 10
	}
	return string(b[i:])
}
