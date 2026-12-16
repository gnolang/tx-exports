package noren

import (
	"encoding/base64"
	"errors"
	"strings"
	"unicode"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Validation errors. Callers compare with == or errors.Is.
var (
	ErrTooLong       = errors.New("noren: text is too long")
	ErrEmpty         = errors.New("noren: text is empty")
	ErrControlChars  = errors.New("noren: text has line breaks or control characters")
	ErrBadURL        = errors.New("noren: links must be http:// or https:// addresses")
	ErrBadAvatar     = errors.New("noren: photos must be ipfs://, an SVG data URI, or a GitHub or imgur image")
	ErrTooMany       = errors.New("noren: too many items")
	ErrUnknownTheme  = errors.New("noren: unknown curtain")
	ErrUnknownUnit   = errors.New("noren: unknown tip unit")
	ErrUnknownSlot   = errors.New("noren: unknown page field")
	ErrUnknownSocial = errors.New("noren: unknown social link kind")
	ErrSocialHost    = errors.New("noren: that address is not on this site")
	ErrDuplicate     = errors.New("noren: the same entry is listed twice")
	ErrUnknownLayout = errors.New("noren: unknown layout")
)

// runeLen counts characters, so a limit means the same for any language.
func runeLen(s string) int {
	return len([]rune(s))
}

// hasControl reports line breaks, tabs and other control characters, which
// would let text break out of its line in the rendered page.
func hasControl(s string) bool {
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) || r == 0x2028 || r == 0x2029 {
			return true
		}
	}
	return false
}

// hiddenOrFlipping reports characters that make text say something other than
// what it shows (audit PAGE-5): the bidirectional overrides and isolates,
// which reorder what follows them, and the invisible zero-width space, word
// joiner and byte-order mark. The zero-width joiner and non-joiner stay
// allowed: emoji sequences and several scripts need them.
func hiddenOrFlipping(r rune) bool {
	return (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0x200b || r == 0x2060 || r == 0xfeff
}

// CheckLine validates one line of user text: not empty, at most max
// characters, free of line breaks and control characters, of characters
// that hide or reorder text, and not starting with a character that shows
// nothing on its own (a joiner, a mark or a variation selector).
func CheckLine(s string, max int) error {
	if strings.TrimSpace(s) == "" {
		return ErrEmpty
	}
	if runeLen(s) > max {
		return ErrTooLong
	}
	if hasControl(s) {
		return ErrControlChars
	}
	for i, r := range s {
		if hiddenOrFlipping(r) {
			return ErrControlChars
		}
		if i == 0 && (r == 0x200c || r == 0x200d || unicode.IsMark(r) || (r >= 0xfe00 && r <= 0xfe0f)) {
			return ErrControlChars
		}
	}
	return nil
}

// CheckOptionalLine is CheckLine that also accepts the empty string.
func CheckOptionalLine(s string, max int) error {
	if s == "" {
		return nil
	}
	return CheckLine(s, max)
}

// CheckURL accepts an absolute http or https URL with a host, at most
// MaxURLLen characters, with no spaces or control characters.
func CheckURL(u string) error {
	if u == "" || runeLen(u) > MaxURLLen || hasControl(u) || strings.ContainsAny(u, " <>\"'`\\") {
		return ErrBadURL
	}
	rest := ""
	switch {
	case strings.HasPrefix(u, "https://"):
		rest = u[len("https://"):]
	case strings.HasPrefix(u, "http://"):
		rest = u[len("http://"):]
	default:
		return ErrBadURL
	}
	host := rest
	if i := strings.IndexAny(rest, "/?#"); i >= 0 {
		host = rest[:i]
	}
	if host == "" || strings.HasPrefix(host, ".") || strings.Contains(host, "@") {
		return ErrBadURL
	}
	if !publicHost(host) {
		return ErrBadURL
	}
	for _, r := range u {
		if hiddenOrFlipping(r) || r == 0x200c || r == 0x200d || r == 0x200e || r == 0x200f {
			return ErrBadURL
		}
	}
	if sanitize.URL(u) == "" {
		return ErrBadURL
	}
	return nil
}

// publicHost accepts a host made of ASCII letters, digits, hyphens and dots,
// with at least one dot, that is not an IP address or localhost, and an
// optional port (audit PAGE-6). A name in another script is written in its
// ASCII form (xn--…), so a look-alike of a known site cannot pass for it.
func publicHost(host string) bool {
	if i := strings.LastIndex(host, ":"); i >= 0 {
		port := host[i+1:]
		if port == "" || len(port) > 5 {
			return false
		}
		n := 0
		for _, c := range port {
			if c < '0' || c > '9' {
				return false
			}
			n = n*10 + int(c-'0')
		}
		if n == 0 || n > 65535 {
			return false
		}
		host = host[:i]
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if host == "" || !strings.Contains(host, ".") || host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return false
	}
	digitsAndDots := true
	for _, c := range host {
		switch {
		case c >= 'a' && c <= 'z', c == '-':
			digitsAndDots = false
		case c >= '0' && c <= '9', c == '.':
		default:
			return false
		}
	}
	return !digitsAndDots
}

// plainSVG accepts a base64 SVG that decodes, is an <svg> image, and pulls in
// nothing from elsewhere and runs nothing (audit PAGE-9): no scripts, event
// handlers, foreign content, external images or links. A browser draws an SVG
// photo as an image, which runs no script, but a page should not carry one.
func plainSVG(b64 string) bool {
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil || len(raw) == 0 {
		return false
	}
	s := strings.ToLower(string(raw))
	if !strings.Contains(s, "<svg") {
		return false
	}
	for _, bad := range []string{"<script", "javascript:", "<foreignobject", "<iframe", "<image", "<use", "href=\"http", "href='http", "url(http", "@import", " on"} {
		if bad == " on" {
			// An event handler attribute: on followed by letters and an equals sign.
			for i := 0; i+3 < len(s); i++ {
				if (s[i] == ' ' || s[i] == '\t' || s[i] == '\n') && s[i+1] == 'o' && s[i+2] == 'n' {
					j := i + 3
					for j < len(s) && s[j] >= 'a' && s[j] <= 'z' {
						j++
					}
					if j > i+3 && j < len(s) && s[j] == '=' {
						return false
					}
				}
			}
			continue
		}
		if strings.Contains(s, bad) {
			return false
		}
	}
	return true
}

// avatarHosts are the image hosts gnoweb's content security policy allows
// (gno.land/cmd/gnoweb cspImgHost), besides IPFS and SVG data URIs.
var avatarHosts = []string{
	"https://avatars.githubusercontent.com/",
	"https://i.imgur.com/",
}

// CheckAvatar accepts an empty avatar (the page shows Koban, Noren's cat),
// an ipfs:// image, a base64 SVG data URI, or an image on a host gnoweb loads.
func CheckAvatar(a string) error {
	if a == "" {
		return nil
	}
	if runeLen(a) > MaxAvatarLen || hasControl(a) || strings.ContainsAny(a, " <>\"'`\\()") {
		return ErrBadAvatar
	}
	if strings.HasPrefix(a, "ipfs://") && len(a) > len("ipfs://") {
		return nil
	}
	if strings.HasPrefix(a, "data:image/svg+xml;base64,") && len(a) > len("data:image/svg+xml;base64,") {
		if !plainSVG(a[len("data:image/svg+xml;base64,"):]) {
			return ErrBadAvatar
		}
		return nil
	}
	for _, h := range avatarHosts {
		if strings.HasPrefix(a, h) && len(a) > len(h) {
			return nil
		}
	}
	return ErrBadAvatar
}
