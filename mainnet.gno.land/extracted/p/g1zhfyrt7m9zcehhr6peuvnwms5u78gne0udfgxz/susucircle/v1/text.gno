package susucircle

import (
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// MaxNameLen bounds circle names, in characters.
const MaxNameLen = 40

var (
	ErrEmptyName   = errors.New("susucircle: give the circle a name")
	ErrLongName    = errors.New("susucircle: circle names are at most 40 characters")
	ErrInvalidName = errors.New("susucircle: circle names cannot contain control characters")
)

// CleanName trims a proposed circle name, collapses runs of whitespace and
// rejects anything empty, too long, invalid UTF-8 or containing control
// characters. Markdown is escaped separately at render time.
func CleanName(name string) (string, error) {
	if !utf8.ValidString(name) {
		return "", ErrInvalidName
	}
	for _, r := range name {
		if unicode.IsControl(r) && r != ' ' && r != '\t' {
			return "", ErrInvalidName
		}
	}
	name = strings.Join(strings.Fields(name), " ")
	if name == "" {
		return "", ErrEmptyName
	}
	if utf8.RuneCountInString(name) > MaxNameLen {
		return "", ErrLongName
	}
	return name, nil
}

// EscapeMarkdown makes user text inert inside gnoweb markdown: every
// character that can open a link, image, emphasis, heading, table cell or
// HTML tag is backslash-escaped, and newlines are flattened so text cannot
// start a new block.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+',
			'-', '.', '!', '|', '<', '>', '~', '&', '"', '\'', '$', ':', '=':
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

// FormatUgnot renders an amount for people: 1500000 -> "1.5 GNOT",
// 2500 -> "0.0025 GNOT". Trailing zeros are dropped.
func FormatUgnot(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	out := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-padded to 6
		out += "." + strings.TrimRight(f, "0")
	}
	if neg {
		out = "-" + out
	}
	return out + " GNOT"
}

// ProgressBar draws filled/total as a fixed-width bar of blocks, e.g.
// "▰▰▱▱" for 2 of 4.
func ProgressBar(filled, total int) string {
	if total <= 0 {
		return ""
	}
	if filled < 0 {
		filled = 0
	}
	if filled > total {
		filled = total
	}
	return strings.Repeat("▰", filled) + strings.Repeat("▱", total-filled)
}

// FormatDuration renders a span for people, to the two largest units:
// "3d 4h", "2h 15m", "9m", "40s". Negative spans are shown as positive;
// callers say "ago" or "left" themselves.
func FormatDuration(d time.Duration) string {
	if d < 0 {
		d = -d
	}
	secs := int64(d / time.Second)
	days, secs := secs/86400, secs%86400
	hours, secs := secs/3600, secs%3600
	mins, secs := secs/60, secs%60
	switch {
	case days > 0:
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h"
	case hours > 0:
		return strconv.FormatInt(hours, 10) + "h " + strconv.FormatInt(mins, 10) + "m"
	case mins > 0:
		return strconv.FormatInt(mins, 10) + "m"
	}
	return strconv.FormatInt(secs, 10) + "s"
}

func itoa(n int) string { return strconv.Itoa(n) }
