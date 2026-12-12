// Package invoice holds Ostracon's pure invoice helpers: parsing and checking
// what a merchant submits. No state, no chain access.
//
// A `gnokey maketx call` can only pass strings, numbers and bools, so lists
// and maps arrive as strings and are parsed here.
package invoice

import (
	"net/url"
	"strconv"
	"strings"
)

// Storage limits. Every byte of an invoice costs a storage deposit, and the
// whole invoice is loaded whenever it is touched, so lists stay short.
const (
	// Maximum possible payers ( or use nil if you need to allow anyone )
	MaxPayers      = 10
	// Maximum possible payees, people who receive the payment
	MaxPayees      = 5
	// Maximum number of details in the invoice
	MaxDetails     = 8
	// Max key legth
	MaxDetailKey   = 32
	// Max value length
	MaxDetailValue = 128
	MaxBps         = 10000
)


// ---- payers: who may pay ----

// ParsePayers reads "g1aaa,g1bbb". Empty means anyone may pay (nil).
// Returns an array of addresses. Panics if the validation of addresses fails.
func ParsePayers(s string) []address {
	if strings.TrimSpace(s) == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]address, len(parts))
	for i, p := range parts {
		out[i] = address(strings.TrimSpace(p))
	}
	ValidatePayers(out)
	return out
}

// ValidatePayers checks that the number of payers is within limits and that all
// addresses are valid and unique. Else it will panic.
func ValidatePayers(addrs []address) {
	if len(addrs) > MaxPayers {
		panic("invoice: at most " + strconv.Itoa(MaxPayers) + " payers")
	}
	assertUniqueValid("payer", addrs)
}

// ---- payees: who receives the payment, and in what proportion ----

// ParsePayees reads "g1aaa:7000,g1bbb:3000" (bps, adding up to 10000).
// Empty means the merchant receives everything. Panics if the validation fails.
func ParsePayees(s string, merchant address) ([]address, []uint16) {
	if strings.TrimSpace(s) == "" {
		return []address{merchant}, []uint16{MaxBps}
	}
	parts := strings.Split(s, ",")
	addrs := make([]address, len(parts))
	bps := make([]uint16, len(parts))
	for i, p := range parts {
		a, b, ok := strings.Cut(strings.TrimSpace(p), ":")
		if !ok {
			panic("invoice: payee must be address:bps")
		}
		n, err := strconv.Atoi(strings.TrimSpace(b))
		if err != nil || n <= 0 || n > MaxBps {
			panic("invoice: payee bps must be 1..10000")
		}
		addrs[i], bps[i] = address(strings.TrimSpace(a)), uint16(n)
	}
	ValidatePayees(addrs, bps)
	return addrs, bps
}

// ValidatePayees checks that the payees and their shares are valid.
// Panics if the validation fails.
func ValidatePayees(addrs []address, bps []uint16) {
	if len(addrs) == 0 || len(addrs) != len(bps) {
		panic("invoice: payees and shares must be non-empty and the same length")
	}
	if len(addrs) > MaxPayees {
		panic("invoice: at most " + strconv.Itoa(MaxPayees) + " payees")
	}
	total := 0
	for _, b := range bps {
		if b == 0 {
			panic("invoice: payee share must be positive")
		}
		total += int(b) // int, not uint16: a uint16 sum can wrap around to 10000
	}
	if total != MaxBps {
		panic("invoice: payee shares must add up to 10000 bps")
	}
	assertUniqueValid("payee", addrs)
}

// ---- details: merchant's key/value notes, emitted with every payment ----

// ParseDetails reads URL query form: "order=1042&note=hello%20there".
// Keys are lowercase [a-z0-9_.-] so they stay clean as event attributes.
// Empty means no details (nil).
func ParseDetails(s string) map[string]string {
	if s == "" {
		return nil
	}
	q, err := url.ParseQuery(s)
	if err != nil {
		panic("invoice: details must be URL query form (k=v&k2=v2)")
	}
	out := make(map[string]string, len(q))
	for k, vs := range q {
		if len(vs) != 1 {
			panic("invoice: detail key repeated: " + k)
		}
		out[k] = vs[0]
	}
	ValidateDetails(out)
	return out
}

// ValidateDetails checks that the number of details is within limits and that all
// keys are valid and unique. Else it will panic.
func ValidateDetails(d map[string]string) {
	if len(d) > MaxDetails {
		panic("invoice: at most " + strconv.Itoa(MaxDetails) + " details")
	}
	for k, v := range d {
		if k == "" || len(k) > MaxDetailKey || !isKey(k) {
			panic("invoice: detail key must be 1-32 chars of a-z 0-9 _ . -")
		}
		if len(v) > MaxDetailValue {
			panic("invoice: detail value longer than " + strconv.Itoa(MaxDetailValue))
		}
	}
}

func isKey(k string) bool {
	for _, c := range k {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '.' || c == '-') {
			return false
		}
	}
	return true
}

// ---- minimum partial payment ----

// MinPayDivisors are the allowed minimum-payment settings. The minimum is a
// fraction of the invoice amount, so it scales with the asset and the amount
// by itself: 1 means "pay in full", 100 means at least 1%, ... 100000 means
// at least 0.001%.
var MinPayDivisors = []int64{1, 100, 1000, 10000, 100000}

// MinPay is the smallest payment accepted for an invoice of amount, in the
// asset's smallest unit: amount/divisor rounded up, and at least 1.
func MinPay(amount, divisor int64) int64 {
	if amount <= 0 {
		panic("invoice: amount must be positive")
	}
	ok := false
	for _, d := range MinPayDivisors {
		ok = ok || d == divisor
	}
	if !ok {
		panic("invoice: min pay divisor must be 1, 100, 1000, 10000 or 100000")
	}

	q := amount / divisor
	if amount%divisor != 0 {
		q++
	}
	return q
}

// ---- internals ----

func assertUniqueValid(what string, addrs []address) {
	seen := map[address]bool{}
	for _, a := range addrs {
		if !a.IsValid() {
			panic("invoice: invalid " + what + " address: " + string(a))
		}
		if seen[a] {
			panic("invoice: duplicate " + what + ": " + string(a))
		}
		seen[a] = true
	}
}
