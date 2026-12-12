// Package levy is Naija Pledgewell: community levies that can't vanish.
//
// Residents pledge GNOT toward a shared fix (a transformer, a borehole, a
// road). If the goal is not reached by the deadline, every pledger gets their
// money back plus a share of the organiser's bonus. If the goal is reached,
// the vendor is paid milestone by milestone, only after pledgers approve the
// exact terms, and only through the realm's safety checks.
//
// Nobody holds the money. There is no admin key. Every decision, including
// every refusal, is written to a hash-chained log readable on gnoweb.
package levy

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1ax0khu3ec8hg4wqu248nf62raf29yagspxvpzf/assurance/v0"
)

const (
	denom = "ugnot"

	// MinBonusPercent is the minimum organiser bonus, as a percent of the goal.
	MinBonusPercent = 5
	// VendorCooldown freezes payouts after a vendor address change.
	VendorCooldown = 72 * time.Hour
	// MaxMilestones caps the payout schedule.
	MaxMilestones = 5
	// MinDuration and MaxDuration bound the pledge window.
	MinDuration = time.Minute
	MaxDuration = 90 * 24 * time.Hour
)

// Milestone statuses.
const (
	MsPending  = "awaiting invoice"
	MsInvoiced = "voting"
	MsPaid     = "paid"
)

type Milestone struct {
	Cap        int64 // most the vendor may invoice for this milestone
	Status     string
	InvoiceRef string
	Amount     int64
	Payee      address
	TermsHash  string
	For        int64 // pledge weight approving
	Against    int64 // pledge weight rejecting
	voters     *avl.Tree
	PaidAt     time.Time
}

type Levy struct {
	ID        int
	Title     string
	Organiser address
	Vendor    address
	Quote     int64
	Created   time.Time
	Pool      *assurance.Pool

	Milestones []*Milestone
	Next       int   // index of the current milestone
	Paid       int64 // total paid to vendors

	PendingVendor  address
	VendorChangeAt time.Time
	vetoFor        int64
	vetoVoters     *avl.Tree

	BonusReclaimed bool

	Aborted      bool
	abortFor     int64
	abortVoters  *avl.Tree
	abortClaimed *avl.Tree
	abortPaid    int64

	log     []string
	logHead string
}

var (
	levies       avl.Tree // id -> *Levy
	nextID       int
	usedInvoices avl.Tree // vendor/ref -> levy id
)

// ---------------------------------------------------------------------------
// Creating and pledging

// CreateLevy opens a levy. Send the organiser bonus with the call
// (at least MinBonusPercent of the quote). split is the milestone schedule in
// percent, e.g. "40,30,30". hours is the pledge window.
func CreateLevy(cur realm, title string, vendor address, quote int64, hours int, split string) int {
	caller := userCaller(cur)
	bonus := sentUgnot()
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 characters")
	}
	if !vendor.IsValid() {
		panic("invalid vendor address")
	}
	if vendor == caller {
		panic("refused: the organiser cannot be the vendor")
	}
	if quote <= 0 {
		panic("quote must be positive")
	}
	if bonus*100 < quote*MinBonusPercent {
		panic(ufmt.Sprintf("bonus too small: send at least %d%s", (quote*MinBonusPercent+99)/100, denom))
	}
	if bonus > quote {
		panic("bonus cannot exceed the quote")
	}
	d := time.Duration(hours) * time.Hour
	if hours <= 0 || d > MaxDuration {
		panic("hours must be between 1 and 2160")
	}
	caps := parseSplit(split, quote)

	now := time.Now()
	pool, err := assurance.New(quote, bonus, now.Add(d), now)
	if err != nil {
		panic(err.Error())
	}

	nextID++
	l := &Levy{
		ID:           nextID,
		Title:        title,
		Organiser:    caller,
		Vendor:       vendor,
		Quote:        quote,
		Created:      now,
		Pool:         pool,
		vetoVoters:   avl.NewTree(),
		abortVoters:  avl.NewTree(),
		abortClaimed: avl.NewTree(),
	}
	for _, c := range caps {
		l.Milestones = append(l.Milestones, &Milestone{Cap: c, Status: MsPending, voters: avl.NewTree()})
	}
	levies.Set(strconv.Itoa(l.ID), l)
	l.record(caller, "CREATED", ufmt.Sprintf("goal %s, bonus %s, vendor %s, split %s, deadline %s",
		gnot(quote), gnot(bonus), vendor, split, pool.Deadline().UTC().Format(time.RFC3339)))
	chain.Emit("LevyCreated", "id", strconv.Itoa(l.ID), "organiser", caller.String())
	return l.ID
}

// Pledge adds the coins sent with the call to a levy.
func Pledge(cur realm, id int) {
	caller := userCaller(cur)
	amt := sentUgnot()
	l := mustGet(id)
	if err := l.Pool.Pledge(caller, amt, time.Now()); err != nil {
		panic(err.Error())
	}
	l.record(caller, "PLEDGED", gnot(amt))
	if l.Pool.State(time.Now()) == assurance.Funded {
		l.record(caller, "FUNDED", ufmt.Sprintf("goal of %s reached by %d pledgers", gnot(l.Quote), l.Pool.PledgerCount()))
		chain.Emit("LevyFunded", "id", strconv.Itoa(id))
	}
}

// Unpledge returns your whole pledge while the levy is still open.
func Unpledge(cur realm, id int) {
	caller := userCaller(cur)
	l := mustGet(id)
	amt, err := l.Pool.Unpledge(caller, time.Now())
	if err != nil {
		panic(err.Error())
	}
	pay(cur, caller, amt)
	l.record(caller, "UNPLEDGED", gnot(amt))
}

// ClaimRefund pays a pledger back, plus their bonus share, after a levy failed.
func ClaimRefund(cur realm, id int) {
	caller := userCaller(cur)
	l := mustGet(id)
	owed, err := l.Pool.RefundOwed(caller, time.Now())
	if err != nil {
		panic(err.Error())
	}
	l.Pool.MarkRefunded(caller)
	pay(cur, caller, owed)
	l.record(caller, "REFUNDED", ufmt.Sprintf("%s (pledge %s + bonus share %s)",
		gnot(owed), gnot(l.Pool.PledgeOf(caller)), gnot(l.Pool.BonusShare(caller))))
}

// ReclaimBonus returns the organiser's bonus once the levy funded, or the
// rounding dust once it failed.
func ReclaimBonus(cur realm, id int) {
	caller := userCaller(cur)
	l := mustGet(id)
	if caller != l.Organiser {
		panic("only the organiser can reclaim the bonus")
	}
	if l.BonusReclaimed {
		panic("bonus already reclaimed")
	}
	owed := l.Pool.OrganiserBonusOwed(time.Now())
	if l.Pool.State(time.Now()) == assurance.Open {
		panic("levy is still open")
	}
	l.BonusReclaimed = true
	if owed > 0 {
		pay(cur, caller, owed)
	}
	l.record(caller, "BONUS_RECLAIMED", gnot(owed))
}

// ---------------------------------------------------------------------------
// Vendor payouts and safety checks.
//
// Calls below that carry no coins never panic on a policy refusal: they write
// the refusal and its reason to the levy log, so every blocked attempt is
// recorded on chain. They return "" on success or the refusal reason.

// SubmitInvoice asks for payment of the current milestone. Only the approved
// vendor can call it, and it is paid only after pledgers approve its terms.
func SubmitInvoice(cur realm, id int, ref string, amount int64) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	ref = strings.TrimSpace(ref)

	if l.Pool.State(time.Now()) != assurance.Funded {
		return l.refuse(caller, "INVOICE", "levy is not funded")
	}
	if l.Aborted {
		return l.refuse(caller, "INVOICE", "levy was aborted by pledgers")
	}
	if l.Next >= len(l.Milestones) {
		return l.refuse(caller, "INVOICE", "all milestones are paid")
	}
	// Check 1: unapproved payee.
	if caller != l.Vendor {
		if looksLike(caller, l.Vendor) {
			// Check 3: lookalike address.
			return l.refuse(caller, "INVOICE", "LOOKALIKE of the approved vendor "+l.Vendor.String())
		}
		return l.refuse(caller, "INVOICE", "UNAPPROVED_PAYEE: caller is not the approved vendor")
	}
	// Check 2: vendor change in progress.
	if l.PendingVendor != "" {
		return l.refuse(caller, "INVOICE", "VENDOR_CHANGE_PENDING: payouts frozen")
	}
	if ref == "" || len(ref) > 64 {
		return l.refuse(caller, "INVOICE", "invoice ref must be 1-64 characters")
	}
	// Check 4: duplicate invoice.
	key := caller.String() + "/" + ref
	if usedInvoices.Has(key) {
		return l.refuse(caller, "INVOICE", "DUPLICATE_INVOICE: ref "+ref+" was already used")
	}
	m := l.Milestones[l.Next]
	if m.Status == MsInvoiced {
		return l.refuse(caller, "INVOICE", "milestone already has an invoice under vote")
	}
	// Check 5: amount above the milestone's share of the quote.
	if amount <= 0 || amount > m.Cap {
		return l.refuse(caller, "INVOICE", ufmt.Sprintf("OVER_QUOTE: %s asked, milestone cap is %s", gnot(amount), gnot(m.Cap)))
	}

	usedInvoices.Set(key, l.ID)
	m.Status = MsInvoiced
	m.InvoiceRef = ref
	m.Amount = amount
	m.Payee = caller
	m.For, m.Against = 0, 0
	m.voters = avl.NewTree()
	m.TermsHash = TermsHash(l.ID, l.Next, caller, amount, ref)
	l.record(caller, "INVOICED", ufmt.Sprintf("milestone %d, %s, ref %s, terms %s", l.Next+1, gnot(amount), ref, short(m.TermsHash)))
	chain.Emit("Invoiced", "id", strconv.Itoa(id), "milestone", strconv.Itoa(l.Next+1), "terms", m.TermsHash)
	return ""
}

// Vote approves or rejects the invoice under vote. termsHash must be the hash
// of the exact terms you are approving (see TermsHash); you approve the terms,
// not whatever a website shows you. Votes are weighted by pledge.
func Vote(cur realm, id int, approve bool, termsHash string) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if l.Next >= len(l.Milestones) {
		return l.refuse(caller, "VOTE", "nothing to vote on")
	}
	m := l.Milestones[l.Next]
	if m.Status != MsInvoiced {
		return l.refuse(caller, "VOTE", "no invoice under vote")
	}
	w := l.Pool.PledgeOf(caller)
	if w == 0 {
		return l.refuse(caller, "VOTE", "NOT_A_PLEDGER")
	}
	// Check 6: terms hash must match.
	if termsHash != m.TermsHash {
		return l.refuse(caller, "VOTE", "TERMS_MISMATCH: you signed different terms than the invoice")
	}
	if m.voters.Has(caller.String()) {
		return l.refuse(caller, "VOTE", "ALREADY_VOTED")
	}
	m.voters.Set(caller.String(), approve)
	if approve {
		m.For += w
		l.record(caller, "APPROVED", ufmt.Sprintf("milestone %d with weight %s", l.Next+1, gnot(w)))
	} else {
		m.Against += w
		l.record(caller, "REJECTED", ufmt.Sprintf("milestone %d with weight %s", l.Next+1, gnot(w)))
	}

	total := l.Pool.Total()
	if m.Against*2 > total {
		m.Status = MsPending
		l.record(caller, "INVOICE_REJECTED", ufmt.Sprintf("milestone %d: majority rejected ref %s", l.Next+1, m.InvoiceRef))
		return ""
	}
	if m.For*2 > total {
		return l.release(cur, caller)
	}
	return ""
}

// Release pays an approved milestone that was held back (for example by a
// vendor change). Anyone can call it.
func Release(cur realm, id int) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if l.Next >= len(l.Milestones) || l.Milestones[l.Next].Status != MsInvoiced {
		return l.refuse(caller, "RELEASE", "no invoice under vote")
	}
	if l.Milestones[l.Next].For*2 <= l.Pool.Total() {
		return l.refuse(caller, "RELEASE", "QUORUM_NOT_MET")
	}
	return l.release(cur, caller)
}

func (l *Levy) release(cur realm, caller address) string {
	m := l.Milestones[l.Next]
	if l.Aborted {
		return l.refuse(caller, "RELEASE", "levy was aborted by pledgers")
	}
	if l.PendingVendor != "" {
		return l.refuse(caller, "RELEASE", "VENDOR_CHANGE_PENDING: approved, but held until the change settles")
	}
	if m.Payee != l.Vendor {
		return l.refuse(caller, "RELEASE", "CHANGED_WALLET: payee no longer matches the approved vendor")
	}
	m.Status = MsPaid
	m.PaidAt = time.Now()
	l.Paid += m.Amount
	l.Next++
	pay(cur, m.Payee, m.Amount)
	l.record(caller, "PAID", ufmt.Sprintf("milestone %d: %s to %s (ref %s)", l.Next, gnot(m.Amount), m.Payee, m.InvoiceRef))
	chain.Emit("MilestonePaid", "id", strconv.Itoa(l.ID), "milestone", strconv.Itoa(l.Next), "amount", strconv.FormatInt(m.Amount, 10))
	return ""
}

// ProposeVendorChange starts a vendor change. Payouts freeze for
// VendorCooldown, and pledgers can veto it in that time.
func ProposeVendorChange(cur realm, id int, newVendor address) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if caller != l.Organiser {
		return l.refuse(caller, "VENDOR_CHANGE", "only the organiser can propose a vendor change")
	}
	if looksLike(newVendor, l.Vendor) {
		return l.refuse(caller, "VENDOR_CHANGE", "LOOKALIKE: new address imitates the current vendor")
	}
	if !newVendor.IsValid() || newVendor == l.Vendor || newVendor == l.Organiser {
		return l.refuse(caller, "VENDOR_CHANGE", "invalid new vendor")
	}
	if l.PendingVendor != "" {
		return l.refuse(caller, "VENDOR_CHANGE", "a change is already pending")
	}
	l.PendingVendor = newVendor
	l.VendorChangeAt = time.Now()
	l.vetoFor = 0
	l.vetoVoters = avl.NewTree()
	l.record(caller, "VENDOR_CHANGE_PROPOSED", ufmt.Sprintf("%s -> %s, payouts frozen until %s",
		l.Vendor, newVendor, l.VendorChangeAt.Add(VendorCooldown).UTC().Format(time.RFC3339)))
	return ""
}

// VetoVendorChange is a pledger's vote against a pending vendor change.
func VetoVendorChange(cur realm, id int) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if l.PendingVendor == "" {
		return l.refuse(caller, "VETO", "no vendor change pending")
	}
	w := l.Pool.PledgeOf(caller)
	if w == 0 {
		return l.refuse(caller, "VETO", "NOT_A_PLEDGER")
	}
	if l.vetoVoters.Has(caller.String()) {
		return l.refuse(caller, "VETO", "ALREADY_VOTED")
	}
	l.vetoVoters.Set(caller.String(), true)
	l.vetoFor += w
	l.record(caller, "VETOED", "vendor change, weight "+gnot(w))
	if l.vetoFor*2 > l.Pool.Total() {
		l.record(caller, "VENDOR_CHANGE_CANCELLED", "majority vetoed "+l.PendingVendor.String())
		l.PendingVendor = ""
	}
	return ""
}

// FinalizeVendorChange applies a vendor change after the cooldown. Anyone can
// call it. An invoice under vote from the old vendor is cancelled.
func FinalizeVendorChange(cur realm, id int) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if l.PendingVendor == "" {
		return l.refuse(caller, "VENDOR_CHANGE", "no vendor change pending")
	}
	if time.Now().Before(l.VendorChangeAt.Add(VendorCooldown)) {
		return l.refuse(caller, "VENDOR_CHANGE", "COOLDOWN: payouts stay frozen until the cooldown ends")
	}
	old := l.Vendor
	l.Vendor = l.PendingVendor
	l.PendingVendor = ""
	if l.Next < len(l.Milestones) && l.Milestones[l.Next].Status == MsInvoiced {
		l.Milestones[l.Next].Status = MsPending
	}
	l.record(caller, "VENDOR_CHANGED", old.String()+" -> "+l.Vendor.String())
	return ""
}

// VoteAbort is a pledger's vote to stop the project. With a majority, the
// money not yet paid out is returned to pledgers pro rata.
func VoteAbort(cur realm, id int) string {
	caller := cur.Previous().Address()
	l := mustGet(id)
	if l.Pool.State(time.Now()) != assurance.Funded {
		return l.refuse(caller, "ABORT", "levy is not funded")
	}
	if l.Aborted || l.Next >= len(l.Milestones) {
		return l.refuse(caller, "ABORT", "nothing left to abort")
	}
	w := l.Pool.PledgeOf(caller)
	if w == 0 {
		return l.refuse(caller, "ABORT", "NOT_A_PLEDGER")
	}
	if l.abortVoters.Has(caller.String()) {
		return l.refuse(caller, "ABORT", "ALREADY_VOTED")
	}
	l.abortVoters.Set(caller.String(), true)
	l.abortFor += w
	l.record(caller, "ABORT_VOTE", "weight "+gnot(w))
	if l.abortFor*2 > l.Pool.Total() {
		l.Aborted = true
		l.record(caller, "ABORTED", ufmt.Sprintf("%s unspent returns to pledgers", gnot(l.Quote-l.Paid)))
	}
	return ""
}

// ClaimAbortRefund pays a pledger their share of the unspent money after an
// abort. The last claimant also receives any rounding dust.
func ClaimAbortRefund(cur realm, id int) {
	caller := userCaller(cur)
	l := mustGet(id)
	if !l.Aborted {
		panic("levy was not aborted")
	}
	w := l.Pool.PledgeOf(caller)
	if w == 0 {
		panic("not a pledger")
	}
	if l.abortClaimed.Has(caller.String()) {
		panic("already claimed")
	}
	unspent := l.Quote - l.Paid
	owed := assurance.MulDiv(unspent, w, l.Pool.Total())
	if l.abortClaimed.Size() == l.Pool.PledgerCount()-1 {
		owed = unspent - l.abortPaid
	}
	l.abortClaimed.Set(caller.String(), true)
	l.abortPaid += owed
	if owed > 0 {
		pay(cur, caller, owed)
	}
	l.record(caller, "ABORT_REFUNDED", gnot(owed))
}

// ---------------------------------------------------------------------------
// Read-only helpers

// TermsHash is the fingerprint of an invoice's exact terms. Web apps must
// recompute it locally and show the inputs before asking you to vote.
func TermsHash(id, milestone int, payee address, amount int64, ref string) string {
	s := ufmt.Sprintf("pledgewell|v1|%d|%d|%s|%d|%s", id, milestone, payee.String(), amount, ref)
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

// CurrentTerms returns the terms hash under vote for a levy, or "".
func CurrentTerms(id int) string {
	l := mustGet(id)
	if l.Next >= len(l.Milestones) {
		return ""
	}
	m := l.Milestones[l.Next]
	if m.Status != MsInvoiced {
		return ""
	}
	return m.TermsHash
}

// Status returns open, funded, failed, aborted or complete.
func Status(id int) string {
	l := mustGet(id)
	switch {
	case l.Aborted:
		return "aborted"
	case l.Next >= len(l.Milestones):
		return "complete"
	}
	return l.Pool.State(time.Now()).String()
}

// PledgeOf returns an address's pledge in a levy.
func PledgeOf(id int, who address) int64 { return mustGet(id).Pool.PledgeOf(who) }

// LogHead returns the latest hash of a levy's decision log.
func LogHead(id int) string { return mustGet(id).logHead }

// ---------------------------------------------------------------------------
// Internals

func mustGet(id int) *Levy {
	v := levies.Get(strconv.Itoa(id))
	if v == nil {
		panic("levy not found")
	}
	return v.(*Levy)
}

// userCaller rejects calls routed through other code, so that OriginSend
// really describes coins sent to this realm.
func userCaller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) are accepted")
	}
	return cur.Previous().Address()
}

func sentUgnot() int64 {
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic("only " + denom + " is accepted")
		}
		amt += c.Amount
	}
	if amt <= 0 {
		panic("send " + denom + " with this call")
	}
	return amt
}

func pay(cur realm, to address, amt int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amt)})
}

// looksLike flags an address that copies the first and last characters of
// another one, the classic address-poisoning trick.
func looksLike(a, b address) bool {
	as, bs := a.String(), b.String()
	if as == bs || len(as) < 12 || len(bs) < 12 {
		return false
	}
	return as[:7] == bs[:7] && as[len(as)-4:] == bs[len(bs)-4:]
}

func parseSplit(split string, quote int64) []int64 {
	parts := strings.Split(split, ",")
	if len(parts) == 0 || len(parts) > MaxMilestones {
		panic(ufmt.Sprintf("split needs 1-%d milestones", MaxMilestones))
	}
	var pcts []int64
	var sum int64
	for _, p := range parts {
		n, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil || n <= 0 {
			panic("split must be positive percentages like 40,30,30")
		}
		pcts = append(pcts, int64(n))
		sum += int64(n)
	}
	if sum != 100 {
		panic("split must add up to 100")
	}
	caps := make([]int64, len(pcts))
	var used int64
	for i, p := range pcts {
		if i == len(pcts)-1 {
			caps[i] = quote - used // last milestone takes the rounding
		} else {
			caps[i] = assurance.MulDiv(quote, p, 100)
			used += caps[i]
		}
	}
	return caps
}

func (l *Levy) refuse(actor address, action, reason string) string {
	l.record(actor, "REFUSED_"+action, reason)
	chain.Emit("Refused", "id", strconv.Itoa(l.ID), "action", action, "reason", reason)
	return reason
}

func (l *Levy) record(actor address, action, detail string) {
	entry := ufmt.Sprintf("%d|%s|%s|%s|%s", len(l.log)+1, time.Now().UTC().Format(time.RFC3339), actor.String(), action, detail)
	h := sha256.Sum256([]byte(l.logHead + "\n" + entry))
	l.logHead = hex.EncodeToString(h[:])
	l.log = append(l.log, entry+"|"+l.logHead)
}

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	// ufmt ignores zero-padding ("%06d"), so pad by hand: 50000 -> "050000" -> "05".
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func short(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}
