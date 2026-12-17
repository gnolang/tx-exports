package budgetboard

import (
	"strconv"
	"strings"

	"gno.land/p/g12z38247rp6acgmyfzd20lqxn0ja8w0ggzztxa2/costreport"
)

// PageSize is the board page limit.
const PageSize = 20

// Render draws the board list and the detail page. Every user-supplied string
// is escaped before it reaches the output (ARCHITECTURE_ESSENTIALS.md section 4).
func Render(path string) string {
	target, page := splitPage(path)
	if target == "about" {
		return "# About RealmBudget\n\nLatest cost report per realm and publisher. No history, no ranking, no admin.\n"
	}
	if strings.HasPrefix(target, "realm/") {
		return renderDetail(strings.TrimPrefix(target, "realm/"))
	}
	if target == "" {
		return renderBoard(page)
	}
	return "# Not found\n\nNo page for " + costreport.Escape(target) + ".\n"
}

// splitPage separates a trailing ?page=N from the path and returns a page of 1
// or more.
func splitPage(path string) (string, int) {
	page := 1
	if i := strings.Index(path, "?page="); i >= 0 {
		if parsed, err := strconv.Atoi(path[i+len("?page="):]); err == nil && parsed > 0 {
			page = parsed
		}
		path = path[:i]
	}
	return path, page
}

func renderBoard(page int) string {
	keys := entryKeys()
	totalPages := (len(keys) + PageSize - 1) / PageSize
	if totalPages == 0 {
		totalPages = 1
	}
	if page > totalPages {
		page = totalPages
	}
	start := (page - 1) * PageSize
	end := start + PageSize
	if end > len(keys) {
		end = len(keys)
	}

	var b strings.Builder
	b.WriteString("# RealmBudget board\n\n")
	b.WriteString(strconv.Itoa(len(keys)) + " entries, page " + strconv.Itoa(page) +
		" of " + strconv.Itoa(totalPages) + ".\n\n")
	if len(keys) == 0 {
		b.WriteString("No entries yet. Publish one with `realmbudget publish`.\n")
		return b.String()
	}
	b.WriteString("| Realm | Publisher | Source | Functions | Hash |\n")
	b.WriteString("|-------|-----------|--------|-----------|------|\n")
	for i := start; i < end; i++ {
		entry := entries[keys[i]]
		b.WriteString("| " + costreport.Escape(entry.Realm))
		b.WriteString(" | " + costreport.Escape(entry.Publisher.String()))
		b.WriteString(" | " + costreport.Escape(entry.Source))
		b.WriteString(" | " + strconv.Itoa(len(entry.Funcs)))
		b.WriteString(" | " + costreport.Escape(entry.ReportHash) + " |\n")
	}
	if page < totalPages {
		b.WriteString("\n[Next page](?page=" + strconv.Itoa(page+1) + ")\n")
	}
	return b.String()
}

func renderDetail(realmPath string) string {
	var b strings.Builder
	b.WriteString("# " + costreport.Escape(realmPath) + "\n\n")
	found := 0
	keys := entryKeys()
	for i := 0; i < len(keys); i++ {
		entry := entries[keys[i]]
		if entry.Realm != realmPath {
			continue
		}
		found++
		b.WriteString("## Publisher " + costreport.Escape(entry.Publisher.String()) + "\n\n")
		b.WriteString("Source: " + costreport.Escape(entry.Source) + ". ")
		b.WriteString("Tool: " + costreport.Escape(entry.ToolVersion) + ". ")
		b.WriteString("Lint errors: " + strconv.Itoa(entry.LintErrors) + ", warnings: " +
			strconv.Itoa(entry.LintWarns) + ".\n\n")
		b.WriteString("| Function | Gas | Max | Status |\n")
		b.WriteString("|----------|-----|-----|--------|\n")
		for j := 0; j < len(entry.Funcs); j++ {
			f := entry.Funcs[j]
			b.WriteString("| " + costreport.Escape(f.Name) + " | " + strconv.FormatInt(f.Gas, 10) +
				" | " + strconv.FormatInt(f.Max, 10) + " | " + costreport.Escape(f.Status) + " |\n")
		}
		b.WriteString("\nHash: " + costreport.Escape(entry.ReportHash) + "\n\n")
	}
	if found == 0 {
		b.WriteString("No entries for this realm.\n")
	}
	return b.String()
}

// entryKeys returns the map keys in insertion order, which Gno guarantees.
func entryKeys() []string {
	keys := make([]string, 0, len(entries))
	for k := range entries {
		keys = append(keys, k)
	}
	return keys
}
