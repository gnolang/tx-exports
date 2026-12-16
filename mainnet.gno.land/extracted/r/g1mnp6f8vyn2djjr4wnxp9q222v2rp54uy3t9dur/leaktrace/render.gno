package leaktrace

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// Render serves the realm's pages on gnoweb.
//
//	""            home: stats, datasets, latest leak reports
//	"dataset/N"   one dataset with its licenses and reports
//	"report/N"    one leak report with the partner's response
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 {
		id, err := strconv.Atoi(parts[1])
		if err == nil {
			switch parts[0] {
			case "dataset":
				if id >= 0 && id < len(datasets) {
					return renderDataset(datasets[id])
				}
			case "report":
				if id >= 0 && id < len(reports) {
					return renderReport(reports[id])
				}
			}
		}
		return "# Not found\n\n[Back to LeakTrace](" + link("") + ")\n"
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# LeakTrace\n\n")
	b.WriteString("Share data with partners. If it leaks, prove who leaked it.\n\n")
	b.WriteString("Every partner gets a copy with hidden canary records. Only a hash of those canaries is stored here, ")
	b.WriteString("so nobody can strip them. When a leaked file turns up, the owner reveals the canaries and this realm checks them on-chain.\n\n")
	b.WriteString("| Datasets | Licenses | Leak reports |\n|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(len(datasets)) + " | " + strconv.Itoa(len(licenses)) + " | " + strconv.Itoa(len(reports)) + " |\n\n")

	b.WriteString("## Datasets\n\n")
	if len(datasets) == 0 {
		b.WriteString("No datasets yet.\n\n")
	}
	for i := len(datasets) - 1; i >= 0; i-- {
		ds := datasets[i]
		b.WriteString("- [" + escape(ds.Name) + "](" + link("dataset/"+strconv.Itoa(ds.ID)) + "): " +
			strconv.Itoa(len(ds.Licenses)) + " licenses, " + strconv.Itoa(len(ds.Reports)) + " leak reports\n")
	}

	b.WriteString("\n## Latest leak reports\n\n")
	if len(reports) == 0 {
		b.WriteString("No leaks reported yet.\n")
	}
	shown := 0
	for i := len(reports) - 1; i >= 0 && shown < 10; i-- {
		r := reports[i]
		lic := licenses[r.LicenseID]
		b.WriteString("- [Report " + strconv.Itoa(r.ID) + "](" + link("report/"+strconv.Itoa(r.ID)) + "): " +
			escape(datasets[r.DatasetID].Name) + " traced to **" + escape(lic.Label) + "**, " +
			strconv.Itoa(r.Matched) + " of " + strconv.Itoa(r.Total) + " canaries found\n")
		shown++
	}
	return b.String()
}

func renderDataset(ds *Dataset) string {
	var b strings.Builder
	b.WriteString("# " + escape(ds.Name) + "\n\n")
	b.WriteString("- Owner: `" + ds.Owner.String() + "`\n")
	b.WriteString("- Master file hash: `" + ds.DataHash + "`\n")
	b.WriteString("- Rows: " + strconv.Itoa(ds.Rows) + "\n")
	b.WriteString("- Registered at block " + strconv.FormatInt(ds.Height, 10) + "\n\n")

	b.WriteString("## Licenses\n\n")
	if len(ds.Licenses) == 0 {
		b.WriteString("No licenses issued yet.\n\n")
	} else {
		b.WriteString("| # | Partner | Address | Status | Copy received |\n|---|---|---|---|---|\n")
		for _, lid := range ds.Licenses {
			l := licenses[lid]
			ack := "not yet"
			if l.AckHeight > 0 {
				ack = "block " + strconv.FormatInt(l.AckHeight, 10)
			}
			b.WriteString("| " + strconv.Itoa(l.ID) + " | " + escape(l.Label) + " | `" + l.Partner.String() + "` | " +
				l.Status + " | " + ack + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Leak reports\n\n")
	if len(ds.Reports) == 0 {
		b.WriteString("No leaks reported for this dataset.\n\n")
	}
	for _, rid := range ds.Reports {
		r := reports[rid]
		b.WriteString("- [Report " + strconv.Itoa(r.ID) + "](" + link("report/"+strconv.Itoa(r.ID)) + "): traced to " +
			escape(licenses[r.LicenseID].Label) + "\n")
	}
	b.WriteString("\n[Back to LeakTrace](" + link("") + ")\n")
	return b.String()
}

func renderReport(r *LeakReport) string {
	lic := licenses[r.LicenseID]
	ds := datasets[r.DatasetID]
	var b strings.Builder
	b.WriteString("# Leak report " + strconv.Itoa(r.ID) + "\n\n")
	b.WriteString("**" + escape(ds.Name) + "** was traced to **" + escape(lic.Label) + "** (`" + lic.Partner.String() + "`).\n\n")
	b.WriteString("- Canaries found: " + strconv.Itoa(r.Matched) + " of " + strconv.Itoa(r.Total) + "\n")
	b.WriteString("- Matcher confidence: " + strconv.Itoa(r.Confidence) + "%\n")
	if r.Verified {
		b.WriteString("- Canaries checked on-chain against license " + strconv.Itoa(lic.ID) + ": match\n")
	}
	if lic.AckHeight > 0 {
		b.WriteString("- Partner signed for their copy at block " + strconv.FormatInt(lic.AckHeight, 10) + "\n")
	}
	b.WriteString("- Leaked file hash: `" + r.EvidenceHash + "`\n")
	if r.Source != "" {
		b.WriteString("- Found at: " + escape(r.Source) + "\n")
	}
	b.WriteString("- Filed at block " + strconv.FormatInt(r.Height, 10) + "\n")
	if r.Note != "" {
		b.WriteString("\n> " + escape(r.Note) + "\n")
	}
	b.WriteString("\n## Partner response\n\n")
	if r.Response == "" {
		b.WriteString("No response yet.\n")
	} else {
		b.WriteString(escape(r.Response) + "\n\n(block " + strconv.FormatInt(r.RespHeight, 10) + ")\n")
	}
	b.WriteString("\n[Back to " + escape(ds.Name) + "](" + link("dataset/"+strconv.Itoa(ds.ID)) + ")\n")
	return b.String()
}

// link builds a gnoweb link to a page of this realm, for example
// /r/name/leaktrace:report/0.
func link(sub string) string {
	base := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	if sub == "" {
		return base
	}
	return base + ":" + sub
}

// escape stops user text from breaking the page's markdown.
func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "\n", " ")
	return r.Replace(s)
}
