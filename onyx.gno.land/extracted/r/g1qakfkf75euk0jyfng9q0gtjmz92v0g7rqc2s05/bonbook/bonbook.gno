// Package bonbook is Bon Warung: the un-erasable neighbourhood shop tab book.
//
// Every small shop keeps a "bon book": regulars take goods today and pay
// later, on trust and a pencil. Either side can later dispute what the
// pencil said. BonBook keeps the trust and removes the dispute:
//
//   - a shop proposes a tab, the customer must accept it (two signatures,
//     neither side can invent or inflate a debt alone);
//   - a customer's credit limit grows only after tabs are repaid, and a
//     late tab freezes new credit until it is settled;
//   - repayments in ugnot are forwarded to the shop in the same call,
//     partial payments included, overpayment refunded;
//   - every state change extends a hash-chained receipt, so the book's
//     history can be audited from the Render page.
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land, Dec 2026).
// Unofficial entry; not affiliated with Gno.land or DoraHacks.
package bonbook

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	Denom = "ugnot"

	// Credit ladder, in ugnot (1 GNOT = 1_000_000 ugnot).
	BaseLimit    int64 = 1_000_000  // a stranger may owe 1 GNOT
	StepLimit    int64 = 500_000    // each settled tab adds 0.5 GNOT
	MaxLimit     int64 = 10_000_000 // hard ceiling: 10 GNOT
	MinTab       int64 = 1_000
	MaxNameRunes       = 48
	MaxItemRunes       = 80
	MinDueBlocks int64 = 100
	MaxDueBlocks int64 = 2_000_000 // ~115 days at 5s/block
	MaxShops           = 500
	MaxTabs            = 5000
	RenderRows         = 20
)

type Shop struct {
	ID        int
	Owner     address
	Name      string
	Open      bool
	Proposed  int
	Settled   int
	Late      int
	Collected int64
}

type Tab struct {
	ID        int
	ShopID    int
	Customer  address
	Item      string
	Amount    int64
	Paid      int64
	DueAt     int64  // block height
	State     string // PROPOSED, ACTIVE, LATE, SETTLED, SETTLED_LATE, CANCELLED, REJECTED
	ExpiresAt int64  // proposal must be accepted before this height
	Receipt   string
}

var (
	shops    []*Shop
	tabs     []*Tab
	receipts []string
	head     string // hash-chain head over every receipt
)

func init() {
	head = "bonbook-genesis"
}

// --- guards ---------------------------------------------------------------

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("bonbook: realm capability is not current")
	}
	return cur.Previous().Address()
}

func rejectSend() {
	if len(unsafe.OriginSend()) != 0 {
		panic("bonbook: this call takes no coins; do not attach -send")
	}
}

func cleanText(s string, maxRunes int, what string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("bonbook: " + what + " must not be empty")
	}
	if len([]rune(s)) > maxRunes {
		panic("bonbook: " + what + " is too long")
	}
	for _, r := range s {
		if r < 32 || r == '|' || r == '`' {
			panic("bonbook: " + what + " contains a forbidden character")
		}
	}
	return s
}

func mustShop(id int) *Shop {
	if id < 1 || id > len(shops) {
		panic("bonbook: no such shop")
	}
	return shops[id-1]
}

func mustTab(id int) *Tab {
	if id < 1 || id > len(tabs) {
		panic("bonbook: no such tab")
	}
	return tabs[id-1]
}

// --- receipt chain --------------------------------------------------------

func fnv(s string) string {
	var h uint64 = 1469598103934665603
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return strconv.FormatUint(h, 16)
}

func record(kind string, tabID int, detail string) string {
	entry := kind + " tab=" + strconv.Itoa(tabID) + " " + detail +
		" height=" + strconv.FormatInt(runtime.ChainHeight(), 10)
	head = fnv(head + "|" + entry)
	receipts = append(receipts, entry+" receipt="+head)
	return head
}

// --- credit ladder (pure logic, reusable by other realms) -----------------

// SettledCount counts tabs this customer fully repaid, anywhere.
func SettledCount(customer address) int {
	n := 0
	for _, t := range tabs {
		if t.Customer == customer && (t.State == "SETTLED" || t.State == "SETTLED_LATE") {
			n++
		}
	}
	return n
}

// Outstanding is what the customer currently owes on accepted tabs.
func Outstanding(customer address) int64 {
	var sum int64
	for _, t := range tabs {
		if t.Customer == customer && (t.State == "ACTIVE" || t.State == "LATE") {
			sum += t.Amount - t.Paid
		}
	}
	return sum
}

// HasLate reports whether any accepted tab is past due and unpaid.
func HasLate(customer address) bool {
	for _, t := range tabs {
		if t.Customer == customer && t.State == "LATE" {
			return true
		}
	}
	return false
}

// EffectiveSettled caps growth per shop at two settled tabs, so two
// addresses farming each other cannot inflate a limit; reputation must
// be earned across different counters.
func EffectiveSettled(customer address) int {
	perShop := map[int]int{}
	for _, t := range tabs {
		if t.Customer == customer && (t.State == "SETTLED" || t.State == "SETTLED_LATE") {
			perShop[t.ShopID]++
		}
	}
	n := 0
	for _, c := range perShop {
		if c > 2 {
			c = 2
		}
		n += c
	}
	return n
}

// CreditLimit grows only with repaid history and freezes while late.
func CreditLimit(customer address) int64 {
	if HasLate(customer) {
		return 0
	}
	limit := BaseLimit + int64(EffectiveSettled(customer))*StepLimit
	if limit > MaxLimit {
		limit = MaxLimit
	}
	return limit
}

// Headroom is how much more this customer may take on bon right now.
func Headroom(customer address) int64 {
	left := CreditLimit(customer) - Outstanding(customer)
	if left < 0 {
		return 0
	}
	return left
}

// --- shops ----------------------------------------------------------------

// OpenShop registers the caller as a shopkeeper. One open shop per owner
// keeps the board honest; closing and reopening is allowed.
func OpenShop(cur realm, name string) int {
	rejectSend()
	who := caller(cur)
	name = cleanText(name, MaxNameRunes, "shop name")
	if len(shops) >= MaxShops {
		panic("bonbook: shop board is full")
	}
	for _, s := range shops {
		if s.Owner == who && s.Open {
			panic("bonbook: you already have an open shop")
		}
	}
	shop := &Shop{ID: len(shops) + 1, Owner: who, Name: name, Open: true}
	shops = append(shops, shop)
	record("OPEN_SHOP", 0, "shop="+strconv.Itoa(shop.ID)+" name="+name)
	return shop.ID
}

func CloseShop(cur realm, shopID int) {
	rejectSend()
	who := caller(cur)
	shop := mustShop(shopID)
	if shop.Owner != who {
		panic("bonbook: only the shopkeeper can close this shop")
	}
	shop.Open = false
	record("CLOSE_SHOP", 0, "shop="+strconv.Itoa(shopID))
}

// --- tabs: two signatures -------------------------------------------------

// ProposeTab is the shopkeeper writing a line in the book. It is not a
// debt yet: the customer must AcceptTab before anything is owed.
func ProposeTab(cur realm, shopID int, customer address, item string, amount int64, dueInBlocks int64) int {
	rejectSend()
	who := caller(cur)
	shop := mustShop(shopID)
	if shop.Owner != who {
		panic("bonbook: only the shopkeeper can propose tabs for this shop")
	}
	if !shop.Open {
		panic("bonbook: shop is closed")
	}
	if customer == who {
		panic("bonbook: a shop cannot bon itself")
	}
	if string(customer) == "" {
		panic("bonbook: customer address is empty")
	}
	item = cleanText(item, MaxItemRunes, "item")
	if amount < MinTab {
		panic("bonbook: tab amount is below the minimum")
	}
	if dueInBlocks < MinDueBlocks || dueInBlocks > MaxDueBlocks {
		panic("bonbook: due window out of range")
	}
	if len(tabs) >= MaxTabs {
		panic("bonbook: tab book is full")
	}
	expires := runtime.ChainHeight() + 17280 // one day to sign
	if due := runtime.ChainHeight() + dueInBlocks; due < expires {
		expires = due
	}
	tab := &Tab{
		ID: len(tabs) + 1, ShopID: shopID, Customer: customer, Item: item,
		Amount: amount, DueAt: runtime.ChainHeight() + dueInBlocks,
		ExpiresAt: expires, State: "PROPOSED",
	}
	tab.Receipt = record("PROPOSE", tab.ID,
		"shop="+strconv.Itoa(shopID)+" customer="+string(customer)+
			" item="+item+" amount="+strconv.FormatInt(amount, 10))
	tabs = append(tabs, tab)
	shop.Proposed++
	return tab.ID
}

// AcceptTab is the customer's signature. Credit is checked here, at the
// moment the debt becomes real, not when the shop proposed it.
func AcceptTab(cur realm, tabID int) {
	rejectSend()
	who := caller(cur)
	tab := mustTab(tabID)
	if tab.Customer != who {
		panic("bonbook: only the named customer can accept this tab")
	}
	if tab.State != "PROPOSED" {
		panic("bonbook: tab is not awaiting acceptance")
	}
	if runtime.ChainHeight() > tab.ExpiresAt {
		panic("bonbook: proposal expired; ask the shop to re-propose")
	}
	if tab.Amount > Headroom(who) {
		panic("bonbook: tab exceeds your current bon limit; repay first")
	}
	tab.State = "ACTIVE"
	tab.Receipt = record("ACCEPT", tabID, "customer="+string(who))
}

// CancelTab erases nothing: a proposed tab can be withdrawn by either
// side, and the cancellation itself stays in the receipt chain.
func CancelTab(cur realm, tabID int) {
	rejectSend()
	who := caller(cur)
	tab := mustTab(tabID)
	shop := mustShop(tab.ShopID)
	if who != tab.Customer && who != shop.Owner {
		panic("bonbook: only the shop or the customer can cancel")
	}
	if tab.State != "PROPOSED" {
		panic("bonbook: accepted tabs cannot be cancelled; repay them")
	}
	tab.State = "CANCELLED"
	tab.Receipt = record("CANCEL", tabID, "by="+string(who))
}

// RejectTab lets the customer refuse a proposal with a reason that stays
// in the book, instead of silently ignoring a wrong line.
func RejectTab(cur realm, tabID int, reason string) {
	rejectSend()
	who := caller(cur)
	tab := mustTab(tabID)
	if tab.Customer != who {
		panic("bonbook: only the named customer can reject this tab")
	}
	if tab.State != "PROPOSED" {
		panic("bonbook: only a proposed tab can be rejected")
	}
	reason = cleanText(reason, MaxItemRunes, "reason")
	tab.State = "REJECTED"
	tab.Receipt = record("REJECT", tabID, "reason="+reason)
}

// VerifyReceipt checks a copied receipt against the book, so a paper
// receipt with an altered amount fails verification.
func VerifyReceipt(tabID int, receipt string) bool {
	if tabID < 1 || tabID > len(tabs) {
		return false
	}
	return tabs[tabID-1].Receipt == receipt && receipt != ""
}

// ReceiptText is the copyable paper receipt for a tab.
func ReceiptText(tabID int) string {
	t := mustTab(tabID)
	return "BON tab=" + strconv.Itoa(t.ID) + " item=" + t.Item +
		" amount=" + strconv.FormatInt(t.Amount, 10) +
		" paid=" + strconv.FormatInt(t.Paid, 10) +
		" state=" + t.State + " receipt=" + t.Receipt
}

// MarkLate is permissionless: once the due height passes, anyone may
// freeze the customer's new credit by marking the tab late.
func MarkLate(cur realm, tabID int) {
	rejectSend()
	caller(cur)
	tab := mustTab(tabID)
	if tab.State != "ACTIVE" {
		panic("bonbook: only an active tab can go late")
	}
	if runtime.ChainHeight() <= tab.DueAt {
		panic("bonbook: tab is not due yet")
	}
	tab.State = "LATE"
	mustShop(tab.ShopID).Late++
	tab.Receipt = record("LATE", tabID, "due="+strconv.FormatInt(tab.DueAt, 10))
}

// Repay settles part or all of an accepted tab. Coins attached to the
// call are forwarded to the shopkeeper in the same transaction; any
// overpayment is refunded to the customer. The realm never keeps a cut.
func Repay(cur realm, tabID int) {
	if !cur.IsCurrent() {
		panic("bonbook: realm capability is not current")
	}
	if !cur.Previous().IsUserCall() {
		panic("bonbook: repay must be a direct user call with -send")
	}
	who := cur.Previous().Address()
	tab := mustTab(tabID)
	if tab.Customer != who {
		panic("bonbook: only the customer can repay this tab")
	}
	if tab.State != "ACTIVE" && tab.State != "LATE" {
		panic("bonbook: tab is not repayable")
	}
	sent := unsafe.OriginSend().AmountOf(Denom)
	if sent <= 0 {
		panic("bonbook: attach ugnot with -send to repay")
	}
	remaining := tab.Amount - tab.Paid
	pay := sent
	if pay > remaining {
		pay = remaining
	}
	shop := mustShop(tab.ShopID)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), shop.Owner, chain.NewCoins(chain.NewCoin(Denom, pay)))
	if sent > pay {
		bk.SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin(Denom, sent-pay)))
	}
	wasLate := tab.State == "LATE"
	tab.Paid += pay
	shop.Collected += pay
	if tab.Paid >= tab.Amount {
		if wasLate {
			tab.State = "SETTLED_LATE"
		} else {
			tab.State = "SETTLED"
		}
		shop.Settled++
	}
	tab.Receipt = record("REPAY", tabID,
		"paid="+strconv.FormatInt(pay, 10)+" total="+strconv.FormatInt(tab.Paid, 10)+
			" state="+tab.State)
}

// --- read API -------------------------------------------------------------

func ShopCount() int { return len(shops) }
func TabCount() int  { return len(tabs) }
func Head() string   { return head }

func TabState(tabID int) string {
	if tabID < 1 || tabID > len(tabs) {
		return "NONE"
	}
	return tabs[tabID-1].State
}

// --- Render: the book itself ----------------------------------------------

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

func ugnot(n int64) string {
	return strconv.FormatInt(n, 10) + " ugnot"
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Bon Warung — the un-erasable bon book\n\n")
	b.WriteString("Neighbourhood shops let regulars take goods today and pay later. ")
	b.WriteString("Here both sides sign every tab, the limit grows only after repayment, ")
	b.WriteString("and a late tab freezes new credit. Nobody can erase a line.\n\n")
	b.WriteString("Receipt chain head: `" + head + "`\n\n")

	if strings.HasPrefix(path, "shop/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "shop/"))
		if err == nil && id >= 1 && id <= len(shops) {
			s := shops[id-1]
			b.WriteString("## " + s.Name + "\n\n")
			b.WriteString("- Keeper: `" + string(s.Owner) + "`\n")
			b.WriteString("- Open: " + strconv.FormatBool(s.Open) + "\n")
			b.WriteString("- Tabs proposed/settled/late: " + strconv.Itoa(s.Proposed) +
				"/" + strconv.Itoa(s.Settled) + "/" + strconv.Itoa(s.Late) + "\n")
			b.WriteString("- Collected: " + ugnot(s.Collected) + "\n\n")
			writeTabs(&b, func(t *Tab) bool { return t.ShopID == id })
			return b.String()
		}
	}
	if strings.HasPrefix(path, "tab/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tab/"))
		if err == nil && id >= 1 && id <= len(tabs) {
			t := tabs[id-1]
			b.WriteString("## Tab #" + strconv.Itoa(t.ID) + " — " + t.State + "\n\n")
			b.WriteString("- Shop: " + mustShop(t.ShopID).Name + "\n")
			b.WriteString("- Customer: `" + shortAddr(t.Customer) + "`\n")
			b.WriteString("- Item: " + t.Item + "\n")
			b.WriteString("- Amount/paid: " + ugnot(t.Amount) + " / " + ugnot(t.Paid) + "\n")
			b.WriteString("- Due at height: " + strconv.FormatInt(t.DueAt, 10) + "\n")
			b.WriteString("- Receipt: `" + t.Receipt + "`\n")
			return b.String()
		}
	}

	b.WriteString("## Shops\n\n")
	if len(shops) == 0 {
		b.WriteString("No shop has opened yet. `OpenShop(name)` writes the first page.\n\n")
	}
	for i, s := range shops {
		if i >= RenderRows {
			b.WriteString("...and " + strconv.Itoa(len(shops)-RenderRows) + " more shops.\n")
			break
		}
		b.WriteString("- [" + s.Name + "](shop/" + strconv.Itoa(s.ID) + ") — settled " +
			strconv.Itoa(s.Settled) + ", collected " + ugnot(s.Collected) + "\n")
	}
	b.WriteString("\n## Latest tabs\n\n")
	writeTabs(&b, func(t *Tab) bool { return true })
	b.WriteString("\n## How a bon works\n\n")
	b.WriteString("1. Keeper: `OpenShop(name)`, then `ProposeTab(shop, customer, item, amount, dueInBlocks)`.\n")
	b.WriteString("2. Customer: `AcceptTab(id)` — your signature. Limit starts at 1 GNOT, +0.5 per settled tab, max 10.\n")
	b.WriteString("3. Customer: `Repay(id)` with `-send <amount>ugnot` — forwarded to the keeper at once.\n")
	b.WriteString("4. Past due, anyone calls `MarkLate(id)`; new credit freezes until settled.\n")
	return b.String()
}

func writeTabs(b *strings.Builder, keep func(*Tab) bool) {
	shown := 0
	for i := len(tabs) - 1; i >= 0 && shown < RenderRows; i-- {
		t := tabs[i]
		if !keep(t) {
			continue
		}
		b.WriteString("- [Tab #" + strconv.Itoa(t.ID) + "](tab/" + strconv.Itoa(t.ID) + ") " +
			t.Item + " — " + ugnot(t.Paid) + "/" + ugnot(t.Amount) + " " + t.State + "\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("No tabs yet.\n")
	}
}
