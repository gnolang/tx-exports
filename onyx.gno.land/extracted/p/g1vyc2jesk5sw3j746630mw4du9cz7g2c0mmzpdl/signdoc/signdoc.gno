// Package signdoc renders the payload a tm2 account signs for a transaction:
// sorted, compact amino JSON of the sign document, with the fee in the
// {"amount":[...],"gas":"..."} shape that gno.land nodes check first.
//
// It is a Gno port of tm2/pkg/std.GetSignaturePayload for the two messages
// most clients send (bank.MsgSend and vm.m_call), checked in vectors_test.gno
// against the same tm2-conformance vectors the Go and JavaScript clients are
// checked against.
//
// Coin strings are taken as given: pass them in canonical form ("5atom,7ugnot":
// sorted by denom, no zero amounts), as the node's own encoder writes them.
package signdoc

import (
	"sort"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Value is a JSON value in the shapes a sign document uses.
type Value interface {
	writeJSON(b *strings.Builder)
}

// Str is a JSON string.
type Str string

// List is a JSON array.
type List []Value

// Obj is a JSON object. Its keys are written in byte order, as Go's
// encoding/json writes map keys, which is how tm2 sorts the payload.
type Obj map[string]Value

func (s Str) writeJSON(b *strings.Builder) { b.WriteString(Quote(string(s))) }

func (l List) writeJSON(b *strings.Builder) {
	b.WriteByte('[')
	for i, v := range l {
		if i > 0 {
			b.WriteByte(',')
		}
		v.writeJSON(b)
	}
	b.WriteByte(']')
}

func (o Obj) writeJSON(b *strings.Builder) {
	keys := make([]string, 0, len(o))
	for k := range o {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	b.WriteByte('{')
	for i, k := range keys {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(Quote(k))
		b.WriteByte(':')
		o[k].writeJSON(b)
	}
	b.WriteByte('}')
}

// JSON renders v as compact JSON.
func JSON(v Value) string {
	var b strings.Builder
	v.writeJSON(&b)
	return b.String()
}

const hexDigits = "0123456789abcdef"

// Quote writes s as a JSON string the way Go's encoding/json does with HTML
// escaping on (the default, and what tm2 uses): <, > and & become \u003c,
// \u003e and \u0026; U+2028 and U+2029 are escaped; \b \f \n \r \t use their
// short forms (Go 1.22 and later); other control characters use \u00XX; and
// each invalid UTF-8 byte becomes \ufffd. Nodes refuse a tx carrying invalid
// UTF-8, so that last case never reaches a valid signature.
func Quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	start := 0
	for i := 0; i < len(s); {
		c := s[i]
		if c < utf8.RuneSelf {
			if c >= 0x20 && c != '"' && c != '\\' && c != '<' && c != '>' && c != '&' {
				i++
				continue
			}
			b.WriteString(s[start:i])
			switch c {
			case '\\', '"':
				b.WriteByte('\\')
				b.WriteByte(c)
			case '\b':
				b.WriteString(`\b`)
			case '\f':
				b.WriteString(`\f`)
			case '\n':
				b.WriteString(`\n`)
			case '\r':
				b.WriteString(`\r`)
			case '\t':
				b.WriteString(`\t`)
			default:
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0xF])
			}
			i++
			start = i
			continue
		}
		r, size := utf8.DecodeRuneInString(s[i:])
		if r == utf8.RuneError && size == 1 {
			b.WriteString(s[start:i])
			b.WriteString(`\ufffd`)
			i += size
			start = i
			continue
		}
		if r == 0x2028 || r == 0x2029 {
			b.WriteString(s[start:i])
			b.WriteString(`\u202`)
			b.WriteByte(hexDigits[r&0xF])
			i += size
			start = i
			continue
		}
		i += size
	}
	b.WriteString(s[start:])
	b.WriteByte('"')
	return b.String()
}

// Doc is a sign document: what one signer of a tx commits to.
type Doc struct {
	ChainID       string
	AccountNumber uint64
	Sequence      uint64
	GasWanted     int64
	FeeDenom      string
	FeeAmount     int64
	Memo          string
	Msgs          []Value
}

// Payload returns the bytes to sign, in the rendering nodes check first.
func Payload(d Doc) string {
	amount := List{}
	if d.FeeAmount != 0 {
		amount = List{Obj{
			"amount": Str(strconv.FormatInt(d.FeeAmount, 10)),
			"denom":  Str(d.FeeDenom),
		}}
	}
	return JSON(d.object(Obj{
		"amount": amount,
		"gas":    Str(strconv.FormatInt(d.GasWanted, 10)),
	}))
}

// LegacyPayload returns the bytes to sign in the older
// {"gas_fee":"...","gas_wanted":"..."} fee rendering, which nodes still
// accept so that existing signatures keep verifying.
func LegacyPayload(d Doc) string {
	fee := ""
	if d.FeeAmount != 0 {
		fee = strconv.FormatInt(d.FeeAmount, 10) + d.FeeDenom
	}
	return JSON(d.object(Obj{
		"gas_fee":    Str(fee),
		"gas_wanted": Str(strconv.FormatInt(d.GasWanted, 10)),
	}))
}

func (d Doc) object(fee Obj) Obj {
	return Obj{
		"account_number": Str(strconv.FormatUint(d.AccountNumber, 10)),
		"chain_id":       Str(d.ChainID),
		"fee":            fee,
		"memo":           Str(d.Memo),
		"msgs":           List(d.Msgs),
		"sequence":       Str(strconv.FormatUint(d.Sequence, 10)),
	}
}

// Send is a bank.MsgSend. amount is a canonical coin string.
func Send(from, to, amount string) Value {
	return Obj{
		"@type":        Str("/bank.MsgSend"),
		"from_address": Str(from),
		"to_address":   Str(to),
		"amount":       Str(amount),
	}
}

// Call is a vm.m_call. send and maxDeposit are canonical coin strings, empty
// for none. With no args the key is left out, as the Go struct's omitempty
// tag does; one empty-string argument is kept.
func Call(caller, send, maxDeposit, pkgPath, fn string, args []string) Value {
	o := Obj{
		"@type":       Str("/vm.m_call"),
		"caller":      Str(caller),
		"send":        Str(send),
		"max_deposit": Str(maxDeposit),
		"pkg_path":    Str(pkgPath),
		"func":        Str(fn),
	}
	if len(args) > 0 {
		l := make(List, len(args))
		for i, a := range args {
			l[i] = Str(a)
		}
		o["args"] = l
	}
	return o
}
