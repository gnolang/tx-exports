package leashpolicy

// Sanitize makes untrusted text safe to embed in gnoweb Markdown inside inline code.
// Strips Markdown/HTML control chars, backticks, control chars, and Unicode bidi/zero-width
// characters (Trojan-Source style spoofing), trims, and caps at MaxMemoRunes runes.
func Sanitize(s string) string {
	out := make([]rune, 0, MaxMemoRunes)
	for _, r := range s {
		if len(out) >= MaxMemoRunes {
			break
		}
		if isStripped(r) {
			continue
		}
		out = append(out, r)
	}
	// trim spaces
	start, end := 0, len(out)
	for start < end && out[start] == ' ' {
		start++
	}
	for end > start && out[end-1] == ' ' {
		end--
	}
	return string(out[start:end])
}

func isStripped(r rune) bool {
	switch r {
	case '[', ']', '(', ')', '<', '>', '|', '#', '`', '\\', '*', '_', '~':
		return true
	}
	if r < 0x20 || r == 0x7f {
		return true // includes \n \r \t
	}
	if (r >= 0x200B && r <= 0x200F) || (r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069) || r == 0xFEFF {
		return true
	}
	return false
}
