package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Marketplace limits.
const (
	MaxTitle    = 64
	MaxTag      = 24
	MaxDesc     = 512
	MaxInFmt    = 160
	MaxLabels   = 16
	MaxLabelLen = 24
	MaxLicense  = 32
	// MaxTests is the number of on-chain test cases one model may hold.
	MaxTests = 32
	// MaxFee is the highest per-call fee a creator may set, in ugnot.
	MaxFee int64 = 1_000_000_000_000
	// MaxPage is the longest ByTag page; MaxOffset bounds how far it skips.
	MaxPage   = 50
	MaxOffset = 1000
)

// listing is the creator-set description of a model. The model bytes and
// sha never change; the listing text may be edited; supersedes is set once.
type listing struct {
	title, tag, desc, inFmt, labels, license string
	supersedes                               int
}

// testCase is one (input, expected class) pair stored by the creator.
type testCase struct {
	input    string // hex
	expected int
}

var (
	listings  avl.Tree // model key -> *listing
	successor avl.Tree // model key -> successor model ID (int)
	tagIdx    avl.Tree // tag + "/" + model key -> true
	tests     avl.Tree // model key -> []testCase
	fees      avl.Tree // model key -> int64 ugnot
	uses      avl.Tree // model key -> int
	credit    avl.Tree // address -> int64 ugnot prepaid for realm calls
)

// owned returns model id after checking that the caller uploaded it.
// Panics: "hub: unknown model", "hub: not the creator".
func owned(id int, caller address) *entry {
	e := get(id)
	if e.uploader != caller {
		panic("hub: not the creator")
	}
	return e
}

func validTag(s string) bool {
	if len(s) == 0 || len(s) > MaxTag {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

// SetListing sets the listing of model id. Only its creator may call it.
// supersedes is 0 or a lower-ID model by the same creator that has no
// successor yet; once set it can never change (pass the same value again
// or 0 is rejected after it is set). labelsCSV, when not empty, names
// every output class in order.
//
// Panics: "hub: unknown model", "hub: not the creator", "hub: bad title",
// "hub: bad tag", "hub: bad description", "hub: bad input format",
// "hub: bad labels", "hub: bad license", "hub: bad supersedes",
// "hub: supersedes is frozen".
func SetListing(cur realm, id int, title, tag, desc, inputFormat, labelsCSV, license string, supersedes int) {
	noFunds(cur)
	caller := cur.Previous().Address()
	e := owned(id, caller)
	if len(title) == 0 || len(title) > MaxTitle {
		panic("hub: bad title")
	}
	if !validTag(tag) {
		panic("hub: bad tag")
	}
	if len(desc) > MaxDesc {
		panic("hub: bad description")
	}
	if len(inputFormat) > MaxInFmt {
		panic("hub: bad input format")
	}
	if len(labelsCSV) > MaxLabels*(MaxLabelLen+1) {
		panic("hub: bad labels")
	}
	if labelsCSV != "" {
		ls := strings.Split(labelsCSV, ",")
		if len(ls) > MaxLabels || len(ls) != e.model.Classes() {
			panic("hub: bad labels")
		}
		for _, l := range ls {
			if len(l) == 0 || len(l) > MaxLabelLen {
				panic("hub: bad labels")
			}
		}
	}
	if len(license) > MaxLicense {
		panic("hub: bad license")
	}
	k := key(id)
	old := listings.Get(k)
	if old != nil {
		ol := old.(*listing)
		if supersedes != ol.supersedes {
			panic("hub: supersedes is frozen")
		}
		tagIdx.Remove(ol.tag + "/" + k)
	} else if supersedes != 0 {
		if supersedes >= id || !Exists(supersedes) || get(supersedes).uploader != caller || successor.Has(key(supersedes)) {
			panic("hub: bad supersedes")
		}
		successor.Set(key(supersedes), id)
	}
	listings.Set(k, &listing{title: title, tag: tag, desc: desc, inFmt: inputFormat,
		labels: labelsCSV, license: license, supersedes: supersedes})
	tagIdx.Set(tag+"/"+k, true)
	chain.Emit("ListingSet", "id", strconv.Itoa(id), "tag", tag)
}

// Listing returns model id's listing; all empty and 0 when none is set.
// Panics: "hub: unknown model".
func Listing(id int) (title, tag, desc, inputFormat, labelsCSV, license string, supersedes int) {
	get(id)
	v := listings.Get(key(id))
	if v == nil {
		return
	}
	l := v.(*listing)
	return l.title, l.tag, l.desc, l.inFmt, l.labels, l.license, l.supersedes
}

// Successor returns the model that supersedes id, or 0.
func Successor(id int) int {
	v := successor.Get(key(id))
	if v == nil {
		return 0
	}
	return v.(int)
}

// ByTag returns up to limit model IDs listed under tag, newest first,
// skipping offset. Panics: "hub: bad page" (limit outside 1..MaxPage or
// offset outside 0..MaxOffset).
func ByTag(tag string, offset, limit int) []int {
	if limit < 1 || limit > MaxPage || offset < 0 || offset > MaxOffset {
		panic("hub: bad page")
	}
	var out []int
	p := tag + "/"
	skip := offset
	// keys are tag + "/" + fixed-width ID, so the range [p, p+"0") holds exactly this tag
	tagIdx.ReverseIterate(p, tag+"0", func(k string, _ any) bool {
		if skip > 0 {
			skip--
			return false
		}
		id, _ := strconv.Atoi(k[len(p):])
		out = append(out, id)
		return len(out) >= limit
	})
	return out
}

// AddTest stores one test case for model id. Only its creator may call it.
// Panics: "hub: unknown model", "hub: not the creator", "hub: too many tests",
// "hub: bad expected class", and the input's "gm: bad input hex" /
// "gm: bad input length" (the case is run once to validate it).
func AddTest(cur realm, id int, inputHex string, expected int) {
	noFunds(cur)
	e := owned(id, cur.Previous().Address())
	k := key(id)
	var ts []testCase
	if v := tests.Get(k); v != nil {
		ts = v.([]testCase)
	}
	if len(ts) >= MaxTests {
		panic("hub: too many tests")
	}
	if expected < 0 || expected >= e.model.Classes() {
		panic("hub: bad expected class")
	}
	if len(inputHex) != 2*e.model.InBytes() {
		panic("gm: bad input length")
	}
	e.model.EvalHex(inputHex) // validates the hex
	tests.Set(k, append(ts, testCase{input: strings.ToLower(inputHex), expected: expected}))
	chain.Emit("TestAdded", "id", strconv.Itoa(id), "n", strconv.Itoa(len(ts)+1))
}

func testsOf(id int) []testCase {
	get(id)
	v := tests.Get(key(id))
	if v == nil {
		return nil
	}
	return v.([]testCase)
}

// Tests returns the number of test cases of model id.
func Tests(id int) int { return len(testsOf(id)) }

// Test returns test case i of model id. Panics: "hub: unknown model",
// "hub: unknown test".
func Test(id, i int) (inputHex string, expected int) {
	ts := testsOf(id)
	if i < 0 || i >= len(ts) {
		panic("hub: unknown test")
	}
	return ts[i].input, ts[i].expected
}

// SelfTest runs test cases from..from+n-1 (clipped to the stored ones)
// through the engine and returns how many gave the expected class and how
// many ran. Batches keep gas bounded for big models.
func SelfTest(id, from, n int) (passed, ran int) {
	ts := testsOf(id)
	m := get(id).model
	if from < 0 {
		from = 0
	}
	if n > len(ts) {
		n = len(ts) // also keeps from+n from overflowing
	}
	for i := from; i < from+n && i < len(ts); i++ {
		if _, c := m.EvalHex(ts[i].input); c == ts[i].expected {
			passed++
		}
		ran++
	}
	return
}

// SetFee sets the per-call fee of model id in ugnot (0 = free). Only its
// creator may call it. Panics: "hub: unknown model", "hub: not the creator",
// "hub: bad fee".
func SetFee(cur realm, id int, feeUgnot int64) {
	noFunds(cur)
	owned(id, cur.Previous().Address())
	if feeUgnot < 0 || feeUgnot > MaxFee {
		panic("hub: bad fee")
	}
	fees.Set(key(id), feeUgnot)
	chain.Emit("FeeSet", "id", strconv.Itoa(id), "fee", strconv.FormatInt(feeUgnot, 10))
}

// Fee returns model id's per-call fee in ugnot.
func Fee(id int) int64 {
	get(id)
	v := fees.Get(key(id))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Uses returns how many times model id has been called through Use.
func Uses(id int) int { return count(&uses, key(id)) }

// Credit returns the prepaid ugnot of addr (a realm that calls Use).
func Credit(addr address) int64 {
	v := credit.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < 0 {
		panic("hub: send ugnot only")
	}
	return sent[0].Amount
}

// Deposit credits the ugnot sent with this call to forAddr, so the realm at
// forAddr can pay fees when it calls Use. A plain bank transfer to the hub
// earns no credit. Panics: "hub: deposit must be a direct user call",
// "hub: send ugnot only", "hub: credit limit".
func Deposit(cur realm, forAddr address) {
	if !cur.Previous().IsUserCall() {
		panic("hub: deposit must be a direct user call")
	}
	amt := sentUgnot()
	if amt <= 0 {
		panic("hub: send ugnot only")
	}
	c := Credit(forAddr)
	if amt > MaxFee*1000-c { // no overflow: credit <= the limit
		panic("hub: credit limit")
	}
	credit.Set(forAddr.String(), c+amt)
	chain.Emit("Deposit", "for", forAddr.String(), "amount", strconv.FormatInt(amt, 10))
}

// Withdraw returns amount of the caller's unused credit to the caller.
// Panics: "hub: bad amount", "hub: credit too low".
func Withdraw(cur realm, amount int64) {
	noFunds(cur)
	caller := cur.Previous().Address()
	if amount <= 0 {
		panic("hub: bad amount")
	}
	c := Credit(caller)
	if amount > c {
		panic("hub: credit too low")
	}
	setCredit(caller, c-amount)
	pay(cur, caller, amount)
	chain.Emit("Withdraw", "to", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// setCredit stores v, dropping the entry at zero so settled payers leave no state.
func setCredit(a address, v int64) {
	if v == 0 {
		credit.Remove(a.String())
		return
	}
	credit.Set(a.String(), v)
}

func pay(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// Use runs model id on inputHex as a recorded, possibly paid call and
// returns the scores and the class. The free reads (EvalHexScores, Eval)
// stay available; Use is how a realm pays a creator and shows up in the
// usage count.
//
// Payment is bound to this one call. A direct user call must send exactly
// Fee(id) ugnot (nothing for a free model). A realm caller pays from its
// credit (see Deposit). The fee goes to the creator. maxFee protects the
// caller from a fee raised after it read it.
//
// Panics: "hub: unknown model", "gm: bad input hex", "gm: bad input length",
// "hub: fee above maxFee", "hub: wrong fee", "hub: send ugnot only",
// "hub: fee not paid".
func Use(cur realm, id int, inputHex string, maxFee int64) ([]int, int) {
	e := get(id)
	if len(inputHex) != 2*e.model.InBytes() {
		panic("gm: bad input length")
	}
	scores, class := e.model.EvalHex(inputHex)
	fee := Fee(id)
	if fee > maxFee {
		panic("hub: fee above maxFee")
	}
	prev := cur.Previous()
	caller := prev.Address()
	if prev.IsUserCall() {
		if sentUgnot() != fee {
			panic("hub: wrong fee")
		}
	} else if fee > 0 {
		c := Credit(caller)
		if c < fee {
			panic("hub: fee not paid")
		}
		setCredit(caller, c-fee)
	}
	if fee > 0 {
		pay(cur, e.uploader, fee)
	}
	k := key(id)
	uses.Set(k, count(&uses, k)+1)
	chain.Emit("ModelUsed", "id", strconv.Itoa(id), "caller", caller.String(),
		"fee", strconv.FormatInt(fee, 10), "class", strconv.Itoa(class))
	return scores, class
}

// noFunds refuses ugnot attached to a call that takes none. Coins sent with a
// direct user call land in this realm, and no balance would record them.
// Calls from other realms are not affected (their coins never reach here).
// Panics: "hub: this call takes no ugnot".
func noFunds(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("hub: this call takes no ugnot")
	}
}
