package arena2

// Keep caller-supplied text on one line and out of Markdown syntax.
func label(s string) string {
	n := len(s)
	if n > 64 {
		n = 64
	}
	text := ""
	for i := 0; i < n; i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ' ' || c == '-' {
			text += s[i:i+1]
		} else {
			text += "."
		}
	}
	if len(s) > n {
		text += "..."
	}
	return text
}

func Render(path string) string {
	out := "# Oracle Arena\n\nProviders: "+num(providerCount)+" | Reports: "+num(reportsTotal)+
		" | Finals: "+num(finalSeq)+" | Assertions: "+num(assertSeq)+
		" | Slash pool: "+num(slashPool)+" ugnot\n\n## Latest finals\n"
	for i := finalSeq; i > 0 && finalSeq-i < 10; i-- {
		o := tree.Get("F/"+num(i)).(*observation)
		out += "- "+label(o.Series)+" at "+num(o.Obs)+": "+num(o.Value)+" ("+num(o.FinalReports)+" reports)\n"
	}
	out += "\n## Latest assertions\n"
	for i := assertSeq; i > 0 && assertSeq-i < 10; i-- {
		s := lookup(i)
		out += "- #"+num(i)+" "+label(s.Claim)+": "+s.Status
		if s.Status == "finalized" {
			if s.ProposerWon {
				out += " (proposer won)"
			} else {
				out += " (challenger won)"
			}
		}
		out += "\n"
	}
	return out
}
