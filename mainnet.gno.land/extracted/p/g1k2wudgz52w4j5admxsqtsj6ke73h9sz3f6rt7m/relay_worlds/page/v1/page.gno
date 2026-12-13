// Package page writes the Markdown that gnoweb shows on a realm's page.
// It uses gnoweb's own blocks (buttons, alerts, frames, columns and icons),
// so every realm in a world reads the same way. Text from outside the
// package, such as a guest room's title, goes through Text first.
package page

import (
	"strconv"
	"strings"
)

// Alert kinds that gnoweb draws.
const (
	Note    = "NOTE"
	Info    = "INFO"
	Tip     = "TIP"
	Success = "SUCCESS"
	Warning = "WARNING"
	Caution = "CAUTION"
)

// Text escapes a value for inline Markdown, a table cell included.
// A line break becomes a space, so the value cannot start a new block.
func Text(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|', '~', '!', '(', ')', '{', '}', '&':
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

// Web is a realm path as gnoweb links it: "gno.land/r/x" becomes "/r/x".
func Web(path string) string {
	return strings.TrimPrefix(path, "gno.land")
}

// At is a link to one of a realm's pages: the path after the colon.
func At(pkg, path string) string {
	if path == "" {
		return Web(pkg)
	}
	return Web(pkg) + ":" + path
}

// Help is the realm's transaction form for fn, with arguments filled in.
// args alternate name and value.
func Help(pkg, fn string, args ...string) string {
	href := Web(pkg) + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		href += "&" + args[i] + "=" + query(args[i+1])
	}
	return href
}

// Link is a Markdown link with escaped text.
func Link(label, href string) string {
	return "[" + Text(label) + "](" + href + ")"
}

// Button is a link drawn as a button. variant is "", "outline", or an alert kind.
func Button(href, label, variant string) string {
	tag := `<gno-button href="` + attr(href) + `" label="` + attr(label) + `"`
	if variant != "" {
		tag += ` variant="` + attr(strings.ToLower(variant)) + `"`
	}
	return tag + " />"
}

// Buttons puts buttons on one line, as one paragraph.
func Buttons(buttons ...string) string {
	return strings.Join(buttons, " ") + "\n\n"
}

// Icon is one of gnoweb's icons, decorative.
func Icon(name string) string {
	return `<gno-icon name="` + attr(name) + `" />`
}

// Alert is a titled box. body is Markdown and may hold several paragraphs and buttons.
func Alert(kind, title, body string) string {
	out := "> [!" + kind + "] " + title + "\n"
	body = strings.TrimRight(body, "\n")
	if body == "" {
		return out + "\n"
	}
	for _, line := range strings.Split(body, "\n") {
		if line == "" {
			out += ">\n"
			continue
		}
		out += "> " + line + "\n"
	}
	return out + "\n"
}

// Table is a Markdown table. Cells are Markdown and must already be escaped.
func Table(head []string, rows [][]string) string {
	out := "| " + strings.Join(head, " | ") + " |\n|"
	for range head {
		out += " --- |"
	}
	out += "\n"
	for _, row := range rows {
		out += "| " + strings.Join(row, " | ") + " |\n"
	}
	return out + "\n"
}

// Facts is a list of names and values.
func Facts(pairs ...string) string {
	out := ""
	for i := 0; i+1 < len(pairs); i += 2 {
		out += "- **" + pairs[i] + "** · " + pairs[i+1] + "\n"
	}
	return out + "\n"
}

// Frame is a bordered block.
func Frame(body string) string {
	return "<gno-frame>\n\n" + strings.TrimRight(body, "\n") + "\n\n</gno-frame>\n\n"
}

// Columns lays blocks side by side on a wide screen and stacks them on a narrow one.
func Columns(cols ...string) string {
	out := "<gno-columns>\n\n"
	for i, col := range cols {
		if i > 0 {
			out += "<gno-columns-sep />\n\n"
		}
		out += strings.TrimRight(col, "\n") + "\n\n"
	}
	return out + "</gno-columns>\n\n"
}

// Trail is the line of links above a page's heading, ending with the current page.
// items alternate label and href; the last label has no href.
func Trail(items ...string) string {
	var parts []string
	for i := 0; i < len(items); i += 2 {
		if i+1 < len(items) && items[i+1] != "" {
			parts = append(parts, Link(items[i], items[i+1]))
		} else {
			parts = append(parts, Text(items[i]))
		}
	}
	return strings.Join(parts, " / ") + "\n\n"
}

// Addr is a wallet address shortened for a table, linked to its profile.
func Addr(a address) string {
	s := a.String()
	if s == "" {
		return "—"
	}
	short := s
	if len(s) > 14 {
		short = s[:8] + "…" + s[len(s)-4:]
	}
	return "[" + short + "](/u/" + s + ")"
}

// Player is a player's name linked to their wallet's profile, or the short address while the
// wallet has no name yet. Names come from the names realm, which this package cannot import.
func Player(name string, a address) string {
	if name == "" || a.String() == "" {
		return Addr(a)
	}
	return "[" + Text(name) + "](/u/" + a.String() + ")"
}

// Block is a block height, linked to nothing: gnoweb has no block page.
func Block(height int64) string {
	if height <= 0 {
		return "—"
	}
	return "block " + strconv.FormatInt(height, 10)
}

// Count is n and the noun, with an s when n is not 1.
func Count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}

func attr(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

func query(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' || c == '/' || c == ':'
		if ok {
			b.WriteByte(c)
			continue
		}
		b.WriteString("%" + string("0123456789ABCDEF"[c>>4]) + string("0123456789ABCDEF"[c&15]))
	}
	return b.String()
}

// Tier is a tier id as a title: "gentle" becomes "Gentle".
func Tier(id string) string {
	if id == "" {
		return ""
	}
	return strings.ToUpper(id[:1]) + Text(id[1:])
}

// Failure is why a run ended, as the record and the floor rooms name it.
func Failure(reason string) string {
	switch reason {
	case "attempts":
		return "The attempts ran out."
	case "budget":
		return "The block budget ran out."
	case "keys":
		return "Both floor keys were lost."
	default:
		return "The run ended."
	}
}

// Verdict is a versus game's result. winner is "a", "b", or "" for a draw.
func Verdict(winner, how string) string {
	who := "A draw"
	switch winner {
	case "a":
		who = "Player A wins"
	case "b":
		who = "Player B wins"
	}
	switch how {
	case "mate":
		return who + " by checkmate."
	case "time":
		return who + " on time."
	case "resign":
		return who + " by resignation."
	case "agreed":
		return who + " by agreement."
	case "stalemate":
		return who + " by stalemate."
	case "material":
		return who + ": too little left to mate."
	case "repetition":
		return who + ": the same position three times."
	case "fifty":
		return who + ": fifty moves without a capture or a pawn move."
	default:
		return who + "."
	}
}
