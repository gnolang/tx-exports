package noren

import (
	"errors"
	"strings"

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

// CheckLine validates one line of user text: not empty, at most max
// characters, and free of line breaks and control characters.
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
	if sanitize.URL(u) == "" {
		return ErrBadURL
	}
	return nil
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
		return nil
	}
	for _, h := range avatarHosts {
		if strings.HasPrefix(a, h) && len(a) > len(h) {
			return nil
		}
	}
	return ErrBadAvatar
}
