package evm

import (
	"crypto/bech32"
	"crypto/keccak256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"

	u256 "gno.land/p/onbloc/uint256/v0"
)

func hexString(b []byte) string { return hex.EncodeToString(b) }
func hexByte(b byte) string     { return hex.EncodeToString([]byte{b}) }

// Hex returns b as 0x-prefixed hex.
func Hex(b []byte) string { return "0x" + hexString(b) }

// ParseHex decodes hex with or without a 0x prefix.
func ParseHex(s string) ([]byte, error) {
	return hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(s), "0x"))
}

// ParseAddress accepts 0x... and g1... addresses and returns 20 raw bytes.
// Both kinds are 20 bytes long, so a Gno account maps directly to an EVM one.
func ParseAddress(s string) (string, error) {
	s = strings.TrimSpace(s)
	var raw []byte
	var err error
	if strings.HasPrefix(s, "g1") {
		_, raw, err = bech32.DecodeToBase256(s)
	} else {
		raw, err = ParseHex(s)
	}
	if err != nil || len(raw) != 20 {
		return "", errors.New("invalid address: " + s)
	}
	return string(raw), nil
}

// CreateAddress is Ethereum's CREATE rule: keccak256(rlp([sender, nonce]))[12:].
func CreateAddress(sender string, nonce uint64) string {
	enc := []byte{0x94}
	enc = append(enc, []byte(sender)...)
	if nonce == 0 {
		enc = append(enc, 0x80)
	} else if nonce < 0x80 {
		enc = append(enc, byte(nonce))
	} else {
		n := trimmed(u256.NewUint(nonce))
		enc = append(enc, byte(0x80+len(n)))
		enc = append(enc, []byte(n)...)
	}
	sum := keccak256.Sum256(append([]byte{byte(0xc0 + len(enc))}, enc...))
	return string(sum[12:])
}

// splitSig parses "name(in,in)(out,out)"; the output list is optional.
func splitSig(sig string) (name, ins, outs string, err error) {
	sig = strings.ReplaceAll(sig, " ", "")
	open := strings.Index(sig, "(")
	end := strings.Index(sig, ")")
	if open < 1 || end < open {
		return "", "", "", errors.New("signature must look like name(uint256)(bool)")
	}
	name, ins, outs = sig[:open], sig[open+1:end], sig[end+1:]
	if outs != "" {
		if len(outs) < 2 || outs[0] != '(' || outs[len(outs)-1] != ')' {
			return "", "", "", errors.New("malformed return types")
		}
		outs = outs[1 : len(outs)-1]
	}
	return name, ins, outs, nil
}

// EncodeCall builds calldata from a signature and comma-separated arguments.
func EncodeCall(sig, args string) ([]byte, error) {
	name, ins, _, err := splitSig(sig)
	if err != nil {
		return nil, err
	}
	body, err := EncodeArgs(ins, args)
	if err != nil {
		return nil, err
	}
	sum := keccak256.Sum256([]byte(name + "(" + ins + ")"))
	return append(append([]byte{}, sum[:4]...), body...), nil
}

// EncodeArgs ABI-encodes comma-separated values of the given static types.
func EncodeArgs(types, args string) ([]byte, error) {
	ts, as := splitList(types), splitList(args)
	if len(ts) != len(as) {
		return nil, errors.New("expected " + strconv.Itoa(len(ts)) + " arguments, got " + strconv.Itoa(len(as)))
	}
	var out []byte
	for i, t := range ts {
		w, err := encodeWord(t, as[i])
		if err != nil {
			return nil, err
		}
		out = append(out, w...)
	}
	return out, nil
}

func splitList(s string) []string {
	if strings.TrimSpace(s) == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	for i := range parts {
		parts[i] = strings.TrimSpace(parts[i])
	}
	return parts
}

// sizeOf returns N for types such as uint64 and bytes32.
func sizeOf(t, prefix string) (int, bool) {
	if !strings.HasPrefix(t, prefix) {
		return 0, false
	}
	n, err := strconv.Atoi(t[len(prefix):])
	return n, err == nil && strconv.Itoa(n) == t[len(prefix):]
}

func isIntType(t string) (bits int, signed, ok bool) {
	bits, ok = sizeOf(t, "uint")
	if !ok {
		bits, ok = sizeOf(t, "int")
		signed = true
	}
	return bits, signed, ok && bits >= 8 && bits <= 256 && bits%8 == 0
}

func encodeWord(t, v string) ([]byte, error) {
	bad := errors.New("invalid " + t + ": " + v)
	if bits, signed, ok := isIntType(t); ok {
		neg := signed && strings.HasPrefix(v, "-")
		digits := v
		if neg {
			digits = v[1:]
		}
		if digits == "" {
			return nil, bad
		}
		for i := 0; i < len(digits); i++ {
			if digits[i] < '0' || digits[i] > '9' {
				return nil, bad
			}
		}
		n, err := u256.FromDecimal(digits)
		if err != nil {
			return nil, bad
		}
		if signed {
			limit := new(u256.Uint).Lsh(u256.One(), uint(bits-1))
			if n.Gt(limit) || (!neg && n.Eq(limit)) {
				return nil, bad
			}
		} else if n.BitLen() > bits {
			return nil, bad
		}
		if neg {
			n = new(u256.Uint).Neg(n)
		}
		return Word(n), nil
	}
	out := make([]byte, 32)
	if n, ok := sizeOf(t, "bytes"); ok && n >= 1 && n <= 32 {
		raw, err := ParseHex(v)
		if err != nil || len(raw) != n {
			return nil, bad
		}
		copy(out, raw)
		return out, nil
	}
	switch t {
	case "address":
		raw, err := ParseAddress(v)
		if err != nil {
			return nil, err
		}
		copy(out[12:], []byte(raw))
		return out, nil
	case "bool":
		if v == "true" {
			out[31] = 1
		} else if v != "false" {
			return nil, bad
		}
		return out, nil
	}
	return nil, errors.New("unsupported argument type " + t + " (pass raw calldata instead)")
}

// DecodeReturn formats return data using the return types in sig, or as hex
// when sig has none.
func DecodeReturn(sig string, data []byte) (string, error) {
	_, _, outs, err := splitSig(sig)
	if err != nil {
		return "", err
	}
	if outs == "" {
		return Hex(data), nil
	}
	return decodeTypes(splitList(outs), data)
}

func decodeTypes(types []string, data []byte) (string, error) {
	var out []string
	for i, t := range types {
		if len(data) < 32*(i+1) {
			return "", errors.New("return data too short")
		}
		w := data[32*i : 32*i+32]
		v := new(u256.Uint).SetBytes(w)
		if _, signed, ok := isIntType(t); ok {
			if signed && v.Sign() < 0 {
				out = append(out, "-"+new(u256.Uint).Neg(v).Dec())
			} else {
				out = append(out, v.Dec())
			}
			continue
		}
		if n, ok := sizeOf(t, "bytes"); ok && n >= 1 && n <= 32 {
			out = append(out, Hex(w[:n]))
			continue
		}
		switch t {
		case "address":
			out = append(out, Hex(w[12:]))
		case "bool":
			if v.IsZero() {
				out = append(out, "false")
			} else {
				out = append(out, "true")
			}
		case "string", "bytes":
			if !v.LtUint64(uint64(len(data))) || int(v.Uint64())+32 > len(data) {
				return "", errors.New("malformed " + t)
			}
			start := int(v.Uint64()) + 32
			n := new(u256.Uint).SetBytes(data[start-32 : start])
			if n.GtUint64(uint64(len(data) - start)) {
				return "", errors.New("malformed " + t)
			}
			raw := data[start : start+int(n.Uint64())]
			if t == "string" {
				out = append(out, strconv.Quote(string(raw)))
			} else {
				out = append(out, Hex(raw))
			}
		default:
			return "", errors.New("unsupported return type " + t)
		}
	}
	return strings.Join(out, ", "), nil
}

// Failure describes why an execution did not succeed.
func (r *Result) Failure() string {
	if r.Err != "" {
		return r.Err
	}
	if !r.Reverted {
		return ""
	}
	if len(r.Return) >= 4 {
		switch hexString(r.Return[:4]) {
		case "08c379a0": // Error(string)
			if s, err := decodeTypes([]string{"string"}, r.Return[4:]); err == nil {
				return "reverted: " + s
			}
		case "4e487b71": // Panic(uint256)
			if len(r.Return) == 36 {
				switch r.Return[35] {
				case 0x11:
					return "reverted: arithmetic overflow or underflow"
				case 0x12:
					return "reverted: division by zero"
				case 0x32:
					return "reverted: array index out of bounds"
				}
				return "reverted: panic code 0x" + hexByte(r.Return[35])
			}
		}
		return "reverted: " + Hex(r.Return)
	}
	return "reverted"
}
