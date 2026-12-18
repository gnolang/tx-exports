// Package errors fixes the failure vocabulary of the Gaze realms.
//
// The Solidity contracts revert with a four byte selector plus a small code, so a
// client can tell an expired deadline from a missing signature without parsing a
// string. Gno realms abort with a panic message, so this package keeps the same
// information in a message: every first party failure reads
//
//	gaze: <CODE> <detail>
//
// A client reads the code with CodeOf and branches on it, and the detail stays
// readable for a person.
//
// The package also holds RequireAddress, the one check of an address argument
// that a realm stores.
package errors

import "crypto/bech32"

// Failure codes. The first group mirrors the selector families of the source
// routers and the second group names the guards that only exist in this port.
const (
	// Validation marks a malformed request: a zero amount, a price outside the
	// scale, an amount that cannot be priced.
	Validation = "VALIDATION"
	// State marks a request that the current state does not allow.
	State = "STATE"
	// Timing marks a request that came before or after its window.
	Timing = "TIMING"
	// Transfer marks a request that the collateral or share movement cannot
	// satisfy.
	Transfer = "TRANSFER"
	// Liquidity marks a request larger than the inventory that would serve it.
	Liquidity = "LIQUIDITY"
	// Slippage marks a result outside the bound the caller set.
	Slippage = "SLIPPAGE"
	// Unauthorized marks a caller that may not perform the request.
	Unauthorized = "UNAUTHORIZED"
	// NotFound marks a market, pool, or order that does not exist.
	NotFound = "NOT_FOUND"
	// Overflow marks a value that would not fit in the fixed width arithmetic.
	Overflow = "OVERFLOW"
	// PriceImpact marks a swap past the ceiling of its policy, which the source
	// hook reports as its own selector.
	PriceImpact = "PRICE_IMPACT"
	// WithdrawalTooSoon marks a withdrawal inside the cooldown of its position.
	WithdrawalTooSoon = "WITHDRAWAL_TOO_SOON"
	// Halted marks trading that the market policy stopped.
	Halted = "HALTED"
	// Proof marks a Merkle proof or a header attestation that does not
	// verify against the root it claims.
	Proof = "PROOF"
)

// Fail aborts with a coded message.
func Fail(code, detail string) {
	panic("gaze: " + code + " " + detail)
}

// RequireAddress aborts with a Validation failure unless addr is a canonical
// address: valid bech32 with the chain's prefix, in lower case, with the bech32
// checksum, which is the one way the chain writes an address. A MsgCall passes
// an address argument as a string that nothing checks, and address.IsValid also
// accepts the upper case spelling and a bech32m checksum. Those name the same
// account but never equal the address of its calls, so a role, a resolver, a
// relayer or a reporter stored in either could never act. name labels the
// argument in the error.
func RequireAddress(name string, addr address) {
	if !addr.IsValid() || !isCanonical(addr.String()) {
		Fail(Validation, "invalid "+name+" address")
	}
}

// ReceiverOrCaller is for entries where an empty destination means the caller.
// The caller comes from the runtime. Any other destination is a wallet input.
func ReceiverOrCaller(receiver, caller address) address {
	if receiver == (address("")) || receiver == caller {
		return caller
	}
	RequireAddress("receiver", receiver)
	return receiver
}

// isCanonical reports whether a bech32 string is the encoding of the data it
// decodes to.
func isCanonical(s string) bool {
	hrp, data, err := bech32.Decode(s)
	if err != nil {
		return false
	}
	encoded, err := bech32.Encode(hrp, data)
	return err == nil && encoded == s
}

// CodeOf returns the failure code of a message, or an empty string when the
// message does not carry one. A message without a code is a legacy panic or a
// panic from the runtime.
func CodeOf(msg string) string {
	const prefix = "gaze: "
	if len(msg) <= len(prefix) || !hasPrefix(msg, prefix) {
		return ""
	}
	rest := msg[len(prefix):]
	end := 0
	for end < len(rest) {
		c := rest[end]
		if c == ' ' {
			break
		}
		end++
	}
	code := rest[:end]
	if !isUpperWord(code) {
		return ""
	}
	return code
}

func hasPrefix(s, prefix string) bool {
	if len(s) < len(prefix) {
		return false
	}
	for i := 0; i < len(prefix); i++ {
		if s[i] != prefix[i] {
			return false
		}
	}
	return true
}

// isUpperWord reports whether the string is a non empty run of upper case letters
// and underscores, which is the shape of every code above.
func isUpperWord(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || c == '_' {
			continue
		}
		return false
	}
	return true
}
