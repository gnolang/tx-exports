// Package riftdrops: Rift Runner community drops (Onyx testnet).
//
// A community (a Discord, a Telegram group, a cafe, a meetup) can run its own
// limited rewards inside the game without touching the game code:
//
//   - The admin wallet creates a drop: name, total supply, drop chance, on/off.
//     The game reads the active drops from this realm and lets them fall in play.
//   - The realm enforces the total supply (when it is used up, nobody can claim
//     more) and one claim per address per drop.
//   - Optional verification: a drop can require an admin-verified wallet. The admin
//     checks a Telegram ID or phone number off-chain and stores only an opaque tag,
//     so one person cannot claim with many wallets, and no personal data is on-chain.
//   - The admin sees who claimed, marks a reward as delivered (e.g. a gifticon
//     sent by message), or revokes a claim (the slot goes back to the pool).
//
// G coins:
//   - G credited here is a game balance. There is NO withdraw function: the realm
//     holds no coins for G and cannot send G out.
//   - Cash-out is OFF by default. If the admin turns it on, a player can file a
//     cash-out request; the request is paid only when the admin connects their own
//     wallet and calls PayCashout with the exact coins attached. Those coins go
//     straight from the admin wallet to the player in the same transaction.
//
// The drop itself happens in the browser, so a claim is a request, not proof of
// play: the supply and one-per-address rules are on-chain, delivery is the
// admin's decision. Hackathon demo: no cash value is promised.
package riftdrops

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxDrops  = 50
	MaxSupply = 100_000
	MaxName   = 40
	MaxCredit = int64(1_000_000_000) // 1,000 G in ugnot per credit
)

var (
	ErrAdmin     = errors.New("only the admin can do this")
	ErrID        = errors.New("bad drop id (a-z, 0-9, _ ; 2-24 chars)")
	ErrExists    = errors.New("drop id already exists")
	ErrNoDrop    = errors.New("no such drop")
	ErrOff       = errors.New("this drop is not active")
	ErrSoldOut   = errors.New("all of this drop has been claimed")
	ErrHas       = errors.New("this address already claimed this drop")
	ErrValue     = errors.New("value out of range")
	ErrName      = errors.New("bad name")
	ErrNoClaim   = errors.New("no such claim")
	ErrCashOff   = errors.New("cash-out is not open")
	ErrBalance   = errors.New("not enough G")
	ErrReq       = errors.New("no such open request")
	ErrPayAmount = errors.New("attach exactly the requested amount of ugnot")
	ErrCreditID  = errors.New("credit id already used")
	ErrVerify    = errors.New("this reward needs a verified account: ask the admin to verify your wallet")
	ErrTag       = errors.New("bad verification tag")
	ErrTagUsed   = errors.New("this identity is already linked to another wallet")
)

type Drop struct {
	ID      string
	Name    string
	Supply  int
	Claimed int
	Chance  int // per 1,000,000 per normal enemy kill (boss = x500)
	Active  bool
	Verify  bool // claim only from admin-verified wallets (one wallet per person)
}

type Claim struct {
	Addr      string
	At        int64
	Delivered bool
	Note      string
}

type Req struct {
	ID     int
	Addr   string
	Ugnot  int64
	At     int64
	Paid   bool
	PaidAt int64
}

var (
	admin    string
	drops    = map[string]*Drop{}
	order    []string
	claims   = map[string][]*Claim{} // drop id -> claims in order
	has      = map[string]bool{}     // drop|addr
	gbal     = map[string]int64{}    // addr -> G (ugnot units), not withdrawable
	creditID = map[string]bool{}
	cashOpen bool
	reqs     []*Req
	tagOf    = map[string]string{} // addr -> opaque identity tag (keyed hash made by the admin; never a phone number or ID)
	addrOf   = map[string]string{} // tag -> addr
	tagHas   = map[string]string{} // drop|tag -> addr that claimed (one per person even after a wallet change)
)

func init() {
	admin = unsafe.OriginCaller().String()
}

func isAdmin(a string) bool { return a != "" && a == admin }

func validID(s string) bool {
	if len(s) < 2 || len(s) > 24 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
			return false
		}
	}
	return true
}

func cleanText(s string, max int) (string, error) {
	s = strings.TrimSpace(s)
	n := 0
	for _, r := range s {
		if r < 32 || r == '|' || r == '<' || r == '>' || r == '\\' || r == '"' {
			return "", ErrName
		}
		n++
	}
	if n == 0 || n > max {
		return "", ErrName
	}
	return s, nil
}

// ---- core (testable) ----

func addDrop(by, id, name string, supply, chance int, verify bool) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	if !validID(id) {
		return ErrID
	}
	if drops[id] != nil {
		return ErrExists
	}
	if len(order) >= MaxDrops || supply < 1 || supply > MaxSupply || chance < 0 || chance > 1_000_000 {
		return ErrValue
	}
	nm, err := cleanText(name, MaxName)
	if err != nil {
		return err
	}
	drops[id] = &Drop{id, nm, supply, 0, chance, true, verify}
	order = append(order, id)
	return nil
}

func setDrop(by, id string, supply, chance int, active, verify bool) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	d := drops[id]
	if d == nil {
		return ErrNoDrop
	}
	if supply < d.Claimed || supply > MaxSupply || chance < 0 || chance > 1_000_000 {
		return ErrValue
	}
	d.Supply, d.Chance, d.Active, d.Verify = supply, chance, active, verify
	return nil
}

func claim(addr, id string, now int64) error {
	d := drops[id]
	if d == nil {
		return ErrNoDrop
	}
	if !d.Active {
		return ErrOff
	}
	if has[id+"|"+addr] {
		return ErrHas
	}
	tag := tagOf[addr]
	if d.Verify && tag == "" {
		return ErrVerify
	}
	if tag != "" && tagHas[id+"|"+tag] != "" {
		return ErrHas
	}
	if d.Claimed >= d.Supply {
		return ErrSoldOut
	}
	d.Claimed++
	has[id+"|"+addr] = true
	if tag != "" {
		tagHas[id+"|"+tag] = addr
	}
	claims[id] = append(claims[id], &Claim{addr, now, false, ""})
	return nil
}

func findClaim(id, addr string) *Claim {
	for _, c := range claims[id] {
		if c.Addr == addr {
			return c
		}
	}
	return nil
}

func deliver(by, id, addr, note string) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	c := findClaim(id, addr)
	if c == nil {
		return ErrNoClaim
	}
	if note != "" {
		n, err := cleanText(note, 60)
		if err != nil {
			return err
		}
		c.Note = n
	}
	c.Delivered = true
	return nil
}

func revoke(by, id, addr string) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	list := claims[id]
	for i, c := range list {
		if c.Addr == addr {
			claims[id] = append(list[:i:i], list[i+1:]...)
			delete(has, id+"|"+addr)
			for k, a := range tagHas {
				if a == addr && strings.HasPrefix(k, id+"|") {
					delete(tagHas, k)
				}
			}
			drops[id].Claimed--
			return nil
		}
	}
	return ErrNoClaim
}

// verify: link a wallet to one identity tag. The tag is an HMAC the admin computes
// in the browser from a Telegram ID / phone number and a secret only the admin has,
// so the chain never sees the ID and the tag cannot be reversed by others.
func verify(by, addr, tag string) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	if len(tag) != 64 || !strings.HasPrefix(addr, "g1") || len(addr) != 40 {
		return ErrTag
	}
	for i := 0; i < len(tag); i++ {
		c := tag[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return ErrTag
		}
	}
	if a, ok := addrOf[tag]; ok && a != addr {
		return ErrTagUsed
	}
	if old := tagOf[addr]; old != "" && old != tag {
		delete(addrOf, old)
	}
	tagOf[addr] = tag
	addrOf[tag] = addr
	return nil
}

func unverify(by, addr string) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	if t := tagOf[addr]; t != "" {
		delete(addrOf, t)
		delete(tagOf, addr)
	}
	return nil
}

func credit(by, to string, ugnot int64, cid string) error {
	if !isAdmin(by) {
		return ErrAdmin
	}
	if ugnot <= 0 || ugnot > MaxCredit || !strings.HasPrefix(to, "g1") || len(to) != 40 {
		return ErrValue
	}
	if cid == "" || creditID[cid] {
		return ErrCreditID
	}
	creditID[cid] = true
	gbal[to] += ugnot
	return nil
}

func request(addr string, ugnot int64, now int64) (int, error) {
	if !cashOpen {
		return 0, ErrCashOff
	}
	if ugnot <= 0 || gbal[addr] < ugnot {
		return 0, ErrBalance
	}
	gbal[addr] -= ugnot
	r := &Req{len(reqs) + 1, addr, ugnot, now, false, 0}
	reqs = append(reqs, r)
	return r.ID, nil
}

func markPaid(by string, id int, sent int64, now int64) (*Req, error) {
	if !isAdmin(by) {
		return nil, ErrAdmin
	}
	if id < 1 || id > len(reqs) || reqs[id-1].Paid {
		return nil, ErrReq
	}
	r := reqs[id-1]
	if sent != r.Ugnot {
		return nil, ErrPayAmount
	}
	r.Paid, r.PaidAt = true, now
	return r, nil
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func who(cur realm) string { return cur.Previous().Address().String() }

// ---- admin ----

func AddDrop(cur realm, id, name string, supply, chance int, verify bool) {
	runtime.AssertOriginCall()
	must(addDrop(who(cur), id, name, supply, chance, verify))
}

func SetDrop(cur realm, id string, supply, chance int, active, verify bool) {
	runtime.AssertOriginCall()
	must(setDrop(who(cur), id, supply, chance, active, verify))
}

// Verify: admin links a wallet to a person (one wallet per person).
func Verify(cur realm, addr, tag string) {
	runtime.AssertOriginCall()
	must(verify(who(cur), addr, tag))
}

func Unverify(cur realm, addr string) {
	runtime.AssertOriginCall()
	must(unverify(who(cur), addr))
}

func MarkDelivered(cur realm, id, addr, note string) {
	runtime.AssertOriginCall()
	must(deliver(who(cur), id, addr, note))
}

func Revoke(cur realm, id, addr string) {
	runtime.AssertOriginCall()
	must(revoke(who(cur), id, addr))
}

// CreditG: admin records G for a player (e.g. after checking a replay). Not withdrawable.
func CreditG(cur realm, to string, ugnot int64, creditID string) {
	runtime.AssertOriginCall()
	must(credit(who(cur), to, ugnot, creditID))
}

func SetCashout(cur realm, open bool) {
	runtime.AssertOriginCall()
	if !isAdmin(who(cur)) {
		panic(ErrAdmin.Error())
	}
	cashOpen = open
}

// PayCashout: the admin attaches exactly the requested ugnot from their own wallet;
// the realm passes it straight to the player in the same transaction.
func PayCashout(cur realm, id int) {
	runtime.AssertOriginCall()
	sent := unsafe.OriginSend().AmountOf("ugnot")
	r, err := markPaid(who(cur), id, sent, time.Now().Unix())
	must(err)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), address(r.Addr), chain.Coins{{"ugnot", r.Ugnot}})
}

func TransferAdmin(cur realm, to string) {
	runtime.AssertOriginCall()
	if !isAdmin(who(cur)) {
		panic(ErrAdmin.Error())
	}
	if !strings.HasPrefix(to, "g1") || len(to) != 40 {
		panic(ErrValue.Error())
	}
	admin = to
}

// ---- players ----

func ClaimDrop(cur realm, id string) {
	runtime.AssertOriginCall()
	must(claim(who(cur), id, time.Now().Unix()))
}

func RequestCashout(cur realm, ugnot int64) int {
	runtime.AssertOriginCall()
	id, err := request(who(cur), ugnot, time.Now().Unix())
	must(err)
	return id
}

// ---- queries ----

func Admin() string               { return admin }
func CashoutOpen() bool           { return cashOpen }
func GOf(addr string) int64       { return gbal[addr] }
func IsVerified(addr string) bool { return tagOf[addr] != "" }
func Verified() int               { return len(tagOf) }
func Has(id, addr string) bool    { return has[id+"|"+addr] }

func Left(id string) int {
	if d := drops[id]; d != nil {
		return d.Supply - d.Claimed
	}
	return 0
}

// Drops: one per line: id|name|supply|claimed|chance|active|verify
func Drops() string {
	var b strings.Builder
	for _, id := range order {
		d := drops[id]
		a, v := "0", "0"
		if d.Active {
			a = "1"
		}
		if d.Verify {
			v = "1"
		}
		b.WriteString(d.ID + "|" + d.Name + "|" + strconv.Itoa(d.Supply) + "|" + strconv.Itoa(d.Claimed) + "|" + strconv.Itoa(d.Chance) + "|" + a + "|" + v + "\n")
	}
	return b.String()
}

// Claims: one per line: addr|at|delivered|note
func Claims(id string) string {
	var b strings.Builder
	for _, c := range claims[id] {
		d := "0"
		if c.Delivered {
			d = "1"
		}
		b.WriteString(c.Addr + "|" + strconv.FormatInt(c.At, 10) + "|" + d + "|" + c.Note + "\n")
	}
	return b.String()
}

// Requests: one per line: id|addr|ugnot|at|paid
func Requests() string {
	var b strings.Builder
	for _, r := range reqs {
		p := "0"
		if r.Paid {
			p = "1"
		}
		b.WriteString(strconv.Itoa(r.ID) + "|" + r.Addr + "|" + strconv.FormatInt(r.Ugnot, 10) + "|" + strconv.FormatInt(r.At, 10) + "|" + p + "\n")
	}
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Rift Runner · Community drops (Onyx testnet)\n\n")
	b.WriteString("Admin-defined limited drops: total supply and one claim per address are enforced here. G is a game balance with no withdraw function; cash-out is ")
	if cashOpen {
		b.WriteString("**open** (paid only from the admin's own wallet).\n\n")
	} else {
		b.WriteString("**closed**.\n\n")
	}
	b.WriteString("| drop | left | claimed | active |\n|---|---|---|---|\n")
	for _, id := range order {
		d := drops[id]
		on := "no"
		if d.Active {
			on = "yes"
		}
		b.WriteString("| " + d.Name + " | " + strconv.Itoa(d.Supply-d.Claimed) + " / " + strconv.Itoa(d.Supply) + " | " + strconv.Itoa(d.Claimed) + " | " + on + " |\n")
	}
	return b.String()
}
