package launchpad

import "strings"

// reservedSymbols cannot be launched, so nobody can pass a launch off as a
// native coin or a well known asset.
var reservedSymbols = []string{"GNOT", "UGNOT", "GNO", "USDC", "USDT", "DAI", "ETH", "WETH", "BTC", "WBTC", "ATOM", "SOL"}

func validateSymbol(s string) {
	if len(s) < minSymbolLen || len(s) > maxSymbolLen {
		panic("launchpad: symbol must be 2 to 10 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'A' && c <= 'Z') && !(c >= '0' && c <= '9') {
			panic("launchpad: symbol can only use capital letters A-Z and digits")
		}
	}
	for _, r := range reservedSymbols {
		if s == r {
			panic("launchpad: that symbol is reserved")
		}
	}
}

func validateName(s string) {
	if len(s) < 1 || len(s) > maxNameLen {
		panic("launchpad: name must be 1 to 32 characters")
	}
	if s[0] == ' ' || s[len(s)-1] == ' ' {
		panic("launchpad: name cannot start or end with a space")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '.' || c == '_' || c == '-'
		if !ok {
			panic("launchpad: name can only use letters, digits, spaces and . _ -")
		}
	}
}

// validateDescription accepts printable ASCII only, without angle brackets.
// Everything shown on the Render page is also escaped.
func validateDescription(s string) {
	if len(s) > maxDescLen {
		panic("launchpad: description is limited to 280 characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c > 0x7e || c == '<' || c == '>' {
			panic("launchpad: description must be printable ASCII without < or >")
		}
	}
}

// mdEscape escapes the characters that Markdown treats as syntax.
func mdEscape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '<', '>', '&', '!', '~':
			b.WriteByte('\\')
		}
		if c < 0x20 || c == 0x7f {
			b.WriteByte(' ')
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}

func mdCode(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return "`" + s + "`"
}
