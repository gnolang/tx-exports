// Package ledgerline is an on-chain credit book for market traders.
//
// A trader opens a shop and records what each customer takes on credit and
// what they pay back. A customer who links a wallet can confirm or dispute
// every entry, so the book is no longer one person's word against another's.
// Confirmed repayments add up to a portable credit history for people who
// have no bank record.
package ledgerline

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// EntryKind says which way money moves.
type EntryKind int

const (
	Credit  EntryKind = iota // customer took goods now, pays later
	Payment                  // customer paid some of what they owe
)

// Status tracks whether the customer agrees with an entry.
type Status int

const (
	Pending   Status = iota // recorded by the trader, not yet acknowledged
	Confirmed               // the customer's wallet agreed
	Disputed                // the customer's wallet disagreed
	Cancelled               // the trader withdrew it
)

const (
	maxNameLen   = 64
	maxNoteLen   = 140
	maxHandleLen = 32
	maxAmount    = int64(1_000_000_000_000)
	maxClerks    = 5
)

type Entry struct {
	ID       uint64
	Shop     address
	Customer string // customer handle within the shop
	Kind     EntryKind
	Amount   int64
	Note     string
	Status   Status
	Reason   string // dispute reason
	At       time.Time
	Via      address // clerk that recorded it; empty if the shop did
}

type Customer struct {
	Handle  string
	Name    string
	Wallet  address // empty until linked
	Entries []uint64
}

type Shop struct {
	Owner     address
	Name      string
	Currency  string
	Opened    time.Time
	Customers *avl.Tree // handle -> *Customer
	Entries   []uint64
	Clerks    *avl.Tree // clerk address -> true
}

var (
	shops   = avl.NewTree() // owner address -> *Shop
	entries = avl.NewTree() // entryKey(id) -> *Entry
	wallets = avl.NewTree() // wallet address -> *avl.Tree of "shop/handle" -> true
	lastID  uint64
)

// ---------------------------------------------------------------------------
// Trader actions. The caller's address is the shop.

// OpenShop creates a credit book for the caller. Currency is a short code
// such as NGN, GHS or KES.
func OpenShop(cur realm, name, currency string) {
	owner := cur.Previous().Address()
	if shops.Has(owner.String()) {
		panic("shop already open")
	}
	name = mustText("name", name, maxNameLen)
	if currency == "" {
		currency = "NGN"
	}
	if len(currency) > 5 || !isUpperAlpha(currency) {
		panic("currency must be a short code like NGN")
	}
	shops.Set(owner.String(), &Shop{
		Owner:     owner,
		Name:      name,
		Currency:  currency,
		Opened:    time.Now(),
		Customers: avl.NewTree(),
		Clerks:    avl.NewTree(),
	})
	chain.Emit("ShopOpened", "shop", owner.String(), "name", name)
}

// RenameShop changes the caller's shop name.
func RenameShop(cur realm, name string) {
	shop := mustShop(cur.Previous().Address())
	shop.Name = mustText("name", name, maxNameLen)
}

// AddCustomer adds someone to the caller's book. handle is a short id such
// as "mama-ngozi"; wallet may be empty and linked later.
func AddCustomer(cur realm, handle, name, wallet string) {
	addCustomer(mustShop(cur.Previous().Address()), handle, name, wallet)
}

func addCustomer(shop *Shop, handle, name, wallet string) {
	handle = mustHandle(handle)
	if shop.Customers.Has(handle) {
		panic("customer already exists")
	}
	c := &Customer{Handle: handle, Name: mustText("name", name, maxNameLen)}
	if wallet != "" {
		checkWallet(shop, wallet) // validate before any state changes
	}
	shop.Customers.Set(handle, c)
	if wallet != "" {
		linkWallet(shop, c, wallet)
	}
	chain.Emit("CustomerAdded", "shop", shop.Owner.String(), "customer", handle)
}

// LinkWallet attaches a customer's wallet so they can confirm entries.
func LinkWallet(cur realm, handle, wallet string) {
	shop := mustShop(cur.Previous().Address())
	c := mustCustomer(shop, handle)
	if c.Wallet != "" {
		panic("wallet already linked")
	}
	linkWallet(shop, c, wallet)
}

// RecordCredit notes that a customer took goods worth amount on credit.
// It returns the new entry id.
func RecordCredit(cur realm, handle string, amount int64, note string) uint64 {
	return record(cur.Previous().Address(), "", handle, Credit, amount, note)
}

// RecordPayment notes that a customer paid back amount.
func RecordPayment(cur realm, handle string, amount int64, note string) uint64 {
	return record(cur.Previous().Address(), "", handle, Payment, amount, note)
}

// CancelEntry withdraws a mistaken entry. Only the shop that wrote it can.
func CancelEntry(cur realm, id uint64) {
	e := mustEntry(id)
	if e.Shop != cur.Previous().Address() {
		panic("only the shop can cancel its entries")
	}
	if e.Status == Cancelled {
		panic("entry already cancelled")
	}
	e.Status = Cancelled
	chain.Emit("EntryCancelled", "id", idStr(id))
}

// ---------------------------------------------------------------------------
// Clerks. A shop can let another address keep its book for it, such as the
// OjaLine phone agent that records what a trader says on a call. A clerk can
// add customers and record credits and payments, and nothing else: it cannot
// link wallets, cancel entries, or confirm or dispute for a customer. Every
// entry a clerk writes carries its address, and the shop can revoke it at
// any time.

// AuthorizeClerk lets clerk record entries in the caller's shop.
func AuthorizeClerk(cur realm, clerk string) {
	shop := mustShop(cur.Previous().Address())
	c := address(clerk)
	if !c.IsValid() {
		panic("invalid clerk address")
	}
	if c == shop.Owner {
		panic("a shop cannot be its own clerk")
	}
	if shop.Clerks.Has(c.String()) {
		panic("already a clerk")
	}
	if shop.Clerks.Size() >= maxClerks {
		panic("too many clerks; revoke one first")
	}
	if isCustomerWallet(shop, c) {
		panic("a customer's wallet cannot be a clerk")
	}
	shop.Clerks.Set(c.String(), true)
	chain.Emit("ClerkAuthorized", "shop", shop.Owner.String(), "clerk", c.String())
}

// RevokeClerk stops clerk from recording in the caller's shop.
func RevokeClerk(cur realm, clerk string) {
	shop := mustShop(cur.Previous().Address())
	if _, removed := shop.Clerks.Remove(clerk); !removed {
		panic("not a clerk")
	}
	chain.Emit("ClerkRevoked", "shop", shop.Owner.String(), "clerk", clerk)
}

// ClerkAddCustomer adds a customer to shop on its behalf. Wallets can only
// be linked by the shop itself.
func ClerkAddCustomer(cur realm, shop, handle, name string) {
	s := mustClerkShop(shop, cur.Previous().Address())
	addCustomer(s, handle, name, "")
}

// ClerkRecordCredit records a credit in shop on its behalf.
func ClerkRecordCredit(cur realm, shop, handle string, amount int64, note string) uint64 {
	clerk := cur.Previous().Address()
	s := mustClerkShop(shop, clerk)
	return record(s.Owner, clerk, handle, Credit, amount, note)
}

// ClerkRecordPayment records a payment in shop on its behalf.
func ClerkRecordPayment(cur realm, shop, handle string, amount int64, note string) uint64 {
	clerk := cur.Previous().Address()
	s := mustClerkShop(shop, clerk)
	return record(s.Owner, clerk, handle, Payment, amount, note)
}

// IsClerk reports whether clerk may record in shop's book.
func IsClerk(shop, clerk address) bool {
	s := getShop(shop)
	return s != nil && s.Clerks.Has(clerk.String())
}

// ---------------------------------------------------------------------------
// Customer actions. The caller must be the wallet linked to the entry's
// customer.

// ConfirmEntry is the customer agreeing that an entry is right.
func ConfirmEntry(cur realm, id uint64) {
	e := mustCustomerEntry(cur.Previous().Address(), id)
	e.Status = Confirmed
	e.Reason = ""
	chain.Emit("EntryConfirmed", "id", idStr(id))
}

// DisputeEntry is the customer saying an entry is wrong. Disputed entries
// stop counting toward the balance until the shop cancels or re-records them.
func DisputeEntry(cur realm, id uint64, reason string) {
	e := mustCustomerEntry(cur.Previous().Address(), id)
	e.Status = Disputed
	e.Reason = mustText("reason", reason, maxNoteLen)
	chain.Emit("EntryDisputed", "id", idStr(id))
}

// ---------------------------------------------------------------------------
// Read-only helpers, callable with vm/qeval or from other realms.

// Balance is what a customer still owes a shop: credits minus payments,
// leaving out disputed and cancelled entries.
func Balance(shop address, handle string) int64 {
	s := getShop(shop)
	if s == nil {
		return 0
	}
	v, ok := s.Customers.Get(handle).(*Customer)
	if !ok || v == nil {
		return 0
	}
	return customerTotals(v).Owed
}

// ShopInfo returns "name<TAB>currency" for shop, or "" if it has none.
// Meant for agents such as OjaLine, through vm/qeval.
func ShopInfo(shop address) string {
	s := getShop(shop)
	if s == nil {
		return ""
	}
	return oneLine(s.Name) + "\t" + s.Currency
}

// CustomerList returns one line per customer of shop:
// "handle<TAB>name<TAB>owed<TAB>repaid<TAB>pending".
func CustomerList(shop address) string {
	s := getShop(shop)
	if s == nil {
		return ""
	}
	out := ""
	s.Customers.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Customer)
		t := customerTotals(c)
		out += c.Handle + "\t" + oneLine(c.Name) + "\t" + strconv.FormatInt(t.Owed, 10) + "\t" +
			strconv.FormatInt(t.Repaid, 10) + "\t" + strconv.Itoa(t.Pending) + "\n"
		return false
	})
	return out
}

// RecentEntries returns shop's last n entries, newest first, one per line:
// "id<TAB>customer<TAB>credit|payment<TAB>amount<TAB>status<TAB>note".
func RecentEntries(shop address, n int) string {
	s := getShop(shop)
	if s == nil {
		return ""
	}
	out := ""
	for i := len(s.Entries) - 1; i >= 0 && n > 0; i-- {
		e := getEntry(s.Entries[i])
		kind := "credit"
		if e.Kind == Payment {
			kind = "payment"
		}
		status := "pending"
		switch e.Status {
		case Confirmed:
			status = "confirmed"
		case Disputed:
			status = "disputed"
		case Cancelled:
			status = "cancelled"
		}
		out += idStr(e.ID) + "\t" + e.Customer + "\t" + kind + "\t" + strconv.FormatInt(e.Amount, 10) + "\t" +
			status + "\t" + oneLine(e.Note) + "\n"
		n--
	}
	return out
}

// oneLine keeps tabs and newlines out of the line formats above.
func oneLine(s string) string {
	b := []byte(s)
	for i := range b {
		if b[i] == '\t' || b[i] == '\n' || b[i] == '\r' {
			b[i] = ' '
		}
	}
	return string(b)
}

// History summarizes a wallet's record across every shop that links it.
type History struct {
	Shops     int
	Borrowed  int64 // credits the wallet confirmed
	Repaid    int64 // payments not disputed or cancelled
	Owed      int64
	Confirmed int
	Disputed  int
	Pending   int
}

// CreditHistory returns the record of a wallet across all shops.
func CreditHistory(wallet address) History {
	var h History
	links, ok := wallets.Get(wallet.String()).(*avl.Tree)
	if !ok || links == nil {
		return h
	}
	links.Iterate("", "", func(key string, _ any) bool {
		c := customerByLink(key)
		if c == nil {
			return false
		}
		h.Shops++
		t := customerTotals(c)
		h.Borrowed += t.ConfirmedCredit
		h.Repaid += t.Repaid
		h.Owed += t.Owed
		h.Confirmed += t.Confirmed
		h.Disputed += t.Disputed
		h.Pending += t.Pending
		return false
	})
	return h
}

// ---------------------------------------------------------------------------
// internals

type totals struct {
	Owed            int64
	Credit          int64
	ConfirmedCredit int64
	Repaid          int64
	Confirmed       int
	Disputed        int
	Pending         int
}

func customerTotals(c *Customer) totals {
	var t totals
	for _, id := range c.Entries {
		e := getEntry(id)
		switch e.Status {
		case Cancelled:
			continue
		case Disputed:
			t.Disputed++
			continue
		case Confirmed:
			t.Confirmed++
		case Pending:
			t.Pending++
		}
		if e.Kind == Credit {
			t.Credit += e.Amount
			t.Owed += e.Amount
			if e.Status == Confirmed {
				t.ConfirmedCredit += e.Amount
			}
		} else {
			t.Repaid += e.Amount
			t.Owed -= e.Amount
		}
	}
	return t
}

func record(owner, via address, handle string, kind EntryKind, amount int64, note string) uint64 {
	shop := mustShop(owner)
	c := mustCustomer(shop, handle)
	if amount <= 0 || amount > maxAmount {
		panic("amount must be positive")
	}
	if len(note) > maxNoteLen {
		panic("note too long")
	}
	if kind == Payment {
		owed := customerTotals(c).Owed
		if amount > owed {
			panic("payment is more than the customer owes")
		}
	}
	lastID++
	id := lastID
	entries.Set(entryKey(id), &Entry{
		ID:       id,
		Shop:     owner,
		Customer: c.Handle,
		Kind:     kind,
		Amount:   amount,
		Note:     note,
		Status:   Pending,
		At:       time.Now(),
		Via:      via,
	})
	c.Entries = append(c.Entries, id)
	shop.Entries = append(shop.Entries, id)
	ev := "CreditRecorded"
	if kind == Payment {
		ev = "PaymentRecorded"
	}
	chain.Emit(ev,
		"id", idStr(id),
		"shop", owner.String(),
		"customer", c.Handle,
		"amount", strconv.FormatInt(amount, 10),
		"via", via.String(),
	)
	return id
}

func checkWallet(shop *Shop, wallet string) address {
	w := address(wallet)
	if !w.IsValid() {
		panic("invalid wallet address")
	}
	if w == shop.Owner {
		panic("a shop cannot be its own customer")
	}
	if shop.Clerks.Has(w.String()) {
		panic("a clerk cannot be a customer")
	}
	return w
}

func linkWallet(shop *Shop, c *Customer, wallet string) {
	w := checkWallet(shop, wallet)
	c.Wallet = w
	links, ok := wallets.Get(w.String()).(*avl.Tree)
	if !ok || links == nil {
		links = avl.NewTree()
		wallets.Set(w.String(), links)
	}
	links.Set(shop.Owner.String()+"/"+c.Handle, true)
	chain.Emit("WalletLinked", "shop", shop.Owner.String(), "customer", c.Handle, "wallet", w.String())
}

func mustClerkShop(shop string, clerk address) *Shop {
	s := mustShop(address(shop))
	if !s.Clerks.Has(clerk.String()) {
		panic("not a clerk for this shop")
	}
	return s
}

func isCustomerWallet(shop *Shop, w address) bool {
	links, ok := wallets.Get(w.String()).(*avl.Tree)
	if !ok || links == nil {
		return false
	}
	prefix := shop.Owner.String() + "/"
	found := false
	links.Iterate(prefix, "", func(key string, _ any) bool {
		found = len(key) > len(prefix) && key[:len(prefix)] == prefix
		return true // only the first key at or after prefix matters
	})
	return found
}

func mustCustomerEntry(caller address, id uint64) *Entry {
	e := mustEntry(id)
	if e.Status == Cancelled {
		panic("entry was cancelled")
	}
	c := mustCustomer(mustShop(e.Shop), e.Customer)
	if c.Wallet == "" || c.Wallet != caller {
		panic("only the customer's linked wallet can do this")
	}
	return e
}

func customerByLink(key string) *Customer {
	for i := 0; i < len(key); i++ {
		if key[i] == '/' {
			s := getShop(address(key[:i]))
			if s == nil {
				return nil
			}
			c, _ := s.Customers.Get(key[i+1:]).(*Customer)
			return c
		}
	}
	return nil
}

func getShop(owner address) *Shop {
	s, _ := shops.Get(owner.String()).(*Shop)
	return s
}

func mustShop(owner address) *Shop {
	s := getShop(owner)
	if s == nil {
		panic("no shop for this address; call OpenShop first")
	}
	return s
}

func mustCustomer(shop *Shop, handle string) *Customer {
	c, _ := shop.Customers.Get(handle).(*Customer)
	if c == nil {
		panic("unknown customer")
	}
	return c
}

func getEntry(id uint64) *Entry {
	e, _ := entries.Get(entryKey(id)).(*Entry)
	return e
}

func mustEntry(id uint64) *Entry {
	e := getEntry(id)
	if e == nil {
		panic("unknown entry")
	}
	return e
}

// entryKey pads ids so the tree iterates in numeric order.
func entryKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }

func mustHandle(h string) string {
	if h == "" || len(h) > maxHandleLen {
		panic("handle must be 1-32 characters")
	}
	for i := 0; i < len(h); i++ {
		ch := h[i]
		if !(ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '-') {
			panic("handle may only use a-z, 0-9 and -")
		}
	}
	return h
}

func mustText(field, s string, max int) string {
	if s == "" {
		panic(field + " is required")
	}
	if len(s) > max {
		panic(field + " too long")
	}
	return s
}

func isUpperAlpha(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 'A' || s[i] > 'Z' {
			return false
		}
	}
	return true
}
