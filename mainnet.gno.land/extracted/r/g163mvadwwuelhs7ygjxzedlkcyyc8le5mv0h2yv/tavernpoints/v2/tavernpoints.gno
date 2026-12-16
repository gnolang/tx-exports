// Package tavernpoints is the Tavern Points production realm, version 2.
//
// It is a thin wrapper: it supplies the caller's identity and the chain
// height, takes the active rules from Stiles, and delegates everything else
// to the immutable engine. Its engine fixes the two bugs of version 1, and
// it registers with Stiles as version 1's successor.
package tavernpoints

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	engine "gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2/harness"
	"gno.land/r/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles"
)

const (
	enginePath  = "gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2"
	harnessPath = "gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2/harness"
	rulesV1     = "checkin=10/cd100; quest=50/unique; cap=1000"
	minDelay    = 25 // blocks a rule change must wait: public long enough to read, short enough to demo
	prevPath    = "gno.land/r/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v1"
)

var (
	admin = deployer()
	eng   = engine.New(engine.DefaultBudget)
)

// deployer is the account that added this package. On chain the origin is
// always set during addpkg. Gno test runners load imported realms without
// one; only there (chain ID "dev") may RegisterWithStiles claim an empty admin.
func deployer() address { return unsafe.OriginCaller() }

// RegisterWithStiles registers this realm as v1's successor; v1's admin then
// confirms the link with stiles.ConfirmSuccessor.
func RegisterWithStiles(cur realm) {
	caller := cur.Previous().Address()
	if !cur.Previous().IsUserCall() {
		panic("admin only")
	}
	if admin == "" {
		if runtime.ChainID() != "dev" {
			panic("no admin: this realm was loaded without an origin caller")
		}
		admin = caller // test runners only: no origin at load time
	}
	if caller != admin {
		panic("admin only")
	}
	stiles.Register(cross(cur), admin, enginePath, harnessPath, harness.New, Ledger, rulesV1, minDelay, prevPath)
}

// Checkin earns points under the active rules.
func Checkin(cur realm) { act(cur, "checkin", "") }

// Quest earns points for completing a quest, identified by its nonce.
func Quest(cur realm, nonce string) { act(cur, "quest", nonce) }

// Claim turns unclaimed points into credits, 1:1, from the budget.
func Claim(cur realm, amount int64) {
	must(eng.Claim(cur.Previous().Address(), amount))
}

// Ledger is the read-only getter Stiles audits (LiveAudit). Returns a copy.
func Ledger(from, limit int) []rules.ActionRecord { return eng.Ledger(from, limit) }

// Admin returns the deployer, who may register and propose rule changes.
func Admin() address { return admin }

func act(cur realm, kind, nonce string) {
	rs := stiles.ActiveRules(cur.PkgPath())
	must(eng.Act(rs, cur.Previous().Address(), kind, nonce, runtime.ChainHeight()))
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// MaxPatronsShown bounds the patrons Render lists on one page.
const MaxPatronsShown = 50

// Render shows the realm's integrity status and its patrons' balances, 50 to
// a page: Render("") is the first page, Render("page/N") the Nth.
func Render(path string) string {
	self := "gno.land/r/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2"
	var b strings.Builder
	b.WriteString("# Tavern Points v2\n\n")
	b.WriteString("Integrity status: **" + stiles.StatusOf(self) + "**. " + stiles.ScopeSentence(self) + "\n\n")
	total, left := eng.Budget()
	b.WriteString("Budget: " + strconv.FormatInt(left, 10) + " of " + strconv.FormatInt(total, 10) + " credits left.\n\n")
	page := 1
	if strings.HasPrefix(path, "page/") {
		if n, err := strconv.Atoi(path[len("page/"):]); err == nil && n > 1 && n <= eng.AccountCount()/MaxPatronsShown+1 {
			page = n
		}
	}
	count := eng.AccountCount()
	from := (page - 1) * MaxPatronsShown
	if from >= count && count > 0 {
		from, page = 0, 1
	}
	b.WriteString(strconv.Itoa(count) + " patrons")
	if count > MaxPatronsShown {
		b.WriteString(", page " + strconv.Itoa(page) + " (Render(\"page/N\") shows page N)")
	}
	b.WriteString(".\n\n| Patron | Points | Credits | Claimed |\n|---|---|---|---|\n")
	for _, a := range eng.AccountsPage(from, MaxPatronsShown) {
		b.WriteString("| " + a.Actor.String() + " | " + strconv.FormatInt(a.Points, 10) + " | " +
			strconv.FormatInt(a.Credits, 10) + " | " + strconv.FormatInt(a.Claimed, 10) + " |\n")
	}
	return b.String()
}
