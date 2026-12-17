package guard

import (
	"strconv"
	"strings"
)

// Render shows the newest view of all targets, or one target's notes.
func Render(path string) string {
	if strings.HasPrefix(path, "page/") {
		page, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || page < 1 {
			return "# Not found\n"
		}
		return renderHome(page)
	}
	if path == "" {
		return renderHome(1)
	}
	return renderTarget(path)
}

func renderHome(page int) string {
	var b strings.Builder
	b.WriteString("# Zetora Guard\n\n")
	b.WriteString("Warnings and vouches for Gno.land apps, read by the Zetora wallet before you sign.\n\n")
	b.WriteString("Notes are opinions from accounts, not a security audit.\n\n")
	b.WriteString("[Warn](" + webPath + "$help&func=Warn) | [Vouch](" + webPath + "$help&func=Vouch) | [Set my rules](" + webPath + "$help&func=SetRules)\n\n")
	if records.Size() == 0 {
		b.WriteString("No notes yet.\n")
		return b.String()
	}
	b.WriteString("| Target | Warnings | Vouches |\n|---|---|---|\n")
	records.IterateByOffset((page-1)*pageSize, pageSize, func(target string, value any) bool {
		rec := value.(*Record)
		b.WriteString("| [" + target + "](" + webPath + ":" + target + ") | " + strconv.Itoa(rec.Warnings) + " | " + strconv.Itoa(rec.Vouches) + " |\n")
		return false
	})
	if records.Size() > page*pageSize {
		b.WriteString("\n[Next page](" + webPath + ":page/" + strconv.Itoa(page+1) + ")\n")
	}
	return b.String()
}

func renderTarget(target string) string {
	rec := getRecord(target)
	if rec == nil {
		return "# No notes\n\nNobody has left a note about this target.\n"
	}
	var b strings.Builder
	b.WriteString("# " + target + "\n\n")
	b.WriteString("Warnings: " + strconv.Itoa(rec.Warnings) + ", vouches: " + strconv.Itoa(rec.Vouches) + "\n\n")
	rec.notes.IterateByOffset(0, pageSize, func(author string, value any) bool {
		note := value.(Note)
		kind := "Vouch"
		if note.Warning {
			kind = "Warning"
		}
		b.WriteString("- **" + kind + "** by " + author + " at block " + strconv.FormatInt(note.Height, 10) + ": " + note.Reason + "\n")
		return false
	})
	if rec.notes.Size() > pageSize {
		b.WriteString("\nShowing the first " + strconv.Itoa(pageSize) + " notes.\n")
	}
	return b.String()
}
