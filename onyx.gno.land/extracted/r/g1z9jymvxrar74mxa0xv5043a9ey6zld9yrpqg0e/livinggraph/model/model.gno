package model

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/r/g1z9jymvxrar74mxa0xv5043a9ey6zld9yrpqg0e/livinggraph/dataset"
)

const (
	pageSize = 20
	scale    = 1000
)

type definition struct {
	Owner     address
	Algorithm string
	Dataset   string
	Parent    string
}

type execution struct {
	Model   string
	Version int
	Value   int64
	Runner  address
}

var models = map[string]definition{}
var keys []string
var runs []execution

// Create publishes a model definition. Algorithms belong to this versioned realm.
func Create(cur realm, id, source, algorithm string) {
	dataset.Resolve(cross(cur), source, 0)
	register(cur, id, source, algorithm, "")
}

// Fork publishes a separately owned model against the same dataset.
func Fork(cur realm, id, parent, algorithm string) {
	base := getModel(parent)
	register(cur, id, base.Dataset, algorithm, parent)
}

func register(cur realm, id, source, algorithm, parent string) {
	caller := cur.Previous()
	if !caller.IsUser() || !dataset.Slug(id) || models[id].Algorithm != "" {
		panic("create requires a user and an unused model ID")
	}
	if algorithm != "mean" && algorithm != "peak" {
		panic("unknown algorithm")
	}
	models[id] = definition{Owner: caller.Address(), Dataset: source, Algorithm: algorithm, Parent: parent}
	keys = append(keys, id)
	chain.Emit("ModelPublished", "model", id, "dataset", source, "parent", parent, "algorithm", algorithm)
}

func getModel(id string) definition {
	item := models[id]
	if item.Algorithm == "" {
		panic("unknown model")
	}
	return item
}

// Record persists a run, including the resolved revision, even when version is zero.
func Record(cur realm, id string, version int) int {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("record requires a user")
	}
	resolved, value := compute(cur, getModel(id), version)
	runs = append(runs, execution{Model: id, Version: resolved, Value: value, Runner: caller.Address()})
	runID := len(runs)
	chain.Emit("ExecutionRecorded", "run", strconv.Itoa(runID), "model", id,
		"version", strconv.Itoa(resolved), "milli", strconv.FormatInt(value, 10))
	return runID
}

// Preview runs the deterministic model without recording state.
func Preview(cur realm, id string, version int) (int, int64) {
	return compute(cur, getModel(id), version)
}

// Reproduce resolves the exact dataset revision stored by Record.
func Reproduce(cur realm, id int) (int64, bool) {
	if id < 1 || id > len(runs) {
		panic("unknown execution")
	}
	run := runs[id-1]
	_, value := compute(cur, getModel(run.Model), run.Version)
	return value, value == run.Value
}

func compute(cur realm, item definition, version int) (int, int64) {
	resolved, count, sum, peak := dataset.Resolve(cross(cur), item.Dataset, version)
	if item.Algorithm == "peak" {
		return resolved, peak * scale
	}
	return resolved, sum * scale / count
}

func offsetFor(value string, total int) int {
	offset, err := strconv.Atoi(value)
	if err != nil || offset < 0 || offset > total {
		panic("invalid page offset")
	}
	return offset
}

func modelRow(id string) string {
	item := models[id]
	return id + "\t" + item.Owner.String() + "\t" + item.Dataset + "\t" + item.Algorithm + "\t" + item.Parent + "\n"
}

func runRow(id int) string {
	item := runs[id-1]
	return strconv.Itoa(id) + "\t" + item.Model + "\t" + strconv.Itoa(item.Version) +
		"\t" + strconv.FormatInt(item.Value, 10) + "\t" + item.Runner.String() + "\n"
}

func renderPage(kind, offsetInput, ceilingInput string) string {
	total := len(keys)
	if kind == "runs" {
		total = len(runs)
	}
	offset, offsetErr := strconv.Atoi(offsetInput)
	ceiling, ceilingErr := strconv.Atoi(ceilingInput)
	if offsetErr != nil || ceilingErr != nil || offset < 0 || ceiling < 0 || ceiling > total || (ceiling == 0 && offset != 0) {
		panic("invalid collection page")
	}
	if ceiling == 0 {
		ceiling = total
	}
	result := "livinggraph/" + kind + "/page/1\t" + strconv.Itoa(ceiling) + "\n"
	for i := offset; i < ceiling && i-offset < pageSize; i++ {
		if kind == "runs" {
			result += runRow(ceiling - i)
		} else {
			result += modelRow(keys[i])
		}
	}
	return result
}

func Render(cur realm, path string) string {
	fields := strings.Split(path, "/")
	if len(fields) == 4 && fields[0] == "api-v2" && (fields[1] == "models" || fields[1] == "runs") {
		return renderPage(fields[1], fields[2], fields[3])
	}
	if len(fields) == 4 && fields[0] == "api-v1" {
		if fields[1] == "model" && fields[3] == "detail" {
			id := fields[2]
			if !dataset.Slug(id) || models[id].Algorithm == "" {
				return "livinggraph/models/1\n"
			}
			return "livinggraph/models/1\n" + modelRow(id)
		}
		if fields[1] == "run" {
			id, err := strconv.Atoi(fields[2])
			if fields[3] == "detail" {
				if err != nil || id < 1 || id > len(runs) {
					return "livinggraph/runs/1\n"
				}
				return "livinggraph/runs/1\n" + runRow(id)
			}
			if fields[3] == "drift" {
				if err != nil || id < 1 || id > len(runs) {
					return "livinggraph/drift/1\n"
				}
				run := runs[id-1]
				latest, value := compute(cur, getModel(run.Model), 0)
				return "livinggraph/drift/1\n" + strconv.Itoa(id) + "\t" + strconv.Itoa(run.Version) + "\t" + strconv.FormatInt(run.Value, 10) +
					"\t" + strconv.Itoa(latest) + "\t" + strconv.FormatInt(value, 10) + "\n"
			}
			if fields[3] == "replay" {
				if err != nil || id < 1 || id > len(runs) {
					return "livinggraph/replay/1\n"
				}
				value, matches := Reproduce(cur, id)
				return "livinggraph/replay/1\n" + strconv.Itoa(id) + "\t" + strconv.Itoa(runs[id-1].Version) +
					"\t" + strconv.FormatInt(value, 10) + "\t" + strconv.FormatBool(matches) + "\n"
			}
		}
	}
	if len(fields) == 3 && fields[0] == "api-v1" && fields[1] == "models" {
		offset := offsetFor(fields[2], len(keys))
		result := "livinggraph/models/1\n"
		for i := offset; i < len(keys) && i-offset < pageSize; i++ {
			result += modelRow(keys[i])
		}
		return result
	}
	if len(fields) == 3 && fields[0] == "api-v1" && fields[1] == "runs" {
		offset := offsetFor(fields[2], len(runs))
		result := "livinggraph/runs/1\n"
		for i := offset; i < len(runs) && i-offset < pageSize; i++ {
			result += runRow(len(runs) - i)
		}
		return result
	}
	result := "# LivingGraph models\n\nCreate a model, fork a method, or record an execution in Actions. Enter 0 for the latest dataset revision.\n\n"
	for i := 0; i < len(keys) && i < pageSize; i++ {
		id := keys[i]
		item := models[id]
		result += "- **" + id + "** · " + item.Algorithm + " of " + item.Dataset + "\n"
	}
	return result
}
