package almanacdb2

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render draws the Almanac pages. Bounded by design: the series page
// spends one M read, an index traversal of the S prefix plus at most 20
// key reads and at most 20 J reads; the reading page reads one O key, one
// J record and at most three correction cursor steps. No extra persisted
// cache or deposit for page copies.
//
// Paths (the part of the realm URL after the colon):
//
//	""                       home: bounded series directory
//	series/<slug>            series page
//	reading/<series>/<obs>   canonical row + linked corrections
//
// Directory results are capped and malformed paths are rejected. Arbitrary
// labels are rendered as escaped text.
func Render(path string) string {
	p := path
	p = strings.TrimPrefix(p, ":")
	p = strings.TrimPrefix(p, "/")
	if p == "" {
		return renderHome()
	}
	parts := strings.Split(p, "/")
	switch {
	case len(parts) == 2 && parts[0] == "series":
		return renderSeries(parts[1])
	case len(parts) == 3 && parts[0] == "reading":
		return renderReading(parts[1], parts[2])
	default:
		return "almanac: unknown path\n"
	}
}

// renderHome lists up to JournalPageSize registered series.
func renderHome() string {
	sb := &strings.Builder{}
	sb.WriteString("# Almanac\n\n")
	sb.WriteString("A shared record of what happened in the real world. Every settlement can help pay for the next reading.\n\n")
	sb.WriteString("Pages: `:series/<slug>`, `:reading/<series>/<obs>`\n\n")
	sb.WriteString("## Series\n\n")
	count := 0
	journal.Iterate(almanactypes_v1.PrefixSeries, almanactypes_v1.SeriesDirEnd, func(key string, val any) bool {
		if count >= almanactypes_v1.JournalPageSize {
			sb.WriteString("\n(directory capped at " + strconv.Itoa(almanactypes_v1.JournalPageSize) + " series)\n")
			return true
		}
		s, ok := val.(almanactypes_v1.Series)
		if !ok {
			return false
		}
		sb.WriteString("- `" + sanitize.InlineText(s.Spec.ID) + "` — " +
			sanitize.InlineText(s.Spec.Title) + " (" + sanitize.InlineText(s.Spec.Unit) + ")\n")
		count++
		return false
	})
	if count == 0 {
		sb.WriteString("\nNo series registered yet.\n")
	}
	return sb.String()
}

// renderSeries shows the series metadata, funding, and the latest 20
// journal rows in write order (newest first), labeled original or
// correction.
func renderSeries(slug string) string {
	s, ok := getSeries(slug)
	if !ok {
		return "almanac: series not found\n"
	}
	spec := s.Spec
	sb := &strings.Builder{}
	sb.WriteString("# " + sanitize.InlineText(spec.Title) + "\n\n")
	sb.WriteString("- slug: `" + sanitize.InlineText(spec.ID) + "`\n")
	sb.WriteString("- source: " + sanitize.InlineText(spec.SourceName) + " ([source URL](" + sanitize.URL(spec.SourceURL) + "))\n")
	sb.WriteString("- unit: " + sanitize.InlineText(spec.Unit) + ", precision: 10^" + strconv.FormatInt(spec.Decimal, 10) + " (physical = value / 10^decimal)\n")
	sb.WriteString("- admissible range: " + almanactypes_v1.FormatScaled(spec.RangeMin, spec.Decimal) + " .. " + almanactypes_v1.FormatScaled(spec.RangeMax, spec.Decimal) + " " + sanitize.InlineText(spec.Unit) + "\n")
	if spec.PeriodSec > 0 {
		sb.WriteString("- sampling period: " + strconv.FormatInt(spec.PeriodSec, 10) + "s\n")
	} else {
		sb.WriteString("- sampling period: native observation timestamps\n")
	}
	sb.WriteString("- maximum age: " + strconv.FormatInt(spec.MaxAgeSec, 10) + "s\n")
	sb.WriteString("- creator: " + s.Creator.String() + "\n\n")

	available := spendableFor(s)
	sb.WriteString("## Funding\n\n")
	sb.WriteString("- deposit: " + strconv.FormatInt(s.Deposit, 10) + "ugnot\n")
	sb.WriteString("- paid (allocated inflows): " + strconv.FormatInt(s.Paid, 10) + "ugnot\n")
	sb.WriteString("- claimed (keeper payments): " + strconv.FormatInt(s.Claimed, 10) + "ugnot\n")
	sb.WriteString("- available (banker balance net of other series' reserves): " + strconv.FormatInt(available, 10) + "ugnot\n")
	sb.WriteString("- keeper reimbursement per original: " + strconv.FormatInt(almanactypes_v1.ReimbursementStipend, 10) + "ugnot (paid only when funds are available)\n\n")

	if s.LatestTime > 0 {
		sb.WriteString("## Latest canonical\n\n")
		sb.WriteString("- observation: " + formatObs(s.LatestTime) + "\n")
	} else {
		sb.WriteString("## Latest canonical\n\n- none yet\n")
	}

	sb.WriteString("\n## Journal (latest " + strconv.Itoa(almanactypes_v1.JournalPageSize) + " rows in write order, newest first)\n\n")
	count := 0
	start, end := almanactypes_v1.OrdinalRange(spec.ID)
	journal.ReverseIterate(start, end, func(key string, val any) bool {
		if count >= almanactypes_v1.JournalPageSize {
			return true
		}
		rid, isID := val.(int64)
		if !isID {
			return false
		}
		r, hasRecord := getReading(rid)
		if !hasRecord {
			return false
		}
		count++
		label := "original"
		if r.Corrects != 0 {
			label = "correction of #" + strconv.FormatInt(r.Corrects, 10)
		}
		sb.WriteString("- #" + strconv.FormatInt(r.ID, 10) + " " + label + ": " +
			almanactypes_v1.FormatScaled(r.Value, spec.Decimal) + " " + sanitize.InlineText(spec.Unit) +
			" @ " + formatObs(r.Time) + " (posted " + formatObs(r.PostedAt) + ", height " + strconv.FormatInt(r.Anchor, 10) + ")\n")
		sb.WriteString("  - source ref: `" + sanitize.InlineText(r.SourceRef) + "` sha256: `" + sanitize.InlineText(r.SourceSHA) + "`\n")
		return false
	})
	if count == 0 {
		sb.WriteString("\nNo readings yet.\n")
	}
	return sb.String()
}

// renderReading shows the canonical row for an exact key and up to three
// linked corrections, with the "does not change settlement" label.
func renderReading(slug, obsStr string) string {
	obs, valid := almanactypes_v1.ParsePositiveInt(obsStr)
	if !valid {
		return "almanac: malformed observation time\n"
	}
	s, ok := getSeries(slug)
	if !ok {
		return "almanac: series not found\n"
	}
	value, anchor, recordID, found := getCanonicalCore(slug, obs)
	if !found {
		return "almanac: no canonical reading at that key\n"
	}
	sb := &strings.Builder{}
	sb.WriteString("# " + sanitize.InlineText(s.Spec.Title) + " @ " + formatObs(obs) + "\n\n")
	sb.WriteString("## Canonical first print\n\n")
	sb.WriteString("- record: #" + strconv.FormatInt(recordID, 10) + "\n")
	sb.WriteString("- value: " + almanactypes_v1.FormatScaled(value, s.Spec.Decimal) + " " + sanitize.InlineText(s.Spec.Unit) + "\n")
	sb.WriteString("- observed: " + formatObs(obs) + "\n")
	orig, _ := getReading(recordID)
	sb.WriteString("- posted: " + formatObs(orig.PostedAt) + ", anchor height: " + strconv.FormatInt(anchor, 10) + "\n")
	sb.WriteString("- source ref: `" + sanitize.InlineText(orig.SourceRef) + "` sha256: `" + sanitize.InlineText(orig.SourceSHA) + "`\n\n")

	sb.WriteString("## Corrections (up to " + strconv.Itoa(almanactypes_v1.MaxCorrections) + ")\n\n")
	sb.WriteString("Corrections append claims; they do not change settlement.\n\n")
	cursor := int64(0)
	shown := 0
	for shown < almanactypes_v1.MaxCorrections {
		cv, ca, cr, cc, cok := Corrections(slug, obs, cursor)
		if !cok {
			break
		}
		c, _ := getReading(cr)
		shown++
		sb.WriteString("- correction #" + strconv.FormatInt(cr, 10) + " (of #" + strconv.FormatInt(cc, 10) + "): " +
			almanactypes_v1.FormatScaled(cv, s.Spec.Decimal) + " " + sanitize.InlineText(s.Spec.Unit) +
			" (posted " + formatObs(c.PostedAt) + ", height " + strconv.FormatInt(ca, 10) + ")\n")
		sb.WriteString("  - source ref: `" + sanitize.InlineText(c.SourceRef) + "` sha256: `" + sanitize.InlineText(c.SourceSHA) + "`\n")
		cursor = cr
	}
	if shown == 0 {
		sb.WriteString("\nNo corrections.\n")
	}
	sb.WriteString("\nA correction never replaces the first print or changes a settlement.\n")
	return sb.String()
}

// formatObs renders a Unix seconds timestamp as UTC RFC3339 plus the raw
// seconds, deterministically.
func formatObs(unix int64) string {
	if unix <= 0 {
		return "-"
	}
	t := time.Unix(unix, 0).UTC()
	return t.Format(time.RFC3339) + " (" + strconv.FormatInt(unix, 10) + ")"
}
