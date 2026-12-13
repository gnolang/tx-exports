package core

// ValidCode reports whether code can name a seat: 3 to 24 lowercase letters,
// digits or hyphens, starting with a letter or digit. The charset keeps
// codes short and neutral; it is not a place for names or words that say
// who is behind the seat.
func ValidCode(code string) bool {
	if len(code) < 3 || len(code) > 24 {
		return false
	}
	return isAlnum(code[0]) && isLower(code, "-")
}

// ValidRef reports whether ref can name a record: 1 to 64 lowercase letters,
// digits, dots, hyphens, colons or underscores, starting with a letter or
// digit. A reference is an identifier, never a description.
func ValidRef(ref string) bool {
	if len(ref) < 1 || len(ref) > 64 {
		return false
	}
	return isAlnum(ref[0]) && isLower(ref, ".-_:")
}

// ValidDigest reports whether s is a SHA-256 digest written as 64 lowercase
// hex characters.
func ValidDigest(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if !isHex(s[i]) {
			return false
		}
	}
	return true
}

func isAlnum(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
}

func isHex(c byte) bool {
	return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
}

// isLower reports whether every byte of s is a lowercase letter, a digit or
// one of the extra ASCII characters in extra.
func isLower(s string, extra string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if isAlnum(c) {
			continue
		}
		ok := false
		for j := 0; j < len(extra); j++ {
			if c == extra[j] {
				ok = true
				break
			}
		}
		if !ok {
			return false
		}
	}
	return true
}
