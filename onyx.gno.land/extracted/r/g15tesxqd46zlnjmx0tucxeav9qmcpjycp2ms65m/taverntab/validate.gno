package taverntab

import (
	"strconv"
	"strings"
)

// validAddress reports whether s is a well-formed gno.land account
// address: bech32 (BIP-173) with human-readable part "g", a 20-byte
// payload, and a correct checksum. Checking the checksum on-chain
// matters here: a tab member typed with one wrong character would
// otherwise be an address nobody controls, and every ugnot the plan
// sends them would be gone for good. A typo should be a rejected
// transaction, not a donation to the void.
func validAddress(s string) bool {
	// "g1" + 32 payload chars (20 bytes) + 6 checksum chars.
	if len(s) != 40 || s[0] != 'g' || s[1] != '1' {
		return false
	}
	const charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
	values := make([]int, 0, 44)
	// hrpExpand("g") = [3, 0, 7]
	values = append(values, 3, 0, 7)
	for i := 2; i < len(s); i++ {
		v := strings.IndexByte(charset, s[i])
		if v < 0 {
			return false
		}
		values = append(values, v)
	}
	return bech32Polymod(values) == 1
}

func bech32Polymod(values []int) int {
	generators := []int{0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3}
	chk := 1
	for _, v := range values {
		top := chk >> 25
		chk = ((chk & 0x1ffffff) << 5) ^ v
		for i := 0; i < 5; i++ {
			if (top>>uint(i))&1 == 1 {
				chk ^= generators[i]
			}
		}
	}
	return chk
}

// cleanText trims a user-supplied label and enforces a byte limit.
// Content itself is left alone at write time — the chain should
// record what people said — and neutralised at render time by
// mdEscape, which is the layer that knows the output format.
func cleanText(field, s string, maxBytes int, required bool) string {
	s = strings.TrimSpace(s)
	if required && s == "" {
		panic(field + " must not be empty")
	}
	if len(s) > maxBytes {
		panic(field + " is too long (max " + strconv.Itoa(maxBytes) + " bytes)")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			panic(field + " must not contain control characters")
		}
	}
	return s
}

// mdEscape makes user text safe to embed in the Markdown that
// Render returns: no table break-outs with "|", no fake links,
// headings, images or HTML. A tab called
// `x | [claim your prize](https://evil)` renders as boring text.
func mdEscape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\', '`', '*', '_', '~', '|', '[', ']', '(', ')', '#', '<', '>', '!':
			b.WriteByte('\\')
			b.WriteByte(c)
		case '\n', '\r', '\t':
			b.WriteByte(' ')
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

// splitCSV splits on commas, trims spaces and drops empty fields,
// so "a, b,,c " behaves the way a human typing a CLI argument
// expects.
func splitCSV(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

// formatGNOT renders ugnot as a human amount: 12345678 -> "12.345678",
// 5000000 -> "5", -1 -> "-0.000001". No floats anywhere near money.
func formatGNOT(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return sign + strconv.FormatInt(whole, 10)
	}
	digits := strconv.FormatInt(frac, 10)
	for len(digits) < 6 {
		digits = "0" + digits
	}
	digits = strings.TrimRight(digits, "0")
	return sign + strconv.FormatInt(whole, 10) + "." + digits
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
