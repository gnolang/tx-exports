package owned

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-deleo123/reclaim/terms"
)

// Board is an owned guestbook / post list: the most common pattern for user
// content. Posts are plain text; Render escapes them.
type Board struct {
	store  *OwnedStore
	maxLen int
}

// NewBoard creates a board. maxLen bounds each post (deposit-drain protection).
func NewBoard(t terms.Terms, maxLen int) *Board {
	if maxLen <= 0 {
		maxLen = 280
	}
	return &Board{store: New(t), maxLen: maxLen}
}

// Store exposes the underlying OwnedStore.
func (b *Board) Store() *OwnedStore { return b.store }

// Post adds a post owned by author.
func (b *Board) Post(author address, text string) string {
	text = strings.TrimSpace(text)
	if text == "" {
		panic("board: empty post")
	}
	if len(text) > b.maxLen {
		panic("board: post longer than " + strconv.Itoa(b.maxLen) + " bytes")
	}
	return b.store.Put(author, "", text)
}

// Render renders the newest posts as markdown. Hidden posts show a placeholder.
func (b *Board) Render(offset, limit int, now time.Time) string {
	var sb strings.Builder
	n := 0
	b.store.Iterate(offset, limit, true, func(r Record) bool {
		n++
		sb.WriteString("#### #" + r.ID + " · " + ShortAddr(r.Owner) + "\n\n")
		if r.Hidden {
			sb.WriteString("_Hidden by a moderator")
			if r.HiddenReason != "" {
				sb.WriteString(" (" + Escape(r.HiddenReason) + ")")
			}
			sb.WriteString(". The author's deposit is untouched and only the author can release it._\n\n")
			return false
		}
		sb.WriteString(Escape(r.Value.(string)) + "\n\n")
		if r.Expires != 0 {
			if r.ExpiresAt().After(now) {
				sb.WriteString("_Expires " + r.ExpiresAt().UTC().Format("2006-01-02 15:04 UTC") + "_\n\n")
			} else {
				sb.WriteString("_Expired_\n\n")
			}
		}
		return false
	})
	if n == 0 {
		sb.WriteString("_No posts yet._\n")
	}
	return sb.String()
}

// ShortAddr shortens an address for display.
func ShortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// Escape makes user text safe to embed in gnoweb markdown: it neutralises
// markdown syntax and HTML so user posts can't inject links, images or markup.
func Escape(s string) string {
	var b strings.Builder
	for _, c := range s {
		switch c {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '>', '~':
			b.WriteRune('\\')
			b.WriteRune(c)
		case '<':
			b.WriteString("&lt;")
		case '&':
			b.WriteString("&amp;")
		case '\n', '\r':
			b.WriteRune(' ')
		default:
			b.WriteRune(c)
		}
	}
	return b.String()
}
