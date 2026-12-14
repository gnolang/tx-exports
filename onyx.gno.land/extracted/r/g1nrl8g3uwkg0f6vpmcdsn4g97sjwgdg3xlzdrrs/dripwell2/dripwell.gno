// Package dripwell implements Dripwell: scheduled micro-drips of GNOT.
//
// A funder locks GNOT into a drip; named recipients (or anyone, on an open
// drip) claim a fixed amount once per interval until the pool runs dry.
// Every rule — amount, interval, recipient list, remaining pool, next claim
// time — lives on-chain and is readable by humans (Render) and agents
// (Claimable / DripInfo queries) alike.
//
// Built for the Gnome Tavern hackathon (DoraHacks x Gno.land), Dec 2026.
package dripwell2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// claimRecord tracks one recipient's claim history inside a drip.
type claimRecord struct {
	addr      address
	lastClaim int64 // unix seconds, 0 = never
	count     int64
}

// Drip is one funded micro-drip schedule.
type Drip struct {
	id             int
	title          string
	funder         address
	amountPerClaim int64 // ugnot
	intervalSecs   int64
	open           bool // anyone may claim
	recipients     []address
	maxClaims      int64 // per recipient, 0 = unlimited
	pool           int64 // ugnot remaining
	totalClaimed   int64 // ugnot paid out
	claimCount     int64 // number of claims paid
	paused         bool
	closed         bool // remainder withdrawn / pool exhausted and closed
	createdAt      int64
	records        []claimRecord
}

var (
	drips  []*Drip
	nextID int = 1
)

// CreateDrip creates and funds a new drip. Attach GNOT with -send; the full
// attached ugnot amount becomes the pool. The pool must cover at least one
// full round (amountPerClaim x recipients, or 1 claim for an open drip).
// recipients may be empty only when open is true. maxClaims 0 = unlimited.
// Returns the new drip ID.
func CreateDrip(cur realm, title string, amountPerClaim int64, intervalSecs int64, open bool, recipients []address, maxClaims int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if strings.TrimSpace(title) == "" {
		panic("title required")
	}
	if amountPerClaim <= 0 {
		panic("amountPerClaim must be positive")
	}
	if intervalSecs <= 0 {
		panic("intervalSecs must be positive")
	}
	if maxClaims < 0 {
		panic("maxClaims cannot be negative")
	}
	if !open && len(recipients) == 0 {
		panic("closed drip needs at least one recipient")
	}
	// Reject duplicate recipients so a round cannot be double-counted.
	for i := 0; i < len(recipients); i++ {
		for j := i + 1; j < len(recipients); j++ {
			if recipients[i] == recipients[j] {
				panic("duplicate recipient")
			}
		}
	}
	sent := unsafe.OriginSend()
	pool := sent.AmountOf("ugnot")
	if pool <= 0 {
		panic("attach ugnot to fund the drip")
	}
	round := amountPerClaim
	if !open {
		round = amountPerClaim * int64(len(recipients))
	}
	if pool < round {
		panic("pool must cover at least one full round")
	}
	// Refund any non-ugnot coins sent by mistake.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, c := range sent {
		if c.Denom != "ugnot" && c.Amount > 0 {
			b.SendCoins(cur.Address(), cur.Previous().Address(), chain.Coins{c})
		}
	}
	d := &Drip{
		id:             nextID,
		title:          title,
		funder:         cur.Previous().Address(),
		amountPerClaim: amountPerClaim,
		intervalSecs:   intervalSecs,
		open:           open,
		recipients:     recipients,
		maxClaims:      maxClaims,
		pool:           pool,
		createdAt:      time.Now().Unix(),
	}
	drips = append(drips, d)
	nextID++
	return d.id
}

// CreateDripString is CreateDrip with recipients as a comma-separated
// string of g1 addresses ("" for none, e.g. an open drip). This is the
// entry point for `gnokey maketx call`: MsgCall argument conversion only
// supports primitive types and []byte, so a []address argument panics
// on-chain with "unexpected slice type in contract arg" (observed live
// on Onyx, 2026-12-13, against the first deployment). Same pattern as
// upstream disperse's DisperseUgnotString.
func CreateDripString(cur realm, title string, amountPerClaim int64, intervalSecs int64, open bool, recipients string, maxClaims int64) int {
	var parsed []address
	if strings.TrimSpace(recipients) != "" {
		for _, s := range strings.Split(recipients, ",") {
			addr := address(strings.TrimSpace(s))
			if !addr.IsValid() {
				panic("invalid recipient address: " + s)
			}
			parsed = append(parsed, addr)
		}
	}
	return CreateDrip(cur, title, amountPerClaim, intervalSecs, open, parsed, maxClaims)
}

// Claim pays the caller one amountPerClaim from drip id, enforcing
// recipient eligibility, per-recipient cooldown and maxClaims.
func Claim(cur realm, id int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	d := mustDrip(id)
	caller := cur.Previous().Address()
	ok, reason := claimable(d, caller, time.Now().Unix())
	if !ok {
		panic(reason)
	}
	d.pool -= d.amountPerClaim
	d.totalClaimed += d.amountPerClaim
	d.claimCount++
	rec := d.recordFor(caller)
	rec.lastClaim = time.Now().Unix()
	rec.count++
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: d.amountPerClaim}})
	return d.amountPerClaim
}

// Pause halts claims on a drip. Funder only.
func Pause(cur realm, id int) {
	d := mustDrip(id)
	mustFunder(cur, d)
	if d.closed {
		panic("drip is closed")
	}
	d.paused = true
}

// Resume re-enables claims on a paused drip. Funder only.
func Resume(cur realm, id int) {
	d := mustDrip(id)
	mustFunder(cur, d)
	if d.closed {
		panic("drip is closed")
	}
	d.paused = false
}

// WithdrawRemainder returns the remaining pool to the funder and closes the
// drip. Funder only, and only while paused or when the pool can no longer
// pay a single claim — a funder cannot yank funds out from under recipients
// mid-schedule without pausing first (which is visible on-chain).
func WithdrawRemainder(cur realm, id int) int64 {
	d := mustDrip(id)
	mustFunder(cur, d)
	if d.closed {
		panic("drip is closed")
	}
	if !d.paused && d.pool >= d.amountPerClaim {
		panic("pause the drip before withdrawing the remainder")
	}
	amt := d.pool
	d.pool = 0
	d.closed = true
	d.paused = false
	if amt > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), d.funder, chain.Coins{{Denom: "ugnot", Amount: amt}})
	}
	return amt
}

// Claimable reports whether addr may claim from drip id right now, and why
// not when it may not. Agent/UI query; never panics for a bad id.
func Claimable(id int, addr address) (bool, string) {
	d := findDrip(id)
	if d == nil {
		return false, "no such drip"
	}
	return claimable(d, addr, time.Now().Unix())
}

// NextClaimAt returns the unix time addr may next claim from drip id
// (0 = may claim now or never eligible; check Claimable for the reason).
func NextClaimAt(id int, addr address) int64 {
	d := findDrip(id)
	if d == nil {
		return 0
	}
	rec := d.findRecord(addr)
	if rec == nil || rec.lastClaim == 0 {
		return 0
	}
	next := rec.lastClaim + d.intervalSecs
	if next <= time.Now().Unix() {
		return 0
	}
	return next
}

// DripCount returns how many drips have been created.
func DripCount() int { return len(drips) }

// DripInfo returns a machine-readable summary of one drip.
func DripInfo(id int) string {
	d := findDrip(id)
	if d == nil {
		return "no such drip"
	}
	return d.summary()
}

func claimable(d *Drip, addr address, now int64) (bool, string) {
	if d.closed {
		return false, "drip is closed"
	}
	if d.paused {
		return false, "drip is paused"
	}
	if !d.open && !d.isRecipient(addr) {
		return false, "not a recipient of this drip"
	}
	if d.pool < d.amountPerClaim {
		return false, "pool exhausted"
	}
	rec := d.findRecord(addr)
	if rec != nil {
		if d.maxClaims > 0 && rec.count >= d.maxClaims {
			return false, "max claims reached"
		}
		if rec.lastClaim > 0 && now < rec.lastClaim+d.intervalSecs {
			return false, "cooldown: next claim at " + strconv.FormatInt(rec.lastClaim+d.intervalSecs, 10)
		}
	}
	return true, "claimable"
}

func (d *Drip) isRecipient(addr address) bool {
	for _, r := range d.recipients {
		if r == addr {
			return true
		}
	}
	return false
}

func (d *Drip) findRecord(addr address) *claimRecord {
	for i := range d.records {
		if d.records[i].addr == addr {
			return &d.records[i]
		}
	}
	return nil
}

func (d *Drip) recordFor(addr address) *claimRecord {
	if rec := d.findRecord(addr); rec != nil {
		return rec
	}
	d.records = append(d.records, claimRecord{addr: addr})
	return &d.records[len(d.records)-1]
}

func findDrip(id int) *Drip {
	for _, d := range drips {
		if d.id == id {
			return d
		}
	}
	return nil
}

func mustDrip(id int) *Drip {
	d := findDrip(id)
	if d == nil {
		panic("no such drip")
	}
	return d
}

func mustFunder(cur realm, d *Drip) {
	if cur.Previous().Address() != d.funder {
		panic("only the funder may do this")
	}
}

func (d *Drip) status() string {
	if d.closed {
		return "closed"
	}
	if d.paused {
		return "paused"
	}
	if d.pool < d.amountPerClaim {
		return "exhausted"
	}
	return "active"
}

func (d *Drip) summary() string {
	kind := "closed-list"
	if d.open {
		kind = "open"
	}
	var sb strings.Builder
	sb.WriteString("id: " + strconv.Itoa(d.id) + "\n")
	sb.WriteString("title: " + d.title + "\n")
	sb.WriteString("status: " + d.status() + "\n")
	sb.WriteString("kind: " + kind + "\n")
	sb.WriteString("funder: " + string(d.funder) + "\n")
	sb.WriteString("amountPerClaim: " + strconv.FormatInt(d.amountPerClaim, 10) + "ugnot\n")
	sb.WriteString("intervalSecs: " + strconv.FormatInt(d.intervalSecs, 10) + "\n")
	sb.WriteString("pool: " + strconv.FormatInt(d.pool, 10) + "ugnot\n")
	sb.WriteString("totalClaimed: " + strconv.FormatInt(d.totalClaimed, 10) + "ugnot\n")
	sb.WriteString("claimsPaid: " + strconv.FormatInt(d.claimCount, 10) + "\n")
	sb.WriteString("maxClaimsPerRecipient: " + strconv.FormatInt(d.maxClaims, 10) + "\n")
	sb.WriteString("recipients: " + strconv.Itoa(len(d.recipients)) + "\n")
	for _, r := range d.recipients {
		sb.WriteString("- " + string(r) + "\n")
	}
	return sb.String()
}

// Render serves the drip list (path "") or one drip's detail (path "<id>").
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(strings.Trim(path, "/"))
		if err != nil {
			return "# Dripwell\n\nUnknown path. Try the drip list.\n"
		}
		d := findDrip(id)
		if d == nil {
			return "# Dripwell\n\nNo drip #" + strconv.Itoa(id) + ".\n"
		}
		var sb strings.Builder
		sb.WriteString("# Drip #" + strconv.Itoa(d.id) + " — " + d.title + "\n\n")
		sb.WriteString("```\n" + d.summary() + "```\n\n")
		sb.WriteString("Claim with `Claim(" + strconv.Itoa(d.id) + ")` from the Actions tab, or check `Claimable(" + strconv.Itoa(d.id) + ", yourAddress)` first.\n")
		return sb.String()
	}
	var sb strings.Builder
	sb.WriteString("# Dripwell\n\n")
	sb.WriteString("Scheduled micro-drips of GNOT. A funder locks GNOT into a drip; recipients claim a fixed amount once per interval until the pool runs dry. Every rule is on-chain.\n\n")
	if len(drips) == 0 {
		sb.WriteString("No drips yet. Create the first with `CreateDrip` (attach GNOT).\n")
		return sb.String()
	}
	sb.WriteString("| # | Title | Status | Per claim | Interval (s) | Pool left | Claims paid |\n")
	sb.WriteString("|---|-------|--------|-----------|--------------|-----------|-------------|\n")
	for _, d := range drips {
		sb.WriteString("| " + strconv.Itoa(d.id) + " | " + d.title + " | " + d.status() +
			" | " + strconv.FormatInt(d.amountPerClaim, 10) + "ugnot" +
			" | " + strconv.FormatInt(d.intervalSecs, 10) +
			" | " + strconv.FormatInt(d.pool, 10) + "ugnot" +
			" | " + strconv.FormatInt(d.claimCount, 10) + " |\n")
	}
	sb.WriteString("\nOpen a drip by its number for detail, or use the Actions tab to create / claim.\n")
	return sb.String()
}
