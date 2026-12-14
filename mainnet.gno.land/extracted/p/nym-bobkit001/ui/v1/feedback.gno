package ui

import "strings"

// Kind is the tone of an alert, badge or button: gnoweb's six alert kinds.
type Kind string

const (
	Note    Kind = "note"
	Info    Kind = "info"
	Tip     Kind = "tip"
	Success Kind = "success"
	Warning Kind = "warning"
	Caution Kind = "caution"
)

// valid returns k if gnoweb knows it, else Note.
func (k Kind) valid() Kind {
	switch k {
	case Note, Info, Tip, Success, Warning, Caution:
		return k
	}
	return Note
}

// Alert is a colored callout with an icon, a title and a body. The title is
// text and the body is markdown.
func Alert(kind Kind, title, body string) string {
	return alert(kind, title, body, false)
}

// FoldedAlert is an Alert that starts collapsed; the reader opens it by
// clicking the title.
func FoldedAlert(kind Kind, title, body string) string {
	return alert(kind, title, body, true)
}

func alert(kind Kind, title, body string, folded bool) string {
	kind = kind.valid()
	head := "> [!" + strings.ToUpper(string(kind)) + "]"
	if folded {
		head += "-"
	}
	if t := Text(title); t != "" {
		head += " " + t
	}
	var b strings.Builder
	b.WriteString(head + "\n")
	body = strings.Trim(body, "\n")
	if body != "" {
		b.WriteString(">\n")
		for _, l := range strings.Split(body, "\n") {
			if l == "" {
				b.WriteString(">\n")
			} else {
				b.WriteString("> " + l + "\n")
			}
		}
	}
	b.WriteString("\n")
	return b.String()
}

// Details is a neutral collapsible block: a clickable summary line that
// opens to show the body. The summary is text and the body is markdown.
func Details(summary, body string, open bool) string {
	s := oneLine(summary)
	if s == "" {
		s = "Details"
	}
	tag := `<gno-details summary="` + attrText(s) + `"`
	if open {
		tag += " open"
	}
	tag += ">"
	return tag + "\n\n" + inner(body) + "</gno-details>\n\n"
}

// Empty is the state shown when a list or page has nothing yet: an icon, a
// title, a line of text and an optional action (usually a Button).
func Empty(icon, title, text, action string) string {
	var parts []string
	head := ""
	if icon != "" {
		head = Icon(icon) + " "
	}
	if t := Bold(title); t != "" {
		head += t
	}
	if head = strings.TrimSpace(head); head != "" {
		parts = append(parts, head)
	}
	if t := Text(text); t != "" {
		parts = append(parts, t)
	}
	if action != "" {
		parts = append(parts, action)
	}
	return Frame(parts...)
}

// attrText makes s safe inside a double-quoted gno-* tag attribute: on one
// line, with quotes, angle brackets and ampersands written as entities.
// gnoweb decodes entities in these attributes.
func attrText(s string) string {
	s = oneLine(stripInvisible(s))
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '"':
			b.WriteString("&quot;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '\'':
			b.WriteString("&#39;")
		case '\t':
			b.WriteByte(' ')
		default:
			if r < 0x20 || r == 0x7f {
				continue
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}

// stripInvisible drops bidi controls and zero-width characters, which could
// make text read differently from how it renders.
func stripInvisible(s string) string {
	clean := true
	for _, r := range s {
		if invisible(r) {
			clean = false
			break
		}
	}
	if clean {
		return s
	}
	var b strings.Builder
	for _, r := range s {
		if !invisible(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func invisible(r rune) bool {
	switch {
	case r >= 0x200B && r <= 0x200F, r >= 0x202A && r <= 0x202E, r >= 0x2060 && r <= 0x2069, r == 0xFEFF, r == 0x061C:
		return true
	}
	return false
}
