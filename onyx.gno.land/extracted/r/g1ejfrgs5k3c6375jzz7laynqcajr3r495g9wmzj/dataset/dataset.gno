package dataset

import (
	"chain"
	"strconv"
	"strings"
)

const (
	Schema    = "integer-series/1"
	maxSeries = 32
	maxValue  = 1000000
	pageSize  = 20
)

type revision struct {
	Values  string
	Count   int64
	Sum     int64
	Peak    int64
	Unit    string
	Source  string
	License string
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
	if len(values) == 0 || len(values) > maxSeries*9 {
		panic("invalid dataset length")
	}
	parts := strings.Split(values, ",")
	if len(parts) > maxSeries {
		panic("too many observations")
	}
	item := revision{Count: int64(len(parts)), Peak: -maxValue}
	for i, part := range parts {
		value, err := strconv.ParseInt(part, 10, 64)
		if err != nil || value < -maxValue || value > maxValue {
			panic("invalid observation")
		}
		parts[i] = strconv.FormatInt(value, 10)
		item.Sum += value
		if value > item.Peak {
			item.Peak = value
		}
	}
	item.Values = strings.Join(parts, ",")
	return item
}

// Resolve returns bounded scalar statistics by value. Version zero resolves latest.
func Resolve(_ realm, id string, version int) (int, int64, int64, int64) {
	resolved, item := lookup(id, version)
	return resolved, item.Count, item.Sum, item.Peak
}

// ResolveTyped returns documented units, or a dataset-scoped unit for legacy observations.
func ResolveTyped(_ realm, id string, version int) (int, int64, int64, int64, string) {
	resolved, item := lookup(id, version)
	unit := item.Unit
	if unit == "" {
		unit = "undocumented:" + id
	} else if unit != "1" {
		unit = "unit:" + unit
	}
	return resolved, item.Count, item.Sum, item.Peak, unit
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
	resolved, item := lookup(id, version)
	return "livinggraph/version/1\n" + id + "\t" + strconv.Itoa(resolved) + "\t" + item.Values + "\n"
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
	result := "# LivingGraph datasets\n\nAppend signed integer series with Publish in Actions. Revisions remain addressable by version.\n\n"
	for i := 0; i < len(keys) && i < pageSize; i++ {
		id := keys[i]
		result += "- **" + id + "** · v" + strconv.Itoa(len(records[id].Versions)) + "\n"
	}
	return result
}
