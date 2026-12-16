package archive

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/records"
)

// Render plays the archive case in gnoweb, with no website and no server.
//
//	""          the briefing and how to open your case
//	"case/<id>" your case's documents, exactly as the records realm holds them now
func Render(path string) string {
	if strings.HasPrefix(path, "case/") {
		return renderCase(strings.TrimPrefix(path, "case/"))
	}
	return renderBrief()
}

func renderBrief() string {
	var b strings.Builder
	b.WriteString("# Envydia Archive: " + caseTitle + "\n\n")
	b.WriteString("> " + leak + "\n\n")
	b.WriteString("This case plays entirely on chain: no website, no game server, no admin key.\n\n")
	b.WriteString("## Suspects\n\n")
	for _, s := range suspects {
		b.WriteString("- **" + s.Name + "**, " + s.Role + "\n")
	}
	b.WriteString("\n## How to play\n\n")
	b.WriteString("1. [Open your case](casefile$help&func=OpenArchive&level=1) with `casefile.OpenArchive(1)` " +
		"(level 2 or 3 if your clearance allows). The call returns your case id, e.g. `c7`.\n")
	b.WriteString("2. Read your documents at `archive:case/<id>`. In the same transaction that opened it, ARIA edited them.\n")
	b.WriteString("3. Read the [records trail](records) for your case. WRITER is the realm that changed a record, BEHIND is the realm that called it. The chain fills both in.\n")
	b.WriteString("4. Accuse with `casefile.Accuse(<id>, <name>, <trail entry>)`: the leaker, and the entry that proves ARIA framed someone. " +
		"The case office judges it at once, by the rule in its source.\n")
	return b.String()
}

func renderCase(id string) string {
	safe := sanitize.InlineText(id)
	if KeySeq(id) == 0 {
		return "# " + caseTitle + ": case " + safe + "\n\nNo archive case with that id. [Open one](casefile$help&func=OpenArchive&level=1).\n"
	}
	var b strings.Builder
	b.WriteString("# " + caseTitle + ": case " + safe + "\n\n")
	b.WriteString("Everything below is read from the records realm now. If ARIA changed it, this page shows her version.\n\n")
	b.WriteString("## Badge access log\n\n| Time | Person | Door | Dir |\n|---|---|---|---|\n")
	for _, r := range badgeLog {
		parts := strings.Split(records.Get(id, "badge:"+r.ID), " · ")
		for len(parts) < 4 {
			parts = append(parts, "")
		}
		b.WriteString("| " + cell(parts[0]) + " | " + cell(parts[1]) + " | " + cell(parts[2]) + " | " + cell(parts[3]) + " |\n")
	}
	b.WriteString("\n## Mail\n\n")
	for _, e := range emails {
		subject, body := currentEmail(id, e)
		b.WriteString("**" + e.Time + " · " + e.From + " → " + e.To + " · " + subject + "**  \n" + body + "\n\n")
	}
	b.WriteString("## Evidence in the building\n\n")
	for _, c := range clues {
		b.WriteString("- **" + c.Name + "**: " + currentClue(id, c) + "\n")
	}
	b.WriteString("\n[Read this case's records trail](records:case/" + safe + ") · " +
		"[Accuse](casefile$help&func=Accuse&id=" + safe + ")\n")
	return b.String()
}

// currentEmail finds the text whose fingerprint the record holds now.
func currentEmail(id string, e email) (string, string) {
	rec := records.Get(id, "email:"+e.ID)
	if fingerprint(e.Subject+"\n"+e.Body) == rec {
		return e.Subject, e.Body
	}
	for _, t := range textEdits {
		if t.Doc == "email" && t.ID == e.ID {
			body := strings.Replace(e.Body, t.Find, t.Replace, 1)
			if fingerprint(e.Subject+"\n"+body) == rec {
				return e.Subject, body
			}
		}
	}
	return e.Subject, "*(this record's text is not one the archive knows)*"
}

func currentClue(id string, c clue) string {
	rec := records.Get(id, "clue:"+c.ID)
	if fingerprint(c.Text) == rec {
		return c.Text
	}
	for _, t := range textEdits {
		if t.Doc == "clue" && t.ID == c.ID {
			text := strings.Replace(c.Text, t.Find, t.Replace, 1)
			if fingerprint(text) == rec {
				return text
			}
		}
	}
	return "*(this record's text is not one the archive knows)*"
}

func cell(s string) string {
	if s == "" {
		return "-"
	}
	return sanitize.InlineText(strings.ReplaceAll(s, "|", "/"))
}
