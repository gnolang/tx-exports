// Package wasiat is an on-chain estate: you lock GNOT, name your heirs by
// relation, optionally leave bequests (wasiyyah, at most one third) to
// people who are not heirs, and check in now and then. If you stop checking
// in, anyone can start a claim; if you still do not check in during the
// grace period, the estate is divided by the rules of fara'id (Islamic
// inheritance) and sent to every heir's address.
//
// The share engine is the importable package
// gno.land/p/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/faraid; the realm's
// calculator page works for anyone, no transaction needed.
package wasiat

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/faraid"
	"gno.land/p/nt/avl/v0"
)

const (
	Denom        = "ugnot"
	MinPing      = 10 * time.Minute
	MaxPing      = 5 * 365 * 24 * time.Hour
	MinGrace     = 10 * time.Minute
	MaxGrace     = 30 * 24 * time.Hour
	MaxBequestBp = 3333 // one third, in basis points
	MaxHeirs     = 40
	MaxBequests  = 10
	MaxMessage   = 280
)

var relations = []string{"husband", "wife", "son", "daughter", "father", "mother", "brother", "sister"}

type Status int

const (
	Active Status = iota
	Claiming
	Executed
	Closed
)

func (s Status) String() string {
	return [...]string{"active", "claim pending", "executed", "closed"}[s]
}

type Heir struct {
	Addr     address
	Relation string
	Name     string
}

type Bequest struct {
	To   address
	Bp   int
	Note string
}

type Payment struct {
	To     address
	Label  string
	Share  string // fraction of the estate after bequests, or bp of the whole
	Amount int64
}

type Estate struct {
	Owner     address
	Created   time.Time
	Balance   int64
	PingEvery time.Duration
	LastPing  time.Time
	ClaimedAt time.Time
	ClaimedBy address
	Heirs     []Heir
	Bequests  []Bequest
	Message   string
	Status    Status
	Executed  time.Time
	Paid      []Payment
}

var (
	estates  avl.Tree // owner -> *Estate
	executed []address
	totalIn  int64
)

// ---- owner actions ---------------------------------------------------------

// Open creates your estate. checkInDays is how long you may stay silent
// before a claim can start (use checkInMinutes for testing via OpenMinutes).
// Send the GNOT you want to lock (may be 0 and deposited later).
func Open(cur realm, checkInDays int, message string) {
	openEstate(0, cur, time.Duration(checkInDays)*24*time.Hour, message)
}

// OpenMinutes is Open with the check-in period in minutes (for demos and tests).
func OpenMinutes(cur realm, checkInMinutes int, message string) {
	openEstate(0, cur, time.Duration(checkInMinutes)*time.Minute, message)
}

func openEstate(_ int, rlm realm, every time.Duration, message string) {
	owner := userCaller(0, rlm)
	if estates.Has(owner.String()) {
		e := mustEstate(owner)
		if e.Status != Closed && e.Status != Executed {
			panic("you already have an estate")
		}
	}
	if every < MinPing || every > MaxPing {
		panic("check-in period must be between 10 minutes and 5 years")
	}
	checkMessage(message)
	amt := received()
	now := time.Now()
	e := &Estate{Owner: owner, Created: now, Balance: amt, PingEvery: every, LastPing: now, Message: message}
	totalIn += amt
	estates.Set(owner.String(), e)
}

// Deposit adds the GNOT you send to your estate.
func Deposit(cur realm) {
	e := ownerEstate(0, cur, true)
	amt := received()
	if amt <= 0 {
		panic("send some ugnot")
	}
	e.Balance += amt
	totalIn += amt
	e.ping()
}

// Withdraw takes GNOT back out. While you check in, the estate is yours.
func Withdraw(cur realm, amount int64) {
	e := ownerEstate(0, cur, false)
	if amount <= 0 || amount > e.Balance {
		panic("invalid amount")
	}
	e.Balance -= amount
	totalIn -= amount
	e.ping()
	send(0, cur, e.Owner, amount)
}

// CheckIn proves you are alive and cancels any pending claim.
func CheckIn(cur realm) {
	e := ownerEstate(0, cur, false)
	e.ping()
}

// AddHeir names an heir by relation: husband, wife, son, daughter, father,
// mother, brother (full) or sister (full). name is an optional label.
func AddHeir(cur realm, heir address, relation string, name string) {
	e := ownerEstate(0, cur, false)
	relation = strings.ToLower(strings.TrimSpace(relation))
	if !validRelation(relation) {
		panic("relation must be one of: " + strings.Join(relations, ", "))
	}
	if !heir.IsValid() || heir == e.Owner {
		panic("invalid heir address")
	}
	if len(name) > 40 || strings.ContainsAny(name, "\n|[]<>`") {
		panic("name: up to 40 plain characters")
	}
	if len(e.Heirs) >= MaxHeirs {
		panic("too many heirs")
	}
	for _, h := range e.Heirs {
		if h.Addr == heir {
			panic("this address is already an heir")
		}
	}
	for _, b := range e.Bequests {
		if b.To == heir {
			panic("an heir cannot also receive a bequest (la wasiyyata li warith)")
		}
	}
	e.Heirs = append(e.Heirs, Heir{heir, relation, name})
	if msg := familyOf(e).Validate(); msg != "" && msg != "no heirs" {
		e.Heirs = e.Heirs[:len(e.Heirs)-1]
		panic(msg)
	}
	if relation == "father" || relation == "mother" {
		if count(e, relation) > 1 {
			e.Heirs = e.Heirs[:len(e.Heirs)-1]
			panic("only one " + relation)
		}
	}
	e.ping()
}

// RemoveHeir removes an heir.
func RemoveHeir(cur realm, heir address) {
	e := ownerEstate(0, cur, false)
	for i, h := range e.Heirs {
		if h.Addr == heir {
			e.Heirs = append(e.Heirs[:i], e.Heirs[i+1:]...)
			e.ping()
			return
		}
	}
	panic("not an heir")
}

// SetBequest leaves `basisPoints` (1/100 of a percent) of the estate to
// someone who is not an heir. All bequests together are capped at one third
// (3333). Use 0 to remove a bequest.
func SetBequest(cur realm, to address, basisPoints int, note string) {
	e := ownerEstate(0, cur, false)
	if !to.IsValid() || to == e.Owner {
		panic("invalid address")
	}
	if len(note) > 60 || strings.ContainsAny(note, "\n|[]<>`") {
		panic("note: up to 60 plain characters")
	}
	for _, h := range e.Heirs {
		if h.Addr == to {
			panic("an heir cannot also receive a bequest (la wasiyyata li warith)")
		}
	}
	var keep []Bequest
	total := 0
	for _, b := range e.Bequests {
		if b.To != to {
			keep = append(keep, b)
			total += b.Bp
		}
	}
	if basisPoints < 0 {
		panic("negative bequest")
	}
	if basisPoints > 0 {
		if total+basisPoints > MaxBequestBp {
			panic("bequests cannot exceed one third of the estate (3333 basis points)")
		}
		if len(keep) >= MaxBequests {
			panic("too many bequests")
		}
		keep = append(keep, Bequest{to, basisPoints, note})
	}
	e.Bequests = keep
	e.ping()
}

// SetMessage sets the public message shown on your estate page.
func SetMessage(cur realm, message string) {
	e := ownerEstate(0, cur, false)
	checkMessage(message)
	e.Message = message
	e.ping()
}

// Close returns everything to you and closes the estate.
func Close(cur realm) {
	e := ownerEstate(0, cur, false)
	amt := e.Balance
	e.Balance = 0
	totalIn -= amt
	e.Status = Closed
	send(0, cur, e.Owner, amt)
}

// ---- anyone ----------------------------------------------------------------

// Claim starts the grace period on an estate whose owner has been silent
// longer than their check-in period. The owner can still cancel it with CheckIn.
func Claim(cur realm, owner address) {
	caller := cur.Previous().Address()
	e := mustEstate(owner)
	if e.Status != Active {
		panic("estate is not active")
	}
	if time.Now().Before(e.LastPing.Add(e.PingEvery)) {
		panic("the owner checked in recently; claim opens at " + stamp(e.LastPing.Add(e.PingEvery)))
	}
	if len(e.Heirs) == 0 && len(e.Bequests) == 0 {
		panic("estate has no heirs")
	}
	e.Status = Claiming
	e.ClaimedAt = time.Now()
	e.ClaimedBy = caller
}

// Execute divides the estate once the grace period of a claim has passed.
func Execute(cur realm, owner address) {
	e := mustEstate(owner)
	if e.Status != Claiming {
		panic("no claim pending: call Claim first")
	}
	if time.Now().Before(e.ClaimedAt.Add(e.Grace())) {
		panic("grace period runs until " + stamp(e.ClaimedAt.Add(e.Grace())))
	}
	pays := Plan(e)
	var sent int64
	for _, p := range pays {
		sent += p.Amount
	}
	if sent > e.Balance {
		panic("internal: plan exceeds balance")
	}
	e.Paid = pays
	e.Status = Executed
	e.Executed = time.Now()
	totalIn -= e.Balance
	e.Balance = 0
	executed = append(executed, owner)
	for _, p := range pays {
		send(0, cur, p.To, p.Amount)
	}
}

// ---- reads -----------------------------------------------------------------

// Grace is how long a claim waits for the owner before execution:
// a quarter of the check-in period, between 10 minutes and 30 days.
func (e *Estate) Grace() time.Duration {
	g := e.PingEvery / 4
	if g < MinGrace {
		g = MinGrace
	}
	if g > MaxGrace {
		g = MaxGrace
	}
	return g
}

// Plan returns who would receive what if the estate were divided now.
func Plan(e *Estate) []Payment {
	var out []Payment
	bal := e.Balance
	var bequeathed int64
	for _, b := range e.Bequests {
		amt := bal * int64(b.Bp) / 10000
		bequeathed += amt
		label := "bequest"
		if b.Note != "" {
			label += ": " + b.Note
		}
		out = append(out, Payment{To: b.To, Label: label, Share: bpString(b.Bp) + " of the estate", Amount: amt})
	}
	rest := bal - bequeathed
	if len(e.Heirs) == 0 {
		if rest > 0 && len(out) > 0 {
			// no heirs named: what is left goes back to the bequests pro rata
			out[0].Amount += rest
		}
		return out
	}
	res := faraid.Compute(familyOf(e))
	start := len(out)
	var given int64
	for _, h := range e.Heirs {
		each := eachOf(res, h.Relation)
		amt := each.Of(rest)
		given += amt
		label := h.Relation
		if h.Name != "" {
			label += " (" + h.Name + ")"
		}
		sh := each.String()
		if bequeathed > 0 {
			sh += " of the rest"
		}
		out = append(out, Payment{To: h.Addr, Label: label, Share: sh, Amount: amt})
	}
	// rounding dust goes to the first heir
	if dust := rest - given; dust > 0 && len(out) > start {
		out[start].Amount += dust
	}
	return out
}

// GetEstate returns an owner's estate, or nil.
func GetEstate(owner address) *Estate {
	v := estates.Get(owner.String())
	if v == nil {
		return nil
	}
	return v.(*Estate)
}

// ---- internals -------------------------------------------------------------

func (e *Estate) ping() {
	e.LastPing = time.Now()
	if e.Status == Claiming {
		e.Status = Active
		e.ClaimedAt = time.Time{}
		e.ClaimedBy = address("")
	}
}

func familyOf(e *Estate) faraid.Family {
	var f faraid.Family
	for _, h := range e.Heirs {
		switch h.Relation {
		case "husband":
			f.Husband = true
		case "wife":
			f.Wives++
		case "son":
			f.Sons++
		case "daughter":
			f.Daughters++
		case "father":
			f.Father = true
		case "mother":
			f.Mother = true
		case "brother":
			f.Brothers++
		case "sister":
			f.Sisters++
		}
	}
	if count(e, "husband") > 1 {
		panic("only one husband")
	}
	return f
}

func eachOf(r faraid.Result, rel string) faraid.Frac {
	for _, s := range r.Shares {
		if s.Relation == rel {
			return s.Each
		}
	}
	return faraid.F(0, 1)
}

func count(e *Estate, rel string) int {
	n := 0
	for _, h := range e.Heirs {
		if h.Relation == rel {
			n++
		}
	}
	return n
}

func validRelation(r string) bool {
	for _, x := range relations {
		if x == r {
			return true
		}
	}
	return false
}

func checkMessage(m string) {
	if len(m) > MaxMessage || strings.ContainsAny(m, "<>`") {
		panic("message: up to 280 characters, no < > `")
	}
}

func ownerEstate(_ int, rlm realm, payable bool) *Estate {
	var owner address
	if payable {
		owner = userCaller(0, rlm)
	} else {
		owner = rlm.Previous().Address()
	}
	e := GetEstate(owner)
	if e == nil {
		panic("you have no estate: call Open first")
	}
	if e.Status == Executed || e.Status == Closed {
		panic("estate is " + e.Status.String())
	}
	return e
}

func mustEstate(owner address) *Estate {
	e := GetEstate(owner)
	if e == nil {
		panic("estate not found")
	}
	return e
}

func userCaller(_ int, rlm realm) address {
	prev := rlm.Previous()
	if !prev.IsUserCall() {
		panic("call this function directly from your account")
	}
	return prev.Address()
}

func received() int64 {
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != Denom {
			panic("only ugnot is accepted")
		}
		amt += c.Amount
	}
	return amt
}

func send(_ int, rlm realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.Coins{{Denom, amt}})
}
