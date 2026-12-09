// Package tollbooth is a prepaid pay-per-call payment rail for AI agents.
// Users deposit GNOT once, authorize agents with spending guardrails, and
// agents pay providers per call. Providers verify payment on-chain with
// IsPaid (HTTP 402 style: challenge -> pay -> verify).
package tollbooth

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1ydke2t90zn40l99x9uyyc83my5wh2vwvw5f4rx/meter"
)

const (
	denom       = "ugnot"
	feeBps      = 100 // 1% protocol fee
	logCap      = 50  // ring buffer size (state-bloat guard)
	maxUnits    = 1_000_000
	maxPriceU   = 1_000_000_000_000
	minNameLen  = 3
	maxNameLen  = 24
	usageDays   = 7
	dayInSecond = meter.SecondsPerDay
)

// admin receives protocol fees. Replace before mainnet / use gnoland namespace owner.
var admin address = "g1cganvhy8jd6wd8fg7n6uya5etr4zxsa2qq436y"

// Provider is a monetized API/tool.
type Provider struct {
	Name  string
	Addr  address
	Price int64 // ugnot per unit
}

// LogEntry is one paid call.
type LogEntry struct {
	Owner    address
	Agent    address
	Provider string
	Amount   int64
	CallID   string
	Time     int64
}

type bucket struct {
	Day int64
	Amt int64
}

var (
	ledger    *meter.Ledger
	providers = avl.NewTree() // name -> *Provider
	byAddr    = avl.NewTree() // address -> name
	usage     = avl.NewTree() // owner -> []bucket
	logs      []LogEntry      // ring buffer, newest appended; trimmed to logCap
	totalPaid int64
	totalCall int64
)

func init() {
	l, err := meter.New(feeBps)
	if err != nil {
		panic(err)
	}
	ledger = l
}

func now() int64 { return time.Now().Unix() }

func assertUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		// OriginSend is only meaningful for direct user calls.
		panic("tollbooth: direct user call required")
	}
	return cur.Previous().Address()
}

// Deposit credits the attached GNOT to the caller's prepaid balance.
func Deposit(cur realm) {
	caller := assertUser(cur)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("tollbooth: send exactly one coin type: ugnot")
	}
	if err := ledger.Deposit(caller, sent[0].Amount); err != nil {
		panic(err)
	}
	chain.Emit("Deposit", "from", caller.String(), "amount", itoa(sent[0].Amount))
}

func payout(cur realm, to address, amt int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amt)))
}

// Withdraw returns prepaid balance to the caller.
func Withdraw(cur realm, amt int64) {
	caller := cur.Previous().Address()
	if err := ledger.Withdraw(caller, amt); err != nil {
		panic(err)
	}
	payout(cur, caller, amt)
	chain.Emit("Withdraw", "to", caller.String(), "amount", itoa(amt))
}

// Authorize lets agent spend from the caller's balance within limits.
func Authorize(cur realm, agent address, maxPerCall, dailyCap int64) {
	owner := cur.Previous().Address()
	if !agent.IsValid() {
		panic("tollbooth: invalid agent address")
	}
	if err := ledger.Authorize(owner, agent, maxPerCall, dailyCap); err != nil {
		panic(err)
	}
	chain.Emit("Authorize", "owner", owner.String(), "agent", agent.String())
}

// Revoke removes an agent's allowance immediately.
func Revoke(cur realm, agent address) {
	owner := cur.Previous().Address()
	if !ledger.Revoke(owner, agent) {
		panic("tollbooth: no such allowance")
	}
	chain.Emit("Revoke", "owner", owner.String(), "agent", agent.String())
}

func validName(n string) bool {
	if len(n) < minNameLen || len(n) > maxNameLen {
		return false
	}
	for i := 0; i < len(n); i++ {
		c := n[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

// RegisterProvider registers the caller as provider `name` charging
// pricePerUnit ugnot per unit.
func RegisterProvider(cur realm, name string, pricePerUnit int64) {
	caller := cur.Previous().Address()
	if !validName(name) {
		panic("tollbooth: name must be 3-24 chars of a-z 0-9 - _")
	}
	if pricePerUnit <= 0 || pricePerUnit > maxPriceU {
		panic("tollbooth: bad price")
	}
	if providers.Has(name) {
		panic("tollbooth: provider name taken")
	}
	if byAddr.Has(string(caller)) {
		panic("tollbooth: address already registered")
	}
	providers.Set(name, &Provider{Name: name, Addr: caller, Price: pricePerUnit})
	byAddr.Set(string(caller), name)
	chain.Emit("RegisterProvider", "name", name)
}

// SetPrice updates the caller's provider price.
func SetPrice(cur realm, pricePerUnit int64) {
	caller := cur.Previous().Address()
	p := providerOf(caller)
	if pricePerUnit <= 0 || pricePerUnit > maxPriceU {
		panic("tollbooth: bad price")
	}
	p.Price = pricePerUnit
}

func providerOf(a address) *Provider {
	n := byAddr.Get(string(a))
	if n == nil {
		panic("tollbooth: caller is not a provider")
	}
	return providers.Get(n.(string)).(*Provider)
}

func getProvider(name string) *Provider {
	v := providers.Get(name)
	if v == nil {
		panic("tollbooth: unknown provider")
	}
	return v.(*Provider)
}

// Charge is called by an authorized agent (or the owner) to pay `units`
// of provider's service. callID must be globally unique; the provider later
// verifies it with IsPaid. Returns the gross amount charged (ugnot).
func Charge(cur realm, owner address, providerName string, units int64, callID string) int64 {
	agent := cur.Previous().Address()
	p := getProvider(providerName)
	if units <= 0 || units > maxUnits {
		panic("tollbooth: bad units")
	}
	amt := units * p.Price // bounded: maxUnits*maxPriceU < 2^62
	t := now()
	r, err := ledger.Charge(owner, agent, p.Addr, amt, callID, t)
	if err != nil {
		panic(err)
	}
	record(owner, agent, p.Name, amt, callID, t)
	chain.Emit("Charge", "owner", owner.String(), "provider", p.Name, "amount", itoa(amt), "callID", callID)
	return r.Amount
}

func record(owner, agent address, prov string, amt int64, callID string, t int64) {
	totalPaid += amt
	totalCall++
	logs = append(logs, LogEntry{owner, agent, prov, amt, callID, t})
	if len(logs) > logCap {
		logs = append([]LogEntry(nil), logs[len(logs)-logCap:]...)
	}
	var arr []bucket
	if v := usage.Get(string(owner)); v != nil {
		arr = v.([]bucket)
	} else {
		arr = make([]bucket, usageDays)
		usage.Set(string(owner), arr)
	}
	d := t / dayInSecond
	b := &arr[d%usageDays]
	if b.Day != d {
		b.Day, b.Amt = d, 0
	}
	b.Amt += amt
}

// ClaimEarnings sends the caller's provider earnings to the caller.
func ClaimEarnings(cur realm) {
	caller := cur.Previous().Address()
	bal := ledger.Balance(caller)
	if bal <= 0 {
		panic("tollbooth: nothing to claim")
	}
	if err := ledger.Withdraw(caller, bal); err != nil {
		panic(err)
	}
	payout(cur, caller, bal)
}

// ClaimFees sends accumulated protocol fees to admin.
func ClaimFees(cur realm) {
	if cur.Previous().Address() != admin {
		panic("tollbooth: admin only")
	}
	n := ledger.ClaimFees()
	if n <= 0 {
		panic("tollbooth: no fees")
	}
	payout(cur, admin, n)
}

// ---- read-only API (callable via ABCI queries, no tx needed) ----

// IsPaid is the trustless 402 verification: was callID paid to provider
// for at least minAmount ugnot?
func IsPaid(providerName, callID string, minAmount int64) bool {
	v := providers.Get(providerName)
	if v == nil {
		return false
	}
	return ledger.IsPaid(callID, v.(*Provider).Addr, minAmount)
}

// BalanceOf returns the prepaid balance of addr in ugnot.
func BalanceOf(addr address) int64 { return ledger.Balance(addr) }

// PriceOf returns provider price per unit (0 if unknown).
func PriceOf(providerName string) int64 {
	if v := providers.Get(providerName); v != nil {
		return v.(*Provider).Price
	}
	return 0
}

// ProviderAddr returns the provider's address string (empty if unknown).
func ProviderAddr(providerName string) string {
	if v := providers.Get(providerName); v != nil {
		return v.(*Provider).Addr.String()
	}
	return ""
}

// Ledger exposes the shared ledger for read access by other realms' tests.
func Allowance(owner, agent address) (maxPerCall, dailyCap, spentToday int64) {
	a, ok := ledger.Allowance(owner, agent)
	if !ok {
		return 0, 0, 0
	}
	return a.MaxPerCall, a.DailyCap, a.SpentToday
}
