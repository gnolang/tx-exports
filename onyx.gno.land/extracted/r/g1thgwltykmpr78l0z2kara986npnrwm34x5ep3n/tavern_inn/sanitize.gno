package tavern_inn

import "unicode/utf8"

const (
	noteRunes     = 120
	noteBytes     = 240
	nicknameRunes = 24
	nicknameBytes = 96
)

func validDrink(drink string) bool {
	switch drink {
	case "ale", "mead", "cider", "tea", "coffee":
		return true
	default:
		return false
	}
}

func validateNote(note string) {
	if !validText(note, 0, noteRunes, noteBytes) {
		panic("note must be at most 120 safe characters and 240 bytes")
	}
}

func validText(text string, minRunes, maxRunes, maxBytes int) bool {
	if len(text) > maxBytes || !utf8.ValidString(text) {
		return false
	}
	count := utf8.RuneCountInString(text)
	if count < minRunes || count > maxRunes {
		return false
	}
	for _, char := range text {
		if char < 0x20 || char == 0x7f {
			return false
		}
		switch char {
		case '<', '>', '|', '`', '[', ']', '(', ')':
			return false
		}
	}
	return true
}

func validAddress(addr address) bool {
	return len(addr.String()) == 40 && addr.IsValid()
}
