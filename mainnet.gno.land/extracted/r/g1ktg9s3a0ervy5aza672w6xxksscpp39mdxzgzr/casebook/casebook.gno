// Package casebook is a community knowledge base of gno.land failures.
//
// Anyone can register a failure signature (as Hangover prints it, for example
// "panic|gno.land/r/alice/vault|vault: Withdraw: not_owner: …") with an
// explanation and a fix, for a flat fee of AddFee ugnot (0.1 GNOT) sent with
// the call. The fee keeps out spam; voting and reading stay free. Others vote
// for the entries that helped them. The Hangover CLI reads Lookup when its own
// rules cannot explain a failure.
//
// Fees stay in this realm until Owner calls Withdraw.
//
// Refusals use p/…/whyfail, so a failed call to this realm is itself decoded
// exactly by Hangover.
package casebook

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ktg9s3a0ervy5aza672w6xxksscpp39mdxzgzr/whyfail"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxSignature   = 240
	MaxExplanation = 1200
	MaxFix         = 1200

	// AddFee is what Add costs, in ugnot: 100000ugnot is 0.1 GNOT. Send
	// exactly this much with the call (gnokey -send 100000ugnot).
	AddFee int64 = 100000

	// Owner is the only address that may withdraw the collected fees.
	Owner address = "g1ktg9s3a0ervy5aza672w6xxksscpp39mdxzgzr"
)

// Entry is one registered failure.
type Entry struct {
	ID          int
	Signature   string
	Explanation string
	Fix         string
	Author      address
	Votes       int
	voters      *avl.Tree // address -> true
}

var (
	entries = avl.NewTree() // padded id -> *Entry
	bySig   = avl.NewTree() // signature -> []int
	nextID  = 1

	collected int64 // fees received since deployment, in ugnot
)

// Add registers a failure signature with its explanation and fix, and returns
// the new entry's id. It must be called directly from a key (gnokey maketx
// call) with exactly AddFee ugnot attached (-send 100000ugnot).
func Add(cur realm, signature, explanation, fix string) int {
	caller := cur.Previous().Address()
	// The payment check is only sound for a direct user call: a realm or a
	// maketx run script in between could attach -send and keep the coins,
	// and OriginSend would still describe them.
	if !cur.Previous().IsUserCall() {
		whyfail.Abort("Add", "not_user_call", "call Add directly with gnokey maketx call")
	}
	checkFee(unsafe.OriginSend())
	signature = strings.TrimSpace(signature)
	checkText("Add", "signature", signature, MaxSignature)
	checkText("Add", "explanation", explanation, MaxExplanation)
	checkText("Add", "fix", fix, MaxFix)
	if strings.ContainsAny(signature, "\n\t") {
		whyfail.Abort("Add", "bad_signature", "signature must be one line")
	}
	e := &Entry{ID: nextID, Signature: signature, Explanation: explanation, Fix: fix, Author: caller, voters: avl.NewTree()}
	nextID++
	entries.Set(key(e.ID), e)
	var ids []int
	if v := bySig.Get(signature); v != nil {
		ids = v.([]int)
	}
	bySig.Set(signature, append(ids, e.ID))
	collected += AddFee
	return e.ID
}

// Fee returns what Add costs, in ugnot.
func Fee() int64 { return AddFee }

// Collected returns the fees Add has received since deployment, in ugnot.
func Collected() int64 { return collected }

// Withdraw sends every ugnot this realm holds to Owner and returns the
// amount. Only Owner may call it.
func Withdraw(cur realm) int64 {
	caller := cur.Previous().Address()
	if caller != Owner {
		whyfail.Abort("Withdraw", "not_owner", caller.String()+" is not the owner")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	amount := bk.GetCoins(self).AmountOf("ugnot")
	if amount <= 0 {
		whyfail.Abort("Withdraw", "nothing_to_withdraw", "the casebook holds no ugnot")
	}
	bk.SendCoins(self, Owner, chain.Coins{{"ugnot", amount}})
	return amount
}

func checkFee(sent chain.Coins) {
	for _, c := range sent {
		if c.Denom != "ugnot" {
			whyfail.Abort("Add", "bad_fee", "send ugnot only, got "+c.String())
		}
	}
	got := sent.AmountOf("ugnot")
	if got != AddFee {
		whyfail.Abort("Add", "bad_fee", "adding a case costs "+strconv.FormatInt(AddFee, 10)+"ugnot (0.1 GNOT), sent "+strconv.FormatInt(got, 10)+"ugnot; use -send "+strconv.FormatInt(AddFee, 10)+"ugnot")
	}
}

// Edit changes an entry's explanation and fix. Only its author may edit it.
func Edit(cur realm, id int, explanation, fix string) {
	caller := cur.Previous().Address()
	e := mustGet("Edit", id)
	if caller != e.Author {
		whyfail.Abort("Edit", "not_author", "only "+e.Author.String()+" may edit entry #"+strconv.Itoa(id))
	}
	checkText("Edit", "explanation", explanation, MaxExplanation)
	checkText("Edit", "fix", fix, MaxFix)
	e.Explanation = explanation
	e.Fix = fix
}

// Vote records that an entry helped the caller. One vote per address; authors
// cannot vote for their own entries.
func Vote(cur realm, id int) int {
	caller := cur.Previous().Address()
	e := mustGet("Vote", id)
	if caller == e.Author {
		whyfail.Abort("Vote", "own_entry", "authors cannot vote for their own entry")
	}
	if e.voters.Has(caller.String()) {
		whyfail.Abort("Vote", "already_voted", caller.String()+" already voted for entry #"+strconv.Itoa(id))
	}
	e.voters.Set(caller.String(), true)
	e.Votes++
	return e.Votes
}

// Lookup returns the best entry for an exact signature as JSON: the one with
// the most votes, the oldest on a tie. It returns "" when there is none.
func Lookup(signature string) string {
	v := bySig.Get(strings.TrimSpace(signature))
	if v == nil {
		return ""
	}
	var best *Entry
	for _, id := range v.([]int) {
		e := get(id)
		if best == nil || e.Votes > best.Votes {
			best = e
		}
	}
	return best.JSON()
}

// Get returns an entry as JSON, or "" if it does not exist.
func Get(id int) string {
	e := get(id)
	if e == nil {
		return ""
	}
	return e.JSON()
}

// Count returns the number of entries.
func Count() int { return entries.Size() }

// JSON renders the entry for machine readers.
func (e *Entry) JSON() string {
	return `{"id":` + strconv.Itoa(e.ID) +
		`,"signature":` + jsonString(e.Signature) +
		`,"explanation":` + jsonString(e.Explanation) +
		`,"fix":` + jsonString(e.Fix) +
		`,"votes":` + strconv.Itoa(e.Votes) +
		`,"author":` + jsonString(e.Author.String()) + `}`
}

// Render shows the casebook on gnoweb: "" lists entries, "<id>" shows one.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || get(id) == nil {
			return "# Not found\n\nNo casebook entry " + escape(path) + ".\n\n[Back to the casebook](./casebook)"
		}
		e := get(id)
		return "# Case #" + strconv.Itoa(e.ID) + "\n\n" +
			"**Signature:** `" + escape(e.Signature) + "`\n\n" +
			"## Why\n\n" + escape(e.Explanation) + "\n\n" +
			"## Fix\n\n" + escape(e.Fix) + "\n\n" +
			"Votes: " + strconv.Itoa(e.Votes) + " · author " + e.Author.String() + "\n\n" +
			"[Back to the casebook](./casebook)"
	}
	var b strings.Builder
	b.WriteString("# Hangover casebook\n\n")
	b.WriteString("Failures of gno.land transactions, explained by the people who hit them. ")
	b.WriteString("The [Hangover](https://github.com/ahmardchain/Hangover) CLI reads this realm when its own rules cannot explain a failure.\n\n")
	b.WriteString("Add one for 0.1 GNOT with `gnokey maketx call -func Add -send 100000ugnot -args <signature> -args <explanation> -args <fix>`; voting is free: `-func Vote -args <id>`.\n\n")
	if entries.Size() == 0 {
		b.WriteString("_No entries yet._\n")
		return b.String()
	}
	b.WriteString("| # | signature | votes |\n|---|---|---|\n")
	entries.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		b.WriteString("| [" + strconv.Itoa(e.ID) + "](./casebook:" + strconv.Itoa(e.ID) + ") | `" + escape(trim(e.Signature, 90)) + "` | " + strconv.Itoa(e.Votes) + " |\n")
		return false
	})
	return b.String()
}

func get(id int) *Entry {
	v := entries.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Entry)
}

func mustGet(fn string, id int) *Entry {
	e := get(id)
	if e == nil {
		whyfail.Abort(fn, "no_such_entry", "no casebook entry #"+strconv.Itoa(id))
	}
	return e
}

func checkText(fn, field, s string, max int) {
	if strings.TrimSpace(s) == "" {
		whyfail.Abort(fn, "empty_"+field, field+" must not be empty")
	}
	if len(s) > max {
		whyfail.Abort(fn, field+"_too_long", field+" is "+strconv.Itoa(len(s))+" bytes, the limit is "+strconv.Itoa(max))
	}
}

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func trim(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// escape keeps user text from breaking the markdown table or injecting links.
func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "`", "'", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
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
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte("0123456789abcdef"[r>>4])
				b.WriteByte("0123456789abcdef"[r&15])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
