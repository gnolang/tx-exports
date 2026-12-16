// TaskVault is an independent open-source bounty and milestone escrow realm.
package taskvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const maxInt int64 = 9223372036854775807
const pageSize = 20

type submission struct {
	Contributor address
	PR          string
	Note        string
}

type bounty struct {
	ID         int64
	Owner      address
	Title      string
	Repo       string
	Issue      string
	Tags       string
	Difficulty string
	Deadline   int64
	Status     string
	Escrow     int64
	Funded     int64
	Winner     address
	Assigned   address
	Revision   string
	Applicants []submission
}

type reputation struct {
	Address     address
	Completed   int64
	Earned      int64
	Streak      int64
	RatingSum   int64
	RatingCount int64
}

var bounties avl.Tree
var contributors avl.Tree
var rankings avl.Tree
var statusIndex avl.Tree
var historyIndex avl.Tree
var nextID int64 = 1
var locked int64
var deposited int64
var paid int64
var refunded int64
var completed int64

func add(a, b int64) int64 {
	if a < 0 || b < 0 || a > maxInt-b {
		panic("amount overflow")
	}
	return a + b
}

func idKey(id int64) string {
	s := strconv.FormatInt(id, 10)
	return strings.Repeat("0", 19-len(s)) + s
}

func get(id int64) *bounty {
	b, ok := bounties.Get(idKey(id)).(*bounty)
	if !ok {
		panic("bounty not found")
	}
	return b
}

// Direct EOA calls ensure OriginSend was credited to THIS realm. In particular,
// IsUser() would also accept ephemeral scripts and is deliberately insufficient.
func caller(_ int, rlm realm, payable bool) address {
	if !rlm.Previous().IsUserCall() {
		panic("direct user call required")
	}
	if !payable && len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
	return rlm.Previous().Address()
}

func payment() int64 {
	c := unsafe.OriginSend()
	if len(c) != 1 || c[0].Denom != "ugnot" || c[0].Amount <= 0 {
		panic("send positive ugnot only")
	}
	return c[0].Amount
}

func bounded(s string, max int) {
	if len(strings.TrimSpace(s)) == 0 || len(s) > max {
		panic("invalid text length")
	}
}

func https(s string) {
	if len(s) > 240 || !strings.HasPrefix(s, "https://") || len(s) < 9 || strings.ContainsAny(s, "\n\r\t <>\\\"'`[]()") {
		panic("https URL required")
	}
}

func normalizeTags(tags string) string {
	if len(tags) > 120 {
		panic("too many tags")
	}
	parts := strings.Split(strings.ToLower(tags), ",")
	if len(parts) > 6 {
		panic("at most six tags")
	}
	for i, tag := range parts {
		tag = strings.TrimSpace(tag)
		if len(tag) == 0 || len(tag) > 20 {
			panic("invalid tag")
		}
		for _, c := range tag {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
				panic("invalid tag")
			}
		}
		parts[i] = tag
	}
	return strings.Join(parts, ",")
}

func transition(b *bounty, status string) {
	if b.Status != "" {
		statusIndex.Remove(b.Status + "/" + idKey(b.ID))
	}
	b.Status = status
	statusIndex.Set(status+"/"+idKey(b.ID), b.ID)
}

func active(b *bounty) {
	if b.Status == "paid" || b.Status == "cancelled" {
		panic("bounty is closed")
	}
}

func unexpired(b *bounty) {
	active(b)
	if runtime.ChainHeight() >= b.Deadline {
		panic("bounty expired")
	}
}

func owner(b *bounty, who address) {
	if b.Owner != who {
		panic("maintainer only")
	}
}

func history(who address, id int64) { historyIndex.Set(string(who)+"/"+idKey(id), id) }

// CreateBounty escrows the full -send amount. One bounty represents one payable
// milestone; create several bounties sharing an issue URL for multiple milestones.
func CreateBounty(cur realm, title, repoURL, issueURL, tags, difficulty string, deadlineHeight int64) int64 {
	who := caller(0, cur, true)
	amount := payment()
	bounded(title, 120)
	https(repoURL)
	https(issueURL)
	tags = normalizeTags(tags)
	if difficulty != "starter" && difficulty != "intermediate" && difficulty != "advanced" {
		panic("invalid difficulty")
	}
	if deadlineHeight <= runtime.ChainHeight() {
		panic("deadline must be in the future")
	}
	if nextID == maxInt {
		panic("bounty ID limit")
	}
	newLocked := add(locked, amount)
	newDeposited := add(deposited, amount)
	b := &bounty{ID: nextID, Owner: who, Title: title, Repo: repoURL, Issue: issueURL, Tags: tags, Difficulty: difficulty, Deadline: deadlineHeight, Escrow: amount, Funded: amount}
	bounties.Set(idKey(nextID), b)
	transition(b, "open")
	history(who, b.ID)
	locked = newLocked
	deposited = newDeposited
	nextID++
	return b.ID
}

// AddFunding is maintainer-only: all funds have one explicit refund beneficiary.
func AddFunding(cur realm, id int64) {
	who := caller(0, cur, true)
	b := get(id)
	owner(b, who)
	unexpired(b)
	if b.Status != "open" {
		panic("funding requires open bounty")
	}
	amount := payment()
	newEscrow := add(b.Escrow, amount)
	newFunded := add(b.Funded, amount)
	newLocked := add(locked, amount)
	newDeposited := add(deposited, amount)
	b.Escrow = newEscrow
	b.Funded = newFunded
	locked = newLocked
	deposited = newDeposited
}

// ApplyOrSubmit uses an empty prURL for an application. A selected contributor
// can submit/re-submit a PR; other applicants remain visible without replacing it.
func ApplyOrSubmit(cur realm, id int64, prURL, note string) {
	who := caller(0, cur, false)
	b := get(id)
	unexpired(b)
	if who == b.Owner {
		panic("maintainer cannot claim own bounty")
	}
	bounded(note, 1000)
	if prURL != "" {
		https(prURL)
	}
	if b.Assigned != "" && who != b.Assigned {
		panic("bounty already assigned")
	}
	if who == b.Assigned && prURL == "" {
		panic("assigned contributor must submit a PR")
	}
	idx := -1
	for i, a := range b.Applicants {
		if a.Contributor == who {
			idx = i
		}
	}
	if idx < 0 && len(b.Applicants) >= 50 {
		panic("applicant limit")
	}
	s := submission{who, prURL, note}
	if idx < 0 {
		b.Applicants = append(b.Applicants, s)
	} else {
		b.Applicants[idx] = s
	}
	history(who, id)
	if who == b.Assigned {
		transition(b, "submitted")
	}
}

func Assign(cur realm, id int64, contributor address) {
	who := caller(0, cur, false)
	b := get(id)
	owner(b, who)
	unexpired(b)
	if b.Status != "open" {
		panic("assignment requires open bounty")
	}
	for _, a := range b.Applicants {
		if a.Contributor == contributor {
			b.Assigned = contributor
			if a.PR == "" {
				transition(b, "assigned")
			} else {
				transition(b, "submitted")
			}
			return
		}
	}
	panic("contributor must apply first")
}

func RequestRevision(cur realm, id int64, note string) {
	who := caller(0, cur, false)
	b := get(id)
	owner(b, who)
	unexpired(b)
	if b.Status != "submitted" {
		panic("revision requires submission")
	}
	bounded(note, 1000)
	b.Revision = note
	transition(b, "revision")
}

func rankKey(r reputation) string {
	return idKey(r.Completed) + "/" + idKey(r.Earned) + "/" + string(r.Address)
}

func rep(who address) reputation {
	r, ok := contributors.Get(string(who)).(reputation)
	if !ok {
		r.Address = who
	}
	return r
}

// ApproveAndPayout closes before transferring. The VM rolls back the entire
// transaction, including state and coins, if banker.SendCoins fails.
func ApproveAndPayout(cur realm, id int64, rating int64) {
	who := caller(0, cur, false)
	b := get(id)
	owner(b, who)
	if b.Status != "submitted" || b.Escrow <= 0 || b.Assigned == "" {
		panic("payable submission required")
	}
	if rating < 1 || rating > 5 {
		panic("rating must be 1..5")
	}
	amount := b.Escrow
	r := rep(b.Assigned)
	oldRank := rankKey(r)
	r.Completed = add(r.Completed, 1)
	r.Earned = add(r.Earned, amount)
	r.Streak = add(r.Streak, 1)
	r.RatingSum = add(r.RatingSum, rating)
	r.RatingCount = add(r.RatingCount, 1)
	newPaid := add(paid, amount)
	newCompleted := add(completed, 1)
	if locked < amount {
		panic("escrow accounting underflow")
	}
	b.Escrow = 0
	b.Winner = b.Assigned
	transition(b, "paid")
	locked -= amount
	paid = newPaid
	completed = newCompleted
	rankings.Remove(oldRank)
	contributors.Set(string(r.Address), r)
	rankings.Set(rankKey(r), r.Address)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), b.Winner, chain.Coins{{"ugnot", amount}})
}

// CancelBounty refunds an unassigned bounty at any time, or any unpaid bounty
// at/after its deadline. Cancelling a selected task ends that contributor's streak.
func CancelBounty(cur realm, id int64) {
	who := caller(0, cur, false)
	b := get(id)
	owner(b, who)
	active(b)
	if b.Assigned != "" && runtime.ChainHeight() < b.Deadline {
		panic("assigned bounty cannot cancel before expiry")
	}
	amount := b.Escrow
	if amount <= 0 || locked < amount {
		panic("escrow accounting underflow")
	}
	newRefunded := add(refunded, amount)
	b.Escrow = 0
	transition(b, "cancelled")
	locked -= amount
	refunded = newRefunded
	if b.Assigned != "" {
		r := rep(b.Assigned)
		if r.Completed > 0 {
			r.Streak = 0
			contributors.Set(string(r.Address), r)
		}
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), b.Owner, chain.Coins{{"ugnot", amount}})
}

func number(n int64) string { return strconv.FormatInt(n, 10) }

// JSON strings need JSON escapes. strconv.Quote produces Go-only \x, \a, \v
// and \U escapes for some valid inputs, which would break RPC JSON consumers.
func quote(s string) string {
	const hex = "0123456789abcdef"
	var out strings.Builder
	out.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			out.WriteByte('\\')
			out.WriteRune(r)
		case r < 32:
			out.WriteString(`\u00`)
			out.WriteByte(hex[byte(r)>>4])
			out.WriteByte(hex[byte(r)&15])
		default:
			out.WriteRune(r)
		}
	}
	out.WriteByte('"')
	return out.String()
}

// BankBalanceUgnot is the native bank balance. Direct transfers to the realm
// may leave it above tracked escrow; they never create a bounty liability.
func BankBalanceUgnot() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), "ugnot")
}

// StatsJSON exposes scalar, exact integer amounts in micro-GNOT, as strings so
// JavaScript clients never lose precision above 2^53. No mutable objects escape.
func StatsJSON() string {
	return "{\"escrow_ugnot\":" + quote(number(locked)) + ",\"bank_balance_ugnot\":" + quote(number(BankBalanceUgnot())) + ",\"deposited_ugnot\":" + quote(number(deposited)) + ",\"paid_ugnot\":" + quote(number(paid)) + ",\"refunded_ugnot\":" + quote(number(refunded)) + ",\"completed\":" + quote(number(completed)) + ",\"bounties\":" + quote(number(nextID-1)) + "}"
}

func bountyJSON(b *bounty) string {
	out := "{\"id\":" + quote(number(b.ID)) + ",\"title\":" + quote(b.Title) + ",\"repo\":" + quote(b.Repo) + ",\"issue\":" + quote(b.Issue) + ",\"tags\":" + quote(b.Tags) + ",\"difficulty\":" + quote(b.Difficulty) + ",\"deadline_height\":" + quote(number(b.Deadline)) + ",\"status\":" + quote(b.Status) + ",\"owner\":" + quote(string(b.Owner)) + ",\"assigned\":" + quote(string(b.Assigned)) + ",\"winner\":" + quote(string(b.Winner)) + ",\"escrow_ugnot\":" + quote(number(b.Escrow)) + ",\"funded_ugnot\":" + quote(number(b.Funded)) + ",\"revision\":" + quote(b.Revision) + ",\"applicants\":["
	for i, a := range b.Applicants {
		if i > 0 {
			out += ","
		}
		out += "{\"address\":" + quote(string(a.Contributor)) + ",\"pr\":" + quote(a.PR) + ",\"note\":" + quote(a.Note) + "}"
	}
	return out + "]}"
}

func BountyJSON(id int64) string { return bountyJSON(get(id)) }

// SearchJSON returns at most 20 records. afterID is an exclusive cursor; a page
// scans at most 200 records. Use next_after even if a filtered page is empty.
func SearchJSON(status, tag string, afterID int64) string {
	if afterID < 0 || afterID == maxInt {
		return "{\"items\":[],\"next_after\":\"0\"}"
	}
	if status == "" {
		status = "open"
	}
	out := "{\"items\":["
	count := 0
	scanned := 0
	last := int64(0)
	prefix := status + "/"
	statusIndex.Iterate(prefix+idKey(afterID+1), prefix+"~", func(_ string, v any) bool {
		id := v.(int64)
		b := get(id)
		scanned++
		last = id
		if tag == "" || strings.Contains(","+b.Tags+",", ","+tag+",") {
			if count > 0 {
				out += ","
			}
			out += bountyJSON(b)
			count++
		}
		return count >= pageSize || scanned >= 200
	})
	return out + "],\"next_after\":" + quote(number(last)) + "}"
}
