package ledger

import (
	"strconv"
	"strings"
)

// gnoweb accepts rooted Gno URLs for links inside rendered Markdown.
const nativeBase = "/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v3"

func diffLink(e entry) string {
	return "[" + plain(e.data.Title) + "](" + nativeBase + ":diff/" + e.key + ")"
}

// Neutralize Markdown delimiters in free-form titles, labels and reasons.
func plain(s string) string {
	var b strings.Builder
	for _, ch := range s {
		switch ch {
		case '\r', '\n':
			b.WriteByte(' ')
		case '\\', '[', ']', '(', ')', '*', '_', '<', '>', '`', '#', '|', '!':
			b.WriteByte('\\')
			b.WriteRune(ch)
		default:
			b.WriteRune(ch)
		}
	}
	return b.String()
}

func attribution(e entry) string {
	label := e.publisher
	if e.official {
		label = "official"
	}
	return "Publisher: " + label + " | Independent confirmations: " + strconv.Itoa(len(e.confirmed))
}

func callerLink(id string, c Caller) string {
	return "[" + plain(c.Label) + "](" + nativeBase + ":caller/" + id + "/" + c.ID + ")"
}

func diffPage(e entry) string {
	r := e.data
	var b strings.Builder
	b.WriteString("# " + plain(r.Title) + "\n\n[Callsite Ledger](" + nativeBase + ")\n\n")
	b.WriteString(attribution(e) + "\n\n## Version paths\n\n    " + r.OldPath + "\n    " + r.NewPath + "\n\n")
	b.WriteString("## Source snapshot\n\nChain " + r.ChainID + " · requested height " + strconv.Itoa(r.Height) +
		"\n\nBlock ID\n\n    " + r.BlockID + "\n\nReceipt SHA-256\n\n    " + e.fingerprint + "\n\n")
	b.WriteString("## Callers\n\n")
	for _, c := range r.Callers {
		b.WriteString("- " + callerLink(e.key, c) + " · " + string(c.Status) + " · " + c.File + ":" + strconv.Itoa(c.CallLine) + "\n")
	}
	b.WriteString("\n## Signature changes\n\n")
	if len(r.Changes) == 0 {
		b.WriteString("Exported function signatures are unchanged.\n\n")
	}
	for _, change := range r.Changes {
		b.WriteString("### " + change.Symbol + "\n\nBefore\n\n    " + displaySig(change.Old) +
			"\n\nAfter\n\n    " + displaySig(change.New) + "\n\n")
	}
	b.WriteString("## File SHA-256\n\n")
	for _, f := range r.Files {
		b.WriteString(f.Path + "/" + f.Name + "\n\n    " + f.SHA256 + "\n\n")
	}
	return b.String()
}

func displaySig(s string) string {
	if s == "" {
		return "(absent)"
	}
	return s
}

func lineLink(c Caller, n int) string {
	return "[L" + strconv.Itoa(n) + "](/" + strings.TrimPrefix(c.Path, "gno.land/") + "$source&file=" + c.File + "#L" + strconv.Itoa(n) + ")"
}

func callerPage(e entry, c Caller) string {
	r := e.data
	out := "# " + plain(c.Label) + "\n\n" + diffLink(e) + "\n\n**" + string(c.Status) + "** · " + plain(c.Reason) +
		"\n\n" + c.Path + "/" + c.File + "\n\n| Source role | Line |\n|---|---|\n"
	if c.ImportLine > 0 {
		out += "| Import | " + lineLink(c, c.ImportLine) + " |\n"
	}
	if c.CallLine > 0 {
		out += "| Call | " + lineLink(c, c.CallLine) + " |\n"
	}
	if c.CallbackLine > 0 {
		out += "| Callback definition | " + lineLink(c, c.CallbackLine) + " |\n"
	}
	return out + "\nRequested height " + strconv.Itoa(r.Height) + " on " + r.ChainID +
		". Source links open the current public file.\n\nReceipt SHA-256\n\n    " + e.fingerprint + "\n"
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		var b strings.Builder
		b.WriteString("# Callsite Ledger\n\nReview a dependency upgrade at its callsite.\n\n")
		for _, id := range order {
			e := entries[id]
			r := e.data
			b.WriteString("## " + diffLink(e) + "\n\n" + attribution(e) + "\n\n")
			if !e.official {
				continue
			}
			for _, c := range r.Callers {
				b.WriteString("- " + callerLink(id, c) + " · " + string(c.Status) + " · " + c.File + ":" + strconv.Itoa(c.CallLine) + "\n")
			}
			b.WriteString("\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) >= 2 {
		if e, ok := entries[parts[1]]; ok {
			if len(parts) == 2 && parts[0] == "diff" {
				return diffPage(e)
			}
			if len(parts) == 3 && parts[0] == "caller" {
				for _, c := range e.data.Callers {
					if c.ID == parts[2] {
						return callerPage(e, c)
					}
				}
			}
		}
	}
	return "# Receipt unavailable\n\n[Open Callsite Ledger](" + nativeBase + ")"
}
