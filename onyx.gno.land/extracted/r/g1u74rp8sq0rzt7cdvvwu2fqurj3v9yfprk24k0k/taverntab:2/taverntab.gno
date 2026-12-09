// Package taverntab is "Tavern Tab": one realm holding many independent
// three-party escrow deals ("tabs") on a board.
//
// State machine per deal (DESIGN.md §2.3):
//
//	CreateEscrow --> Created --Deposit--> Funded --Release--> Released (terminal)
//	                                            --Refund---> Refunded (terminal)
//
// Money rules (DESIGN.md §2.7): the deposit amount arrives only as the
// transaction's send envelope, read via unsafe.OriginSend(); Deposit and
// CreateEscrow require a direct wallet call (cur.Previous().IsUserCall())
// so an ephemeral MsgRun script can never be credited for coins it never
// sent (the B05 trap). Payouts go through the Banker and never invoke
// recipient code, so there is no re-entrancy point to guard.
// Panics abort the whole transaction and roll back every state change.
// Check order everywhere (DESIGN §2.5): envelope guards → existence →
// state → role → amount. Panic prefix is "tavern: " (DESIGN §2.6);
// the v1 prefix is retired.
package taverntab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Deal states. Explicit integers, not iota, identical numeric values to
// v1 so the frontend's state mapping survives (DESIGN.md §2.3). There is
// no Uninitialized (0) in v2: a deal either exists (state 1-4) or it
// does not (DealExists(id) == false).
const (
	Created  = 1
	Funded   = 2
	Released = 3
	Refunded = 4
)

// MAX_SCAN bounds ListOpenIDs / Render discovery (DESIGN.md §2.5, I12):
// at most 500 deals examined per list call, independent of board size.
const MAX_SCAN = 500

// Deal is one tab on the board. All money/state fields live here —
// there are no per-deal globals anywhere else in the realm.
type Deal struct {
	ID        int64
	Buyer     address
	Seller    address
	Arbiter   address
	Price     int64 // ugnot; > 0, immutable
	State     int   // 1-4, §2.3
	TotalPaid int64 // ugnot ever paid out for this deal; 0 until a payout, then exactly Price
	Title     string
}

// State (DESIGN.md §2.4). Package-level vars are auto-persisted after
// each transaction. nextID is the NEXT ID TO ASSIGN: it starts at 1
// (init sets it; amendment A12), so the first deal gets ID 1 via
// "id = nextID then nextID++" (DESIGN §2.5). DealCount() == nextID - 1.
var (
	deployer  address
	nextID    int64 // next deal ID to assign; starts at 1
	deals     map[int64]Deal
	dealIDs   []int64 // deal IDs in creation order (append-only)
	openCount int64
)

// init runs once at addpkg. It records the deployer, starts the ID
// allocator at 1 (amendment A12), and creates the deals map (a nil map
// would panic on the first assignment — amendment A13). Every other var
// is at its zero value.
func init(cur realm) {
	deployer = unsafe.OriginCaller()
	nextID = 1
	deals = make(map[int64]Deal)
}

// CreateEscrow pins a new tab to the board. Any direct EOA call; the
// caller becomes the buyer of the new deal. Check order (DESIGN §2.5):
// envelope guards → addresses → duplicates → price → title. Assigns the
// next ID (first deal: 1), stores the deal in Created, increments
// openCount, emits EscrowCreated, returns the new id. Moves no funds.
func CreateEscrow(cur realm, seller, arbiter address, price int64, title string) int64 {
	if len(unsafe.OriginSend()) != 0 {
		panic("tavern: this call does not accept payment")
	}
	if !cur.Previous().IsUserCall() {
		panic("tavern: must be a direct wallet call")
	}
	caller := cur.Previous().Address()
	if !seller.IsValid() || !arbiter.IsValid() {
		panic("tavern: invalid address")
	}
	if caller == seller || caller == arbiter || seller == arbiter {
		panic("tavern: duplicate role")
	}
	if price <= 0 {
		panic("tavern: price must be positive")
	}
	if len(title) < 1 || len(title) > 80 || strings.Contains(title, "\n") || strings.Contains(title, "\r") {
		panic("tavern: invalid title")
	}
	id := nextID
	nextID++
	deals[id] = Deal{
		ID:        id,
		Buyer:     caller,
		Seller:    seller,
		Arbiter:   arbiter,
		Price:     price,
		State:     Created,
		TotalPaid: 0,
		Title:     title,
	}
	dealIDs = append(dealIDs, id)
	openCount++
	chain.Emit("EscrowCreated",
		"id", strconv.FormatInt(id, 10),
		"buyer", caller.String(),
		"seller", seller.String(),
		"arbiter", arbiter.String(),
		"price", strconv.FormatInt(price, 10),
		"title", title)
	return id
}

// Deposit funds deal id. Buyer only, direct wallet call only, and the
// attached send envelope must be exactly price[id] ugnot — not more, not
// less. Check order (DESIGN §2.5): envelope guard → existence → state →
// role → amount. The IsUserCall guard stays first: it is a payment-envelope
// guard, not a role check (the B05 MsgRun trap, §2.7.2).
func Deposit(cur realm, id int64) {
	if !cur.Previous().IsUserCall() {
		panic("tavern: deposit must be a direct wallet call")
	}
	d, ok := deals[id]
	if !ok {
		panic("tavern: unknown deal")
	}
	if d.State != Created {
		panic("tavern: invalid state (want Created, have " + dealStateName(d.State) + ")")
	}
	if cur.Previous().Address() != d.Buyer {
		panic("tavern: only the buyer can deposit")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent.AmountOf("ugnot") != d.Price {
		panic("tavern: deposit requires exactly " + strconv.FormatInt(d.Price, 10) + " ugnot")
	}
	d.State = Funded
	deals[id] = d
	chain.Emit("Deposited",
		"id", strconv.FormatInt(id, 10),
		"buyer", d.Buyer.String(),
		"amount", strconv.FormatInt(d.Price, 10))
}

// Release pays the seller of deal id. Buyer or arbiter. CEI order: state
// flip, totalPaid and openCount first, SendCoins last. Check order
// (DESIGN §2.5): envelope guard → existence → state → role.
// SendCoins is a native bank balance move — it does not invoke recipient
// code, so the DAO-style reentrancy class is structurally absent (v1).
func Release(cur realm, id int64) {
	if len(unsafe.OriginSend()) != 0 {
		panic("tavern: this call does not accept payment")
	}
	d, ok := deals[id]
	if !ok {
		panic("tavern: unknown deal")
	}
	if d.State != Funded {
		panic("tavern: invalid state (want Funded, have " + dealStateName(d.State) + ")")
	}
	caller := cur.Previous().Address()
	if caller != d.Buyer && caller != d.Arbiter {
		panic("tavern: only the buyer or arbiter can release")
	}
	d.State = Released
	d.TotalPaid = d.Price
	deals[id] = d
	openCount--
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), d.Seller, chain.Coins{chain.NewCoin("ugnot", d.Price)})
	chain.Emit("Released",
		"id", strconv.FormatInt(id, 10),
		"seller", d.Seller.String(),
		"amount", strconv.FormatInt(d.Price, 10))
}

// Refund pays the buyer of deal id back. Arbiter only. CEI order, as in
// Release. Note the deliberate asymmetry: the buyer cannot refund — only
// the arbiter can (DESIGN.md §5.1 test 26).
func Refund(cur realm, id int64) {
	if len(unsafe.OriginSend()) != 0 {
		panic("tavern: this call does not accept payment")
	}
	d, ok := deals[id]
	if !ok {
		panic("tavern: unknown deal")
	}
	if d.State != Funded {
		panic("tavern: invalid state (want Funded, have " + dealStateName(d.State) + ")")
	}
	if cur.Previous().Address() != d.Arbiter {
		panic("tavern: only the arbiter can refund")
	}
	d.State = Refunded
	d.TotalPaid = d.Price
	deals[id] = d
	openCount--
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), d.Buyer, chain.Coins{chain.NewCoin("ugnot", d.Price)})
	chain.Emit("Refunded",
		"id", strconv.FormatInt(id, 10),
		"buyer", d.Buyer.String(),
		"amount", strconv.FormatInt(d.Price, 10))
}

func DealCount() int64 {
	return nextID - 1
}

func NextID() int64 {
	return nextID
}

func OpenCount() int64 {
	return openCount
}

func DealExists(id int64) bool {
	_, ok := deals[id]
	return ok
}

func DealBuyer(id int64) address {
	return mustDeal(id).Buyer
}

func DealSeller(id int64) address {
	return mustDeal(id).Seller
}

func DealArbiter(id int64) address {
	return mustDeal(id).Arbiter
}

func DealPrice(id int64) int64 {
	return mustDeal(id).Price
}

func DealState(id int64) int {
	return mustDeal(id).State
}

func DealStateName(id int64) string {
	return dealStateName(mustDeal(id).State)
}

func DealTotalPaid(id int64) int64 {
	return mustDeal(id).TotalPaid
}

func DealTitle(id int64) string {
	return mustDeal(id).Title
}

func Deployer() address {
	return deployer
}

// ListOpenIDs returns the open deals' IDs (Created or Funded) as a
// comma-separated decimal string, newest first (highest ID first), at most
// limit IDs, skipping the first offset matches. "" when there is nothing
// to return. Bounds (DESIGN §2.5, I12): limit 1-50, offset >= 0; examines
// at most MAX_SCAN deals per call, so the cost is O(500) worst-case,
// independent of board size. Out-of-range offset returns "" (not a panic).
func ListOpenIDs(offset, limit int64) string {
	if limit < 1 || limit > 50 {
		panic("tavern: invalid limit")
	}
	if offset < 0 {
		panic("tavern: invalid offset")
	}
	var out []string
	examined := 0
	var skipped int64
	for i := len(dealIDs) - 1; i >= 0 && examined < MAX_SCAN; i-- {
		examined++
		d := deals[dealIDs[i]]
		if d.State != Created && d.State != Funded {
			continue
		}
		if skipped < offset {
			skipped++
			continue
		}
		if int64(len(out)) >= limit {
			break
		}
		out = append(out, strconv.FormatInt(d.ID, 10))
	}
	return strings.Join(out, ",")
}

// Render returns the gnoweb page as Markdown. Read-only; never panics on
// any path, any board size, or any title. Routes: "" → board home;
// "deal/<id>" → deal detail (unknown id → "no such tab"); anything else
// → board home. The board lists at most the 20 newest open tabs.
// Titles are user input: CreateEscrow rejects \n and \r, and Render
// escapes "|" → "\|" so a title can never break Markdown structure
// (Gno security guide #10; DESIGN §2.6). The board is rendered as a
// list, not a table, so there is no table for a title to break.
func Render(path string) string {
	if strings.HasPrefix(path, "deal/") {
		return renderDeal(path[5:])
	}
	return renderBoard()
}

// priceStr renders a price as integer GNOT plus remainder ugnot
// (DESIGN §2.6, display only): "1 GNOT" for 1000000, "0 GNOT +
// 500000 ugnot" for 500000. The amount appears exactly once.
func priceStr(price int64) string {
	gnot := price / 1000000
	rem := price % 1000000
	if rem == 0 {
		return strconv.FormatInt(gnot, 10) + " GNOT"
	}
	return strconv.FormatInt(gnot, 10) + " GNOT + " + strconv.FormatInt(rem, 10) + " ugnot"
}

// renderBoard renders the board home: title, keeper, counts, and the
// newest open tabs (at most 20), each with id, title, price, state, roles.
func renderBoard() string {
	out := "# Tavern Tab\n\n" +
		"Deployer: " + deployer.String() + "\n\n" +
		"DealCount: " + strconv.FormatInt(DealCount(), 10) + " (total tabs ever pinned)\n\n" +
		"OpenCount: " + strconv.FormatInt(OpenCount(), 10) + " (tabs in Created or Funded)\n\n" +
		"Open tabs (newest first, at most 20):\n"
	shown := 0
	examined := 0
	for i := len(dealIDs) - 1; i >= 0 && examined < MAX_SCAN && shown < 20; i-- {
		examined++
		d := deals[dealIDs[i]]
		if d.State != Created && d.State != Funded {
			continue
		}
		shown++
		out += "- #" + strconv.FormatInt(d.ID, 10) + " \"" + escapeTitle(d.Title) + "\" — " +
			priceStr(d.Price) + " — " + dealStateName(d.State) +
			" — buyer " + d.Buyer.String() + " — seller " + d.Seller.String() +
			" — arbiter " + d.Arbiter.String() + "\n"
	}
	out += "\nHow to use: create a tab (CreateEscrow), deposit the exact price (Deposit), then release it to the seller (Release) or refund it to the buyer (Refund), via gnoweb Actions or gnokey.\n"
	return out
}

// renderDeal renders one tab's detail page, or "no such tab" when the id
// does not parse or does not exist. Never panics.
func renderDeal(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil || !DealExists(int64(id)) {
		return "# Tavern Tab\n\nno such tab: " + idStr + "\n\nOpen the board home to see the open tabs.\n"
	}
	d := deals[int64(id)]
	return "# Tavern Tab — Tab #" + strconv.FormatInt(d.ID, 10) + "\n\n" +
		"Title: " + escapeTitle(d.Title) + "\n\n" +
		"State: " + dealStateName(d.State) + " (" + strconv.Itoa(d.State) + ")\n\n" +
		"Price: " + priceStr(d.Price) + "\n\n" +
		"Buyer: " + d.Buyer.String() + "\n\n" +
		"Seller: " + d.Seller.String() + "\n\n" +
		"Arbiter: " + d.Arbiter.String() + "\n\n" +
		"Deployer: " + deployer.String() + "\n\n" +
		"Total paid: " + strconv.FormatInt(d.TotalPaid, 10) + " ugnot\n\n" +
		"How to use: the buyer deposits the exact price (Deposit), then the buyer or arbiter releases it to the seller (Release), or the arbiter refunds it to the buyer (Refund).\n"
}

// escapeTitle escapes the pipe character so a user-supplied title can
// never break Markdown structure. Titles cannot contain \n or \r
// (rejected by CreateEscrow), so they always stay on one line.
func escapeTitle(title string) string {
	return strings.ReplaceAll(title, "|", "\\|")
}

// mustDeal returns deal id or panics "tavern: unknown deal".
func mustDeal(id int64) Deal {
	d, ok := deals[id]
	if !ok {
		panic("tavern: unknown deal")
	}
	return d
}

// dealStateName renders a deal state as a word; "Unknown" is defensive
// (unreachable through the API — states are 1-4 by construction).
func dealStateName(state int) string {
	switch state {
	case Created:
		return "Created"
	case Funded:
		return "Funded"
	case Released:
		return "Released"
	case Refunded:
		return "Refunded"
	default:
		return "Unknown"
	}
}
