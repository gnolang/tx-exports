// Package notice defines what a Crier notice is and how to check one.
//
// It is pure: no state, no realm, no coins. Any realm can import it to build
// a notice the same way Crier will validate it, and to render notices with
// the same escaping rules.
package notice

import (
	"strings"
)

// Kind says what a notice asks of the reader.
type Kind string

const (
	// Action: the reader has to do something (pay a round, reveal a move, claim).
	Action Kind = "action"
	// Payment: coins moved to or from the reader.
	Payment Kind = "payment"
	// Governance: a proposal, a vote, a deadline in a DAO.
	Governance Kind = "governance"
	// Info: anything else worth knowing.
	Info Kind = "info"
)

// Limits. A notice is stored on chain and every byte costs a storage deposit,
// so these are deliberately small.
const (
	MaxTitleLen = 140
	MaxBodyLen  = 280
	MaxLinkLen  = 256
)

// ValidKind reports whether k is one of the four kinds.
func ValidKind(k Kind) bool {
	switch k {
	case Action, Payment, Governance, Info:
		return true
	}
	return false
}

// Check returns an error message for an invalid notice, or "" if it is valid.
// It does not panic, so a calling realm can decide what to do.
func Check(kind Kind, title, body, link string) string {
	if !ValidKind(kind) {
		return "unknown kind: " + string(kind)
	}
	title = strings.TrimSpace(title)
	if title == "" {
		return "empty title"
	}
	if len(title) > MaxTitleLen {
		return "title too long"
	}
	if len(body) > MaxBodyLen {
		return "body too long"
	}
	if hasControl(title) || hasControl(body) {
		return "control characters are not allowed"
	}
	if link != "" {
		if msg := CheckLink(link); msg != "" {
			return msg
		}
	}
	return ""
}

// CheckLink accepts only links that stay on the chain's own web view:
// a realm or package path ("/r/...", "/p/..."), optionally with a render
// path (":...") or an action query ("$help&func=..."). External URLs are
// refused, so a notice can never send a reader to a phishing site.
func CheckLink(link string) string {
	if len(link) > MaxLinkLen {
		return "link too long"
	}
	if !strings.HasPrefix(link, "/r/") && !strings.HasPrefix(link, "/p/") && !strings.HasPrefix(link, "/u/") {
		return "link must start with /r/, /p/ or /u/"
	}
	if strings.Contains(link, "//") || strings.Contains(link, "..") {
		return "link must be a plain chain path"
	}
	for _, r := range link {
		if r <= ' ' || r == '"' || r == '<' || r == '>' || r == '\\' || r == '`' || r == '(' || r == ')' {
			return "link has an illegal character"
		}
	}
	return ""
}

// LinkFromPkgPath turns "gno.land/r/foo/bar" into "/r/foo/bar".
// Anything not under gno.land is returned unchanged.
func LinkFromPkgPath(pkgPath string) string {
	if strings.HasPrefix(pkgPath, "gno.land/") {
		return pkgPath[len("gno.land"):]
	}
	return pkgPath
}

// ActionLink builds a link to gnoweb's action page for a realm function,
// with arguments pre-filled: /r/foo$help&func=Pay&round=3
// Argument names and values must be plain (letters, digits, - _ .).
func ActionLink(pkgPath, fn string, args ...string) string {
	var b strings.Builder
	b.WriteString(LinkFromPkgPath(pkgPath))
	b.WriteString("$help&func=")
	b.WriteString(fn)
	for i := 0; i+1 < len(args); i += 2 {
		b.WriteString("&")
		b.WriteString(args[i])
		b.WriteString("=")
		b.WriteString(args[i+1])
	}
	return b.String()
}

// EscapeMarkdown makes untrusted text safe to drop into gnoweb markdown:
// no links, no html, no gno-* tags, no headings, no tables.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '<', '>', '~':
			b.WriteRune('\\')
			b.WriteRune(r)
		case '\n', '\r', '\t':
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func hasControl(s string) bool {
	for _, r := range s {
		if r < 0x20 && r != '\n' {
			return true
		}
		if r == 0x7f {
			return true
		}
	}
	return false
}
