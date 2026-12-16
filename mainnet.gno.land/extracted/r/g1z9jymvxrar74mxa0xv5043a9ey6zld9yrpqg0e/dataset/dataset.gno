package dataset

import (
	"chain"
	"strconv"
	"strings"
)

const (
	Schema        = "integer-series/1"
	DecimalSchema = "decimal-series/2"
	maxSeries     = 120
	maxDecimals   = 3
	maxValue      = 1000000
	milli         = 1000
	pageSize      = 20
)

// A revision keeps its canonical text and statistics. Sum and Peak are whole units and only exist for
// integer revisions; SumMilli and PeakMilli cover every revision.
type revision struct {
	Values    string
	Count     int64
	Sum       int64
	Peak      int64
	Unit      string
	Source    string
	License   string
	Decimals  int
	SumMilli  int64
	PeakMilli int64
}

type record struct {
	Owner    address
	Versions []revision
}

var records = map[string]*record{}
var keys []string

// Slug accepts a short ASCII identifier safe for native links and the read protocol.
func Slug(id string) bool {
	if len(id) == 0 || len(id) > 40 || id[0] == '-' || id[len(id)-1] == '-' {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

// Publish appends one revision. expected is the last known version (zero to create).
func Publish(cur realm, id string, expected int, values string) int {
	return publish(cur, id, expected, values, "", "", "")
}

// PublishDocumented sets immutable provenance and a case-sensitive unit on this revision.
func PublishDocumented(cur realm, id string, expected int, values, unit, source, license string) int {
	if !label(unit, 24) || !label(license, 64) || !label(source, 240) ||
		!(strings.HasPrefix(source, "https://") || strings.HasPrefix(source, "ipfs://") || strings.HasPrefix(source, "doi:")) ||
		source == "https://" || source == "ipfs://" || source == "doi:" {
		panic("invalid revision documentation")
	}
	return publish(cur, id, expected, values, unit, source, license)
}

func label(value string, limit int) bool {
	if len(value) < 1 || len(value) > limit {
		return false
	}
	for i := 0; i < len(value); i++ {
		if value[i] < 33 || value[i] > 126 {
			return false
		}
	}
	return true
}

func publish(cur realm, id string, expected int, values, unit, source, license string) int {
	caller := cur.Previous()
	if !caller.IsUser() || !Slug(id) {
		panic("publish requires a user and a valid dataset ID")
	}
	entry := records[id]
	if entry == nil {
		if expected != 0 {
			panic("dataset does not exist")
		}
	} else if caller.Address() != entry.Owner || expected != len(entry.Versions) {
		panic("publisher or expected version does not match")
	}
	item := parse(values)
	item.Unit, item.Source, item.License = unit, source, license
	if entry == nil {
		entry = &record{Owner: caller.Address()}
		records[id] = entry
		keys = append(keys, id)
	}
	entry.Versions = append(entry.Versions, item)
	version := len(entry.Versions)
	chain.Emit("DatasetPublished", "dataset", id, "version", strconv.Itoa(version))
	return version
}

func parse(values string) revision {
	if len(values) == 0 || len(values) > maxSeries*13 {
		panic("invalid dataset length")
	}
	parts := strings.Split(values, ",")
	if len(parts) > maxSeries {
		panic("too many observations")
	}
	item := revision{Count: int64(len(parts)), PeakMilli: -maxValue * milli}
	for i, part := range parts {
		value, text, decimals := observation(part)
		parts[i] = text
		if decimals > item.Decimals {
			item.Decimals = decimals
		}
		item.SumMilli += value
		if value > item.PeakMilli {
			item.PeakMilli = value
		}
	}
	if item.Decimals == 0 {
		item.Sum, item.Peak = item.SumMilli/milli, item.PeakMilli/milli
	}
	item.Values = strings.Join(parts, ",")
	return item
}

// observation parses one decimal with at most three places into milli-units and its canonical text:
// no plus sign, no leading zeros, no trailing fractional zeros and no negative zero.
func observation(part string) (int64, string, int) {
	negative := strings.HasPrefix(part, "-")
	digits := part
	if negative || strings.HasPrefix(part, "+") {
		digits = part[1:]
	}
	whole, fraction := digits, ""
	if dot := strings.IndexByte(digits, '.'); dot >= 0 {
		whole, fraction = digits[:dot], digits[dot+1:]
		if len(fraction) == 0 || len(fraction) > maxDecimals {
			panic("invalid observation")
		}
	}
	if len(whole) == 0 || !numeric(whole) || !numeric(fraction) {
		panic("invalid observation")
	}
	// Leading zeros were accepted by integer-series/1 and are kept out of the canonical text.
	whole = strings.TrimLeft(whole, "0")
	if whole == "" {
		whole = "0"
	}
	if len(whole) > 7 {
		panic("invalid observation")
	}
	units, _ := strconv.ParseInt(whole, 10, 64)
	fraction = strings.TrimRight(fraction, "0")
	thousandths := int64(0)
	if len(fraction) > 0 {
		padded := fraction + strings.Repeat("0", maxDecimals-len(fraction))
		thousandths, _ = strconv.ParseInt(padded, 10, 64)
	}
	value := units*milli + thousandths
	if value > maxValue*milli {
		panic("invalid observation")
	}
	text := whole
	if len(fraction) > 0 {
		text += "." + fraction
	}
	if value == 0 {
		return 0, "0", 0
	}
	if negative {
		return -value, "-" + text, len(fraction)
	}
	return value, text, len(fraction)
}

func numeric(text string) bool {
	for i := 0; i < len(text); i++ {
		if text[i] < '0' || text[i] > '9' {
			return false
		}
	}
	return true
}

func schemaOf(item revision) string {
	if item.Decimals > 0 {
		return DecimalSchema
	}
	return Schema
}

// Resolve returns bounded scalar statistics by value. Version zero resolves latest. Decimal revisions are
// refused rather than truncated: they are read through Series.
func Resolve(_ realm, id string, version int) (int, int64, int64, int64) {
	resolved, item := integerLookup(id, version)
	return resolved, item.Count, item.Sum, item.Peak
}

// Series returns a fresh copy of the observations in milli-units, the typed unit and the schema.
func Series(_ realm, id string, version int) (int, []int64, string, string) {
	resolved, item := lookup(id, version)
	parts := strings.Split(item.Values, ",")
	values := make([]int64, len(parts))
	for i, part := range parts {
		values[i], _, _ = observation(part)
	}
	return resolved, values, typedUnit(id, item), schemaOf(item)
}

// Latest returns the newest revision number of a dataset.
func Latest(id string) int {
	resolved, _ := lookup(id, 0)
	return resolved
}

func integerLookup(id string, version int) (int, revision) {
	resolved, item := lookup(id, version)
	if item.Decimals > 0 {
		panic("decimal revision requires the compute realm")
	}
	return resolved, item
}

func typedUnit(id string, item revision) string {
	if item.Unit == "" {
		return "undocumented:" + id
	}
	if item.Unit != "1" {
		return "unit:" + item.Unit
	}
	return item.Unit
}

// ResolveTyped returns documented units, or a dataset-scoped unit for legacy observations.
func ResolveTyped(_ realm, id string, version int) (int, int64, int64, int64, string) {
	resolved, item := integerLookup(id, version)
	return resolved, item.Count, item.Sum, item.Peak, typedUnit(id, item)
}

func lookup(id string, version int) (int, revision) {
	entry := records[id]
	if entry == nil {
		panic("unknown dataset")
	}
	if version == 0 {
		version = len(entry.Versions)
	}
	if version < 1 || version > len(entry.Versions) {
		panic("unknown dataset version")
	}
	return version, entry.Versions[version-1]
}

func datasetRow(id string) string {
	entry := records[id]
	return id + "\t" + entry.Owner.String() + "\t" + strconv.Itoa(len(entry.Versions)) + "\n"
}

func revisionRow(id, input string) string {
	version, err := strconv.Atoi(input)
	if err != nil || version < 0 {
		panic("invalid version")
	}
	resolved, item := integerLookup(id, version)
	return "livinggraph/version/1\n" + id + "\t" + strconv.Itoa(resolved) + "\t" + item.Values + "\n"
}

// typedRevisionRow carries the schema, so it serves integer and decimal revisions alike.
func typedRevisionRow(id, input string) string {
	version, err := strconv.Atoi(input)
	if err != nil || version < 0 {
		panic("invalid version")
	}
	resolved, item := lookup(id, version)
	return "livinggraph/version/2\n" + id + "\t" + strconv.Itoa(resolved) + "\t" + schemaOf(item) + "\t" + item.Values + "\n"
}

func Render(path string) string {
	fields := strings.Split(path, "/")
	if len(fields) == 5 && fields[0] == "api-v1" && fields[1] == "dataset" && Slug(fields[2]) && fields[3] == "metadata" {
		version, err := strconv.Atoi(fields[4])
		if err != nil || version < 1 {
			panic("invalid metadata revision")
		}
		_, item := lookup(fields[2], version)
		return "livinggraph/metadata/1\n" + fields[2] + "\t" + strconv.Itoa(version) + "\t" + item.Unit + "\t" + item.Source + "\t" + item.License + "\n"
	}
	if len(fields) == 5 && fields[0] == "api-v2" && fields[1] == "dataset" && Slug(fields[2]) && fields[3] == "revision" {
		return typedRevisionRow(fields[2], fields[4])
	}
	if len(fields) == 4 && fields[0] == "api-v2" && fields[1] == "list" {
		offset, offsetErr := strconv.Atoi(fields[2])
		ceiling, ceilingErr := strconv.Atoi(fields[3])
		if offsetErr != nil || ceilingErr != nil || offset < 0 || ceiling < 0 || ceiling > len(keys) || (ceiling == 0 && offset != 0) {
			panic("invalid collection page")
		}
		if ceiling == 0 {
			ceiling = len(keys)
		}
		result := "livinggraph/datasets/page/1\t" + strconv.Itoa(ceiling) + "\n"
		for i := offset; i < ceiling && i-offset < pageSize; i++ {
			result += datasetRow(keys[i])
		}
		return result
	}
	if len(fields) == 5 && fields[0] == "api-v1" && fields[1] == "dataset" && Slug(fields[2]) && fields[3] == "revision" {
		return revisionRow(fields[2], fields[4])
	}
	if len(fields) == 4 && fields[0] == "api-v1" && fields[1] == "dataset" && fields[3] == "detail" {
		id := fields[2]
		if !Slug(id) || records[id] == nil {
			return "livinggraph/datasets/1\n"
		}
		return "livinggraph/datasets/1\n" + datasetRow(id)
	}
	if len(fields) == 3 && fields[0] == "api-v1" && fields[1] == "list" {
		offset, err := strconv.Atoi(fields[2])
		if err != nil || offset < 0 || offset > len(keys) {
			panic("invalid page offset")
		}
		result := "livinggraph/datasets/1\n"
		for i := offset; i < len(keys) && i-offset < pageSize; i++ {
			result += datasetRow(keys[i])
		}
		return result
	}
	if len(fields) == 3 && fields[0] == "api-v1" && Slug(fields[1]) {
		return revisionRow(fields[1], fields[2])
	}
	result := "# LivingGraph datasets\n\nAppend series of up to 120 observations, with up to three decimal places, with Publish in Actions. Revisions remain addressable by version.\n\n"
	for i := 0; i < len(keys) && i < pageSize; i++ {
		id := keys[i]
		result += "- **" + id + "** · v" + strconv.Itoa(len(records[id].Versions)) + "\n"
	}
	return result
}
