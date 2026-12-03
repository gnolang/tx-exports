package hub

import (
	"strconv"
)

// renderJSON encodes an account for the Pocket app.
//
// Amounts are strings because int64 values can exceed what JavaScript
// numbers represent exactly (2^53).
//
//	{
//	  "address": "g1...",
//	  "ugnot": "370311356",
//	  "sources": [{"name": "GnoSwap", "pkgPath": "gno.land/r/...", "failed": false,
//	               "items": [{"label": "...", "asset": "...", "symbol": "GNS",
//	                          "amount": "84200000", "decimals": 6, "action": "/r/..."}]}],
//	  "tokens": [{"key": "gno.land/r/...", "symbol": "GNS", "decimals": 6, "amount": "2300000000"}]
//	}
func renderJSON(a account) string {
	s := `{"address":` + jsonString(a.addr.String())
	s += `,"ugnot":` + jsonString(strconv.FormatInt(a.ugnot, 10))
	s += `,"sources":[`
	for i, r := range a.sources {
		if i > 0 {
			s += ","
		}
		s += `{"name":` + jsonString(r.name)
		s += `,"pkgPath":` + jsonString(r.pkgPath)
		s += `,"failed":` + strconv.FormatBool(r.failed)
		s += `,"items":[`
		for j, it := range r.items {
			if j > 0 {
				s += ","
			}
			s += `{"label":` + jsonString(it.Label)
			s += `,"asset":` + jsonString(it.Asset)
			s += `,"symbol":` + jsonString(it.Symbol)
			s += `,"amount":` + jsonString(strconv.FormatInt(it.Amount, 10))
			s += `,"decimals":` + strconv.Itoa(it.Decimals)
			s += `,"action":` + jsonString(it.ActionPath) + `}`
		}
		s += `]}`
	}
	s += `],"tokens":[`
	for i, t := range a.tokens {
		if i > 0 {
			s += ","
		}
		s += `{"key":` + jsonString(t.key)
		s += `,"symbol":` + jsonString(t.symbol)
		s += `,"decimals":` + strconv.Itoa(t.decimals)
		s += `,"amount":` + jsonString(strconv.FormatInt(t.amount, 10)) + `}`
	}
	return s + `]}`
}

const hexDigits = "0123456789abcdef"

// jsonString quotes s per RFC 8259: quotes, backslashes and control
// characters are escaped, invalid UTF-8 becomes U+FFFD, and "<", ">" and
// "&" are escaped so the output is safe to embed in HTML.
func jsonString(s string) string {
	out := []byte{'"'}
	for _, r := range s {
		switch {
		case r == '"':
			out = append(out, '\\', '"')
		case r == '\\':
			out = append(out, '\\', '\\')
		case r == '\n':
			out = append(out, '\\', 'n')
		case r == '\r':
			out = append(out, '\\', 'r')
		case r == '\t':
			out = append(out, '\\', 't')
		case r < 0x20 || r == '<' || r == '>' || r == '&' || r == 0x2028 || r == 0x2029:
			out = append(out, '\\', 'u',
				hexDigits[(r>>12)&0xF], hexDigits[(r>>8)&0xF],
				hexDigits[(r>>4)&0xF], hexDigits[r&0xF])
		default:
			out = append(out, string(r)...)
		}
	}
	return string(append(out, '"'))
}
