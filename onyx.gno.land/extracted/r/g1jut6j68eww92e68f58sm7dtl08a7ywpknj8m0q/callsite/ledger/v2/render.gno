package ledger

import (
	"strconv"
	"strings"
)

// gnoweb accepts rooted Gno URLs for links inside rendered Markdown.
const nativeBase = "/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v2"

func diffLink(r Receipt) string { return "[" + r.Title + "](" + nativeBase + ":diff/" + r.ID + ")" }

func callerLink(id string, c Caller) string {
	return "[" + c.Label + "](" + nativeBase + ":caller/" + id + "/" + c.ID + ")"
}

func diffPage(e entry) string {
	r := e.data
	var b strings.Builder
	b.WriteString("# " + r.Title + "\n\n[Callsite Ledger](" + nativeBase + ")\n\n")
	b.WriteString("## Version paths\n\n    " + r.OldPath + "\n    " + r.NewPath + "\n\n")
	b.WriteString("## Source snapshot\n\nChain " + r.ChainID + " · requested height " + strconv.Itoa(r.Height) +
		"\n\nBlock ID\n\n    " + r.BlockID + "\n\nReceipt SHA-256\n\n    " + e.fingerprint + "\n\n")
	b.WriteString("## Callers\n\n")
	for _, c := range r.Callers {
		b.WriteString("- " + callerLink(r.ID, c) + " · " + string(c.Status) + " · " + c.File + ":" + strconv.Itoa(c.CallLine) + "\n")
	}
	b.WriteString("\n## Signature changes\n\n")
	if len(r.Changes) == 0 { b.WriteString("Exported function signatures are unchanged.\n\n") }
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
	if s == "" { return "(absent)" }
	return s
}

func lineLink(c Caller, n int) string {
	return "[L" + strconv.Itoa(n) + "](/" + strings.TrimPrefix(c.Path, "gno.land/") + "$source&file=" + c.File + "#L" + strconv.Itoa(n) + ")"
}

func callerPage(e entry, c Caller) string {
	r := e.data
	out := "# " + c.Label + "\n\n" + diffLink(r) + "\n\n**" + string(c.Status) + "** · " + c.Reason +
		"\n\n" + c.Path + "/" + c.File + "\n\n| Source role | Line |\n|---|---|\n"
	if c.ImportLine > 0 { out += "| Import | " + lineLink(c, c.ImportLine) + " |\n" }
	if c.CallLine > 0 { out += "| Call | " + lineLink(c, c.CallLine) + " |\n" }
	if c.CallbackLine > 0 { out += "| Callback definition | " + lineLink(c, c.CallbackLine) + " |\n" }
	return out + "\nRequested height " + strconv.Itoa(r.Height) + " on " + r.ChainID +
		". Source links open the current public file.\n\nReceipt SHA-256\n\n    " + e.fingerprint + "\n"
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		var b strings.Builder
		b.WriteString("# Callsite Ledger\n\nReview a dependency upgrade at its callsite.\n\n")
		for _, id := range order {
			r := entries[id].data
			b.WriteString("## " + diffLink(r) + "\n\n")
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
			if len(parts) == 2 && parts[0] == "diff" { return diffPage(e) }
			if len(parts) == 3 && parts[0] == "caller" {
				for _, c := range e.data.Callers {
					if c.ID == parts[2] { return callerPage(e, c) }
				}
			}
		}
	}
	return "# Receipt unavailable\n\n[Open Callsite Ledger](" + nativeBase + ")"
}
