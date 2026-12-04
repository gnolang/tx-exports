package realmledger

import (
	"strconv"
	"strings"
)

func count(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}

func Render(path string) string {
	header := "# Realm Ledger\n\nA public history of publisher-reported releases and migrations. **Claims are not verified:** check the publisher, destination and source before relying on a notice.\n\n[Index](" + baseURL + ")\n\n---\n\n"
	parts := strings.Split(path, "/")
	if parts[0] == "project" || parts[0] == "notice" {
		if len(parts) < 2 || len(parts) > 3 {
			return header + "Page not found."
		}
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 1 || id > len(projects) {
			return header + "Project not found."
		}
		p := projects[id-1]
		idText := strconv.Itoa(id)
		projectURL := baseURL + ":project/" + idText
		out := header + "## `" + p.name + "`\n\nProject " + idText + " · Publisher `" + p.owner.String() + "`\n\n"
		if p.retired {
			out += "**Retired** — no further notices can be published.\n\n"
			if p.replacement != 0 {
				next := strconv.Itoa(p.replacement)
				status := ""
				if projects[p.replacement-1].retired {
					status = " (also retired)"
				}
				out += "Publisher's stated successor: [Project " + next + "](" + baseURL + ":project/" + next + ")" + status + ".\n\n"
			}
		} else {
			out += "**Active** · " + count(len(p.notices), "notice") + "\n\n"
		}
		if parts[0] == "notice" {
			if len(parts) != 3 {
				return out + "Notice not found."
			}
			seq, err := strconv.Atoi(parts[2])
			if err != nil || seq < 1 || seq > len(p.notices) {
				return out + "Notice not found."
			}
			n := p.notices[seq-1]
			return out + "[← Project history](" + projectURL + ")\n\n### Notice " + strconv.Itoa(seq) + " · `" + n.version + "`\n\n**Realm:** [`" + n.path + "`](https://onyx.testnets.gno.land/r/" + strings.TrimPrefix(n.path, "gno.land/r/") + ")\n\n**Source:** [`" + n.source + "`](" + n.source + ")\n\n**Publisher's note:**\n\n`" + n.note + "`\n\nLinks and content are publisher-supplied; they do not prove ownership or safety."
		}
		page := 0
		if len(parts) == 3 {
			page, err = strconv.Atoi(parts[2])
			if err != nil || page < 0 || page > 9 {
				return out + "Page not found."
			}
		}
		out += "### Release history\n\nNewest first · five notices per page.\n\n"
		if len(p.notices) == 0 {
			return out + "No notices yet."
		}
		start := len(p.notices) - 1 - page*5
		if start < 0 {
			return out + "Page not found."
		}
		for i := start; i >= 0 && i > start-5; i-- {
			n := p.notices[i]
			seq := strconv.Itoa(i + 1)
			out += "- [Notice " + seq + "](" + baseURL + ":notice/" + idText + "/" + seq + ") · `" + n.version + "` — `" + n.note + "`\n"
		}
		if page > 0 {
			out += "\n[Newer notices](" + projectURL + "/" + strconv.Itoa(page-1) + ") "
		}
		if start >= 5 {
			out += "\n[Older notices](" + projectURL + "/" + strconv.Itoa(page+1) + ")"
		}
		return out
	}
	if len(parts) != 1 {
		return header + "Page not found."
	}
	page := 0
	if path != "" {
		var err error
		page, err = strconv.Atoi(path)
		if err != nil || page < 0 || page > 49 {
			return header + "Page not found."
		}
	}
	out := header + "## Project index\n\n" + count(len(projects), "project") + " · ten per page · names are not unique.\n\n"
	if len(projects) == 0 {
		return out + "No projects yet. Register one using the Actions tab or gnokey."
	}
	start := page * 10
	if start >= len(projects) {
		return out + "Page not found."
	}
	for i := start; i < len(projects) && i < start+10; i++ {
		p := projects[i]
		id := strconv.Itoa(i + 1)
		out += "- [Project " + id + "](" + baseURL + ":project/" + id + ") `" + p.name + "` · `" + p.owner.String() + "`"
		if len(p.notices) > 0 {
			out += " · latest `" + p.notices[len(p.notices)-1].version + "`"
		}
		if p.retired {
			out += " · retired"
			if p.replacement != 0 {
				next := strconv.Itoa(p.replacement)
				out += " → [Project " + next + "](" + baseURL + ":project/" + next + ")"
			}
		}
		out += "\n"
	}
	if page > 0 {
		out += "\n[Previous page](" + baseURL + ":" + strconv.Itoa(page-1) + ") "
	}
	if start+10 < len(projects) {
		out += "\n[Next page](" + baseURL + ":" + strconv.Itoa(page+1) + ")"
	}
	return out
}
