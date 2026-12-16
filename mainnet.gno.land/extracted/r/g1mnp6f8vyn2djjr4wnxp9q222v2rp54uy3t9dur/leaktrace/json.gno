package leaktrace

import (
	"strconv"
	"strings"
)

// JSON read helpers for the web app and the AI service. Call them with
// gnokey query vm/qeval, for example:
//
//	gno.land/r/<addr>/leaktrace.DatasetJSON(0)

// DatasetJSON returns one dataset as a JSON object.
func DatasetJSON(id int) string {
	return datasetJSON(mustDataset(id))
}

// LicenseJSON returns one license as a JSON object.
func LicenseJSON(id int) string {
	return licenseJSON(mustLicense(id))
}

// ReportJSON returns one leak report as a JSON object.
func ReportJSON(id int) string {
	return reportJSON(mustReport(id))
}

// StateJSON returns every dataset, license and report in one call, newest
// last. The realm is small by design (no bulk data on-chain), so this stays
// cheap for a hackathon-sized demo.
func StateJSON() string {
	var b strings.Builder
	b.WriteString(`{"datasets":[`)
	for i, ds := range datasets {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(datasetJSON(ds))
	}
	b.WriteString(`],"licenses":[`)
	for i, l := range licenses {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(licenseJSON(l))
	}
	b.WriteString(`],"reports":[`)
	for i, r := range reports {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(reportJSON(r))
	}
	b.WriteString("]}")
	return b.String()
}

func datasetJSON(ds *Dataset) string {
	return "{" +
		jint("id", ds.ID) + "," +
		jstr("owner", ds.Owner.String()) + "," +
		jstr("name", ds.Name) + "," +
		jstr("dataHash", ds.DataHash) + "," +
		jint("rows", ds.Rows) + "," +
		jint64("height", ds.Height) + "," +
		jints("licenses", ds.Licenses) + "," +
		jints("reports", ds.Reports) + "}"
}

func licenseJSON(l *License) string {
	return "{" +
		jint("id", l.ID) + "," +
		jint("datasetId", l.DatasetID) + "," +
		jstr("partner", l.Partner.String()) + "," +
		jstr("label", l.Label) + "," +
		jstr("commitment", l.Commitment) + "," +
		jstr("status", l.Status) + "," +
		jint64("issuedHeight", l.IssuedHeight) + "," +
		jstr("copyHash", l.CopyHash) + "," +
		jint64("ackHeight", l.AckHeight) + "," +
		jint("ackCount", l.AckCount) + "}"
}

func reportJSON(r *LeakReport) string {
	return "{" +
		jint("id", r.ID) + "," +
		jint("datasetId", r.DatasetID) + "," +
		jint("licenseId", r.LicenseID) + "," +
		jstr("reporter", r.Reporter.String()) + "," +
		jstr("evidenceHash", r.EvidenceHash) + "," +
		jstr("source", r.Source) + "," +
		jint("matched", r.Matched) + "," +
		jint("total", r.Total) + "," +
		jint("confidence", r.Confidence) + "," +
		`"verified":` + strconv.FormatBool(r.Verified) + "," +
		jstr("note", r.Note) + "," +
		jint64("height", r.Height) + "," +
		jstr("response", r.Response) + "," +
		jint64("respHeight", r.RespHeight) + "}"
}

func jstr(k, v string) string    { return quote(k) + ":" + quote(v) }
func jint(k string, v int) string { return quote(k) + ":" + strconv.Itoa(v) }
func jint64(k string, v int64) string {
	return quote(k) + ":" + strconv.FormatInt(v, 10)
}

func jints(k string, vs []int) string {
	parts := make([]string, len(vs))
	for i, v := range vs {
		parts[i] = strconv.Itoa(v)
	}
	return quote(k) + ":[" + strings.Join(parts, ",") + "]"
}

// quote returns s as a JSON string literal. Control characters become \u
// escapes; everything else passes through as UTF-8.
func quote(s string) string {
	const hexdigits = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte(hexdigits[c>>4])
			b.WriteByte(hexdigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
