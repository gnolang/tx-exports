// SPDX-License-Identifier: GPL-3.0-or-later

package paykit

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/policy"
)

// pkgPath is the realm path. scripts/set-ns.sh rewrites the namespace in it.
const pkgPath = "gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/paykit"

const (
	maxPage      = 20
	maxPruneN    = 50
	maxPruneScan = 200
	maxNameLen   = 32
	minNonce     = 8
	maxNonce     = 64
)

// KitVersion is polled with vm/qeval after GPAS enables this realm.
func KitVersion() string { return "1" }

// Registry is a value snapshot of one payment registry.
type Registry struct {
	Name          string
	Admin         address
	PendingAdmin  address
	Custody       bool
	ExpiryBlocks  int64
	Paused        bool
	SpecText      string
	CreatedHeight int64
	NextSeq       int64
}

// Receipt is a value snapshot of one settled registry payment.
type Receipt struct {
	Seq           int64
	Registry      string
	Nonce         string
	Payer         address
	Receiver      address
	Amount        int64
	Denom         string
	Height        int64
	TimeUnix      int64
	Custody       bool
	ExpiresHeight int64
	PaymentKey    string
}

// Live reports whether the receipt is still inside its expiry window.
// ExpiresHeight 0 means the registry does not expire receipts.
func (r Receipt) Live(height int64) bool {
	if r.ExpiresHeight == 0 {
		return true
	}
	return height <= r.ExpiresHeight
}

// Zero-value trees are empty. There is no init function.
var (
	registries   avl.Tree
	receipts     avl.Tree
	receiptOrder avl.Tree
	ledgers      avl.Tree
	custodyBal   avl.Tree
)

func validName(s string) bool {
	if len(s) < 1 || len(s) > maxNameLen {
		return false
	}
	c0 := s[0]
	if c0 < 'a' || c0 > 'z' {
		return false
	}
	for i := 1; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-' {
			continue
		}
		return false
	}
	return true
}

func validNonce(s string) bool {
	if len(s) < minNonce || len(s) > maxNonce {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' {
			continue
		}
		return false
	}
	return true
}

func validDenom(s string) bool {
	if len(s) < 1 || len(s) > 16 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 'a' || c > 'z' {
			if i == 0 || c < '0' || c > '9' {
				return false
			}
		}
	}
	return true
}

func validAddr(a address) bool {
	s := a.String()
	if len(s) < 12 || len(s) > 90 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') {
			continue
		}
		return false
	}
	return true
}

// PaymentKey is nonce|amount|denom|receiver.
// Nonce is checked for length and charset so the key cannot be ambiguous.
func PaymentKey(nonce string, amount int64, denom string, receiver address) (string, error) {
	if !validNonce(nonce) {
		return "", errNonce
	}
	if amount <= 0 || !validDenom(denom) || !validAddr(receiver) {
		return "", errArgs
	}
	return nonce + "|" + strconv.FormatInt(amount, 10) + "|" + denom + "|" + receiver.String(), nil
}

func loadReg(name string) (Registry, bool) {
	v := registries.Get(name)
	if v == nil {
		return Registry{}, false
	}
	reg, ok := v.(Registry)
	return reg, ok
}

func saveReg(reg Registry) {
	registries.Set(reg.Name, reg)
}

func receiptStorageKey(name, paymentKey string) string {
	return name + "\x00" + paymentKey
}

func orderKey(name string, seq int64) string {
	return name + "/" + padSeq(seq)
}

func padSeq(n int64) string {
	s := strconv.FormatInt(n, 10)
	if len(s) > 20 {
		panic("paykit: seq overflow")
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func loadReceiptByKey(name, paymentKey string) (Receipt, bool) {
	v := receipts.Get(receiptStorageKey(name, paymentKey))
	if v == nil {
		return Receipt{}, false
	}
	rc, ok := v.(Receipt)
	return rc, ok
}

func ledgerOf(name string) *policy.Ledger {
	v := ledgers.Get(name)
	if v == nil {
		l := policy.NewLedger()
		ledgers.Set(name, l)
		return l
	}
	return v.(*policy.Ledger)
}

func custodyKey(name, denom string) string {
	return name + "|" + denom
}

// CustodyOf returns the coins a custody registry still holds for denom.
func CustodyOf(name, denom string) int64 {
	v := custodyBal.Get(custodyKey(name, denom))
	if v == nil {
		return 0
	}
	n, ok := v.(int64)
	if !ok {
		return 0
	}
	return n
}

func custodyAdd(name, denom string, amount int64) {
	key := custodyKey(name, denom)
	next, err := add64(CustodyOf(name, denom), amount)
	if err != nil {
		panic("paykit: custody overflow")
	}
	custodyBal.Set(key, next)
}

func custodySub(name, denom string, amount int64) {
	have := CustodyOf(name, denom)
	if amount <= 0 || have < amount {
		panic("paykit: insufficient custody")
	}
	next := have - amount
	key := custodyKey(name, denom)
	if next == 0 {
		custodyBal.Remove(key)
		return
	}
	custodyBal.Set(key, next)
}

func add64(a, b int64) (int64, error) {
	if a < 0 || b < 0 {
		return 0, errArgs
	}
	if b > 0 && a > maxInt64-b {
		return 0, errArgs
	}
	return a + b, nil
}

const maxInt64 int64 = 1<<63 - 1

var (
	errNonce = errorString("paykit: bad nonce")
	errArgs  = errorString("paykit: bad args")
)

type errorString string

func (e errorString) Error() string { return string(e) }

func mustReg(name string) Registry {
	reg, ok := loadReg(name)
	if !ok {
		panic("paykit: unknown registry")
	}
	return reg
}

func requireAdmin(cur realm, reg Registry) {
	if cur.Previous().Address() != reg.Admin {
		panic("paykit: admin only")
	}
}
