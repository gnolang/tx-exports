package shingle

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Sign renders the card as gnoweb markdown: the name as a heading, the badge
// (e.g. "VERIFIED"), the description as a blockquote and a "Menu" table of
// skills. Every field is escaped as inline text, so no field can open a
// link, image, HTML tag or new block; write skills are marked "you sign",
// except write skills tagged "operator", which are marked "operator only".
func (c *Card) Sign(badge string) string {
	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(sanitize.InlineText(c.name))
	b.WriteString("\n\n**")
	b.WriteString(sanitize.InlineText(badge))
	b.WriteString("**\n\n")
	writeQuote(&b, c.description)
	b.WriteString("\n## Menu\n\n")
	b.WriteString("| Skill | Kind | Function |\n")
	b.WriteString("| --- | --- | --- |\n")
	for _, s := range c.skills {
		kind := string(s.Kind)
		if s.Kind == Write {
			kind = "write, you sign"
			if hasString(s.Tags, "operator") {
				kind = "operator only"
			}
		}
		b.WriteString("| ")
		b.WriteString(sanitize.TableCell(s.Name))
		b.WriteString(" | ")
		b.WriteString(sanitize.TableCell(kind))
		b.WriteString(" | ")
		b.WriteString(sanitize.TableCell(signature(s)))
		b.WriteString(" |\n")
	}
	return b.String()
}

// writeQuote writes text as a blockquote, one "> " line per input line,
// each line escaped with InlineText. Blockquote is not used because it keeps
// inline links and images.
func writeQuote(b *strings.Builder, text string) {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	for _, line := range strings.Split(text, "\n") {
		if line == "" {
			b.WriteString(">\n")
			continue
		}
		b.WriteString("> ")
		b.WriteString(sanitize.InlineText(line))
		b.WriteString("\n")
	}
}

// signature returns "Function(name type, ...)".
func signature(s Skill) string {
	parts := make([]string, len(s.Params))
	for i, p := range s.Params {
		parts[i] = strings.TrimSpace(p.Name + " " + p.Type)
	}
	return s.Function + "(" + strings.Join(parts, ", ") + ")"
}
