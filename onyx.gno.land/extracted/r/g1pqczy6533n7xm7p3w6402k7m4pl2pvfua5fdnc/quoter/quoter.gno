// Package quoter — a deterministic price-feed service realm, the first
// capability published in the agent registry (Gate A demo service).
// Deterministic output so the demo is honest: no randomness, no oracle.
package quoter

import (
	"strconv"
)

var lastToken string
var lastPrice int64
var calls int64

// Price is the advertised capability. Call with a tx: it records the last
// quote on-chain so the discovery loop is verifiable.
func Price(cur realm, token string) int64 {
	if token == "" {
		panic("token required")
	}
	p := quoteFor(token)
	lastToken = token
	lastPrice = p
	calls++
	return p
}

// Last returns the recorded quote for read-only inspection.
func Last() string {
	if lastToken == "" {
		return "no quotes yet"
	}
	return lastToken + " = " + strconv.FormatInt(lastPrice, 10) + " (calls " + strconv.FormatInt(calls, 10) + ")"
}

// quoteFor maps a token symbol to a stable integer quote (testnet toy data).
func quoteFor(token string) int64 {
	var h int64
	for _, c := range token {
		h = (h*31 + int64(c)) % 1000000
	}
	return h
}

func Render(path string) string {
	out := "# Quoter\n\n"
	out += "Deterministic price-feed service realm, registered in the agent registry.\n\n"
	out += "- advertised capability: `price-feed`\n"
	out += "- call: `Price(token string) int64` (tx) then `Last()` (read)\n"
	if lastToken != "" {
		out += "- last quote: " + Last() + "\n"
	}
	return out
}
