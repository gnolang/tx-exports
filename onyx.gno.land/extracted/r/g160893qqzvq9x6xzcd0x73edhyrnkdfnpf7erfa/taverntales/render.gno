package taverntales

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const realmPath = "/r/g160893qqzvq9x6xzcd0x73edhyrnkdfnpf7erfa/taverntales"

// Render draws the tavern in gnoweb.
//
//	""            the tavern: open tales, finished tales, top bards
//	"tale/{id}"   one tale, line by line, with links to continue or cheer
//	"bard/{addr}" what one storyteller has written
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "tale/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tale/"))
		if err != nil || id < 1 || id > len(tales) {
			return "# Tale not found\n\n[Back to the tavern](" + realmPath + ")\n"
		}
		return renderTale(tales[id-1])
	case strings.HasPrefix(path, "bard/"):
		return renderBard(strings.TrimPrefix(path, "bard/"))
	}
	return "# Not found\n\n[Back to the tavern](" + realmPath + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Tales\n\n")
	b.WriteString("_Pull up a stool. One storyteller opens a tale, the rest of the tavern takes turns adding a line. ")
	b.WriteString(ufmt.Sprintf("Nobody may write two lines in a row, and a tale is sealed after %d lines._\n\n", MaxLines))
	b.WriteString("[✍️ Start a new tale](" + realmPath + "$help&func=StartTale)\n\n")

	if len(tales) == 0 {
		b.WriteString("The tavern is quiet. Be the first to start a tale!\n")
		return b.String()
	}

	b.WriteString("## 📜 Tales being told\n\n")
	open := 0
	for i := len(tales) - 1; i >= 0; i-- {
		t := tales[i]
		if t.Finished() {
			continue
		}
		open++
		b.WriteString(talesRow(t))
	}
	if open == 0 {
		b.WriteString("_Every tale is finished. Start a new one!_\n")
	}

	b.WriteString("\n## 📕 Finished tales\n\n")
	done := 0
	for i := len(tales) - 1; i >= 0; i-- {
		t := tales[i]
		if !t.Finished() {
			continue
		}
		done++
		b.WriteString(talesRow(t))
	}
	if done == 0 {
		b.WriteString("_None yet._\n")
	}

	b.WriteString("\n## 🎻 Top bards\n\n")
	b.WriteString(renderTopBards(5))
	return b.String()
}

func talesRow(t *Tale) string {
	return ufmt.Sprintf("- [%s](%s:tale/%d) · %d/%d lines · 🍻 %d\n",
		escape(t.Title), realmPath, t.ID, len(t.Lines), MaxLines, t.Cheers)
}

func renderTale(t *Tale) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", escape(t.Title)))
	status := "✍️ Open"
	if t.Finished() {
		status = "📕 Finished"
	}
	b.WriteString(ufmt.Sprintf("%s · %d/%d lines · 🍻 %d cheers · started by [%s](%s:bard/%s)\n\n",
		status, len(t.Lines), MaxLines, t.Cheers, shortAddr(t.Creator), realmPath, t.Creator.String()))

	for _, l := range t.Lines {
		b.WriteString(ufmt.Sprintf("> %s\n>\n> — [%s](%s:bard/%s), block %d\n\n",
			escape(l.Text), shortAddr(l.Author), realmPath, l.Author.String(), l.Height))
	}

	if !t.Finished() {
		b.WriteString(ufmt.Sprintf("[✍️ Add the next line](%s$help&func=AddLine&id=%d) · ", realmPath, t.ID))
	}
	b.WriteString(ufmt.Sprintf("[🍻 Cheer this tale](%s$help&func=Cheer&id=%d) · [Back to the tavern](%s)\n", realmPath, t.ID, realmPath))
	return b.String()
}

func renderBard(addr string) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# 🎻 Bard %s\n\n", escape(addr)))
	n := 0
	for _, t := range tales {
		for _, l := range t.Lines {
			if l.Author.String() != addr {
				continue
			}
			n++
			b.WriteString(ufmt.Sprintf("- %s _(in [%s](%s:tale/%d))_\n", escape(l.Text), escape(t.Title), realmPath, t.ID))
		}
	}
	if n == 0 {
		b.WriteString("_This bard has not written any lines yet._\n")
	}
	b.WriteString("\n[Back to the tavern](" + realmPath + ")\n")
	return b.String()
}

// renderTopBards lists up to n storytellers by lines written.
func renderTopBards(n int) string {
	type entry struct {
		addr  string
		lines int
	}
	var list []entry
	bards.Iterate("", "", func(k string, v any) bool {
		list = append(list, entry{k, v.(int)})
		return false
	})
	// simple insertion sort, highest first; ties keep address order
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && list[j].lines > list[j-1].lines; j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	if len(list) == 0 {
		return "_No bards yet._\n"
	}
	var b strings.Builder
	for i, e := range list {
		if i >= n {
			break
		}
		word := "lines"
		if e.lines == 1 {
			word = "line"
		}
		b.WriteString(ufmt.Sprintf("%d. [%s](%s:bard/%s) · %d %s\n", i+1, shortAddr(address(e.addr)), realmPath, e.addr, e.lines, word))
	}
	return b.String()
}

// escape neutralises markdown and HTML so user text renders as plain text.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '!', '|', '>', '~':
			b.WriteRune('\\')
			b.WriteRune(r)
		case '<':
			b.WriteString("&lt;")
		case '&':
			b.WriteString("&amp;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
