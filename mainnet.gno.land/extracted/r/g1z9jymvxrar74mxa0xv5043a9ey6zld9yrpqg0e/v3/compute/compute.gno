package compute

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/r/g1z9jymvxrar74mxa0xv5043a9ey6zld9yrpqg0e/dataset"
)

const (
	protocolV1 = "bounded-stack/1"
	protocolV2 = "bounded-stack/2"
	scale      = int64(1000)
	maxValue = int64(1000000000)
	maxDepth = 4
	maxWork  = 96
)

type definition struct {
	Owner   address
	Dataset string
	Version int
	Parent  string
	Program string
	Steps    int
	Depth    int
	Unit     string
	Schema   string
	Protocol string
}

// IQROperatorV1 is the versioned identity of the built-in interquartile range.
const IQROperatorV1 = "iqr/1"

type operator struct {
	Realm          string
	Implementation string
}

type quantity struct {
	Milli int64
	Unit  string
}

type execution struct {
	Method string
	Milli  int64
	Runner address
	Realm  string
}

var methods = map[string]definition{}
var methodIDs []string
var runs []execution
var operators = map[string]operator{}
var operatorNames []string

// Instructions added by bounded-stack/2. A method that uses none of them keeps bounded-stack/1.
var seriesInstructions = map[string]bool{"low": true, "median": true, "first": true, "last": true, "trend": true}

// RegisterOperator binds a new name to its registering realm and a fixed implementation.
// An existing binding cannot be replaced. Methods can safely retain the name in their program.
func RegisterOperator(cur realm, name, implementation string) {
	caller := cur.Previous()
	if caller.IsUser() || !dataset.Slug(name) {
		panic("an operator requires a registering realm and a valid name")
	}
	if operators[name].Realm != "" {
		panic("operator name already registered")
	}
	if implementation != IQROperatorV1 {
		panic("unsupported operator implementation")
	}
	operators[name] = operator{Realm: caller.PkgPath(), Implementation: implementation}
	operatorNames = append(operatorNames, name)
	chain.Emit("ComputeOperatorRegistered", "operator", name, "realm", caller.PkgPath())
}

// Publish registers a bounded method against an existing, immutable dataset revision.
func Publish(cur realm, id, source string, version int, program string) {
	register(cur, id, source, version, "", program)
}

// Fork keeps the parent's exact data revision and publishes independently owned logic.
func Fork(cur realm, id, parent, program string) {
	base := method(parent)
	register(cur, id, base.Dataset, base.Version, parent, program)
}

func register(cur realm, id, source string, version int, parent, program string) {
	caller := cur.Previous()
	if !caller.IsUser() || !dataset.Slug(id) || methods[id].Version != 0 || version < 1 {
		panic("method requires a user, an unused ID, and an exact revision")
	}
	if len(program) == 0 || len(program) > 800 {
		panic("invalid program length")
	}
	instructions := strings.Split(program, ",")
	if len(instructions) > 24 {
		panic("too many instructions")
	}
	steps, depth, protocol := len(instructions), 1, protocolV1
	for _, instruction := range instructions {
		if seriesInstructions[instruction] || strings.HasPrefix(instruction, "x:") {
			protocol = protocolV2
		}
		if strings.HasPrefix(instruction, "@") {
			reference := method(instruction[1:])
			if reference.Protocol == protocolV2 {
				protocol = protocolV2
			}
			steps += reference.Steps
			if reference.Depth+1 > depth {
				depth = reference.Depth + 1
			}
		}
	}
	if steps > maxWork || depth > maxDepth {
		panic("program exceeds its dependency budget")
	}
	item := definition{Owner: caller.Address(), Dataset: source, Version: version, Parent: parent, Program: program, Steps: steps, Depth: depth, Protocol: protocol}
	_, _, _, item.Schema = dataset.Series(cross(cur), source, version)
	// Check input existence, stack shape and arithmetic before publishing immutable code.
	item.Unit = evaluate(cur, item, false).Unit
	methods[id] = item
	methodIDs = append(methodIDs, id)
	chain.Emit("ComputeMethodPublished", "method", id, "dataset", source, "version", strconv.Itoa(version), "protocol", protocol)
}

func method(id string) definition {
	item := methods[id]
	if item.Version < 1 {
		panic("unknown compute method")
	}
	return item
}

func bounded(value int64) int64 {
	if value < -maxValue || value > maxValue {
		panic("compute value exceeds its magnitude bound")
	}
	return value
}

// evaluate runs a method on its pinned revisions, or with every dataset at its latest revision for drift.
func evaluate(cur realm, item definition, latest bool) quantity {
	version := item.Version
	if latest {
		version = 0
	}
	_, values, unit, _ := dataset.Series(cross(cur), item.Dataset, version)
	count := int64(len(values))
	sum, peak, low := int64(0), values[0], values[0]
	for _, v := range values {
		sum += v
		if v > peak {
			peak = v
		}
		if v < low {
			low = v
		}
	}
	stack := []quantity{}
	for _, instruction := range strings.Split(item.Program, ",") {
		value := quantity{}
		switch instruction {
		case "count":
			value = quantity{count * scale, "1"}
		case "sum":
			value = quantity{sum, unit}
		case "mean":
			value = quantity{sum / count, unit}
		case "peak":
			value = quantity{peak, unit}
		case "low":
			value = quantity{low, unit}
		case "median":
			value = quantity{median(values), unit}
		case "first":
			value = quantity{values[0], unit}
		case "last":
			value = quantity{values[len(values)-1], unit}
		case "trend":
			value = quantity{trend(values), unit + "/step"}
		default:
			if strings.HasPrefix(instruction, "@") {
				value = evaluate(cur, method(instruction[1:]), latest)
			} else if strings.HasPrefix(instruction, "x:") {
				op := operators[instruction[2:]]
				switch op.Implementation {
				case IQROperatorV1:
					value = quantity{InterquartileRangeV1(values), unit}
				default:
					panic("unknown operator")
				}
			} else if strings.HasPrefix(instruction, "n:") {
				literal := instruction[2:]
				parsed, err := strconv.ParseInt(literal, 10, 64)
				if err != nil || strconv.FormatInt(parsed, 10) != literal || parsed < -1000000 || parsed > 1000000 {
					panic("invalid constant")
				}
				value = quantity{parsed * scale, "1"}
			} else {
				if len(stack) < 2 {
					panic("compute stack underflow")
				}
				left, right := stack[len(stack)-2], stack[len(stack)-1]
				stack = stack[:len(stack)-2]
				value = binary(instruction, left, right)
			}
		}
		value.Milli = bounded(value.Milli)
		stack = append(stack, value)
	}
	if len(stack) != 1 {
		panic("the compute program must return one value")
	}
	return stack[0]
}

func sortedCopy(values []int64) []int64 {
	sorted := make([]int64, len(values))
	copy(sorted, values)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j] < sorted[j-1]; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}

func sortedMedian(sorted []int64) int64 {
	n := len(sorted)
	if n%2 == 1 {
		return sorted[n/2]
	}
	return (sorted[n/2-1] + sorted[n/2]) / 2
}

func median(values []int64) int64 {
	return sortedMedian(sortedCopy(values))
}

// InterquartileRangeV1 sorts a private copy. With odd counts the middle observation is excluded.
func InterquartileRangeV1(values []int64) int64 {
	n := len(values)
	if n < 2 {
		panic("iqr needs at least two observations")
	}
	sorted := sortedCopy(values)
	return sortedMedian(sorted[(n+1)/2:]) - sortedMedian(sorted[:n/2])
}

// trend is the least-squares slope per observation, in milli-units, with positions 0, 1, 2 and so on.
func trend(values []int64) int64 {
	n := int64(len(values))
	if n < 2 {
		panic("trend needs at least two observations")
	}
	var sx, sy, sxy, sxx int64
	for i, v := range values {
		x := int64(i)
		sx += x
		sy += v
		sxy += x * v
		sxx += x * x
	}
	return (n*sxy - sx*sy) / (n*sxx - sx*sx)
}

func binary(op string, left, right quantity) quantity {
	if op != "*" && op != "/" && left.Unit != right.Unit {
		panic("incompatible compute units")
	}
	switch op {
	case "+":
		return quantity{left.Milli + right.Milli, left.Unit}
	case "-":
		return quantity{left.Milli - right.Milli, left.Unit}
	case "*":
		if left.Unit != "1" && right.Unit != "1" {
			panic("derived compute units are unsupported")
		}
		unit := left.Unit
		if unit == "1" {
			unit = right.Unit
		}
		return quantity{left.Milli * right.Milli / scale, unit}
	case "/":
		if right.Milli == 0 {
			panic("division by zero")
		}
		if right.Unit == "1" {
			return quantity{left.Milli * scale / right.Milli, left.Unit}
		}
		if left.Unit == right.Unit {
			return quantity{left.Milli * scale / right.Milli, "1"}
		}
		panic("incompatible compute units")
	case "min":
		if left.Milli < right.Milli {
			return left
		}
		return right
	case "max":
		if left.Milli > right.Milli {
			return left
		}
		return right
	}
	panic("unknown compute instruction")
}

// Pin returns a method's dataset, pinned revision and output unit.
func Pin(id string) (string, int, string) {
	item := method(id)
	return item.Dataset, item.Version, item.Unit
}

func Preview(cur realm, id string) int64 {
	return evaluate(cur, method(id), false).Milli
}

// Drift evaluates a method with every dataset at its latest revision, without recording anything.
func Drift(cur realm, id string) int64 {
	return evaluate(cur, method(id), true).Milli
}

// Record stores a run. A user or a realm may record; a realm's package path is kept with its run.
func Record(cur realm, id string) int {
	caller := cur.Previous()
	path := ""
	if !caller.IsUser() {
		path = caller.PkgPath()
	}
	value := Preview(cur, id)
	runs = append(runs, execution{id, value, caller.Address(), path})
	run := len(runs)
	chain.Emit("ComputeExecutionRecorded", "run", strconv.Itoa(run), "method", id, "milli", strconv.FormatInt(value, 10))
	return run
}

func Reproduce(cur realm, run int) (int64, bool) {
	if run < 1 || run > len(runs) {
		panic("unknown compute run")
	}
	item := runs[run-1]
	value := Preview(cur, item.Method)
	return value, value == item.Milli
}

func methodRow(id string) string {
	item := method(id)
	return id + "\t" + item.Owner.String() + "\t" + item.Dataset + "\t" + strconv.Itoa(item.Version) + "\t" +
		item.Parent + "\t" + item.Schema + "\t" + item.Protocol + "\t" + strconv.Itoa(item.Steps) + "\t" + strconv.Itoa(item.Depth) + "\t" + item.Unit + "\t" + item.Program + "\n"
}

func Render(cur realm, path string) string {
	fields := strings.Split(path, "/")
	if len(fields) == 3 && fields[0] == "api-v1" {
		if fields[1] == "method" {
			result := "livinggraph/compute-methods/1\n"
			if methods[fields[2]].Version > 0 {
				result += methodRow(fields[2])
			}
			return result
		}
		if fields[1] == "methods" {
			offset, err := strconv.Atoi(fields[2])
			if err != nil || offset < 0 {
				panic("invalid compute page offset")
			}
			result := "livinggraph/compute-methods/1\n"
			for i := offset; i < len(methodIDs) && i-offset < 20; i++ {
				result += methodRow(methodIDs[i])
			}
			return result
		}
		if fields[1] == "run" || fields[1] == "replay" {
			result := "livinggraph/compute-" + fields[1] + "/1\n"
			id, err := strconv.Atoi(fields[2])
			if err != nil || id < 1 || id > len(runs) {
				return result
			}
			item := runs[id-1]
			if fields[1] == "replay" {
				value, matches := Reproduce(cur, id)
				return result + strconv.Itoa(id) + "\t" + strconv.FormatInt(value, 10) + "\t" + strconv.FormatBool(matches) + "\n"
			}
			return result + strconv.Itoa(id) + "\t" + item.Method + "\t" + strconv.FormatInt(item.Milli, 10) + "\t" + item.Runner.String() + "\n"
		}
	}
	if len(fields) == 3 && fields[0] == "api-v2" {
		if fields[1] == "drift" {
			result := "livinggraph/compute-drift/1\n"
			if methods[fields[2]].Version == 0 {
				return result
			}
			item := methods[fields[2]]
			latest, _, _, _ := dataset.Series(cross(cur), item.Dataset, 0)
			return result + fields[2] + "\t" + strconv.Itoa(item.Version) + "\t" + strconv.FormatInt(Preview(cur, fields[2]), 10) +
				"\t" + strconv.Itoa(latest) + "\t" + strconv.FormatInt(Drift(cur, fields[2]), 10) + "\n"
		}
		if fields[1] == "run" {
			result := "livinggraph/compute-run/2\n"
			id, err := strconv.Atoi(fields[2])
			if err != nil || id < 1 || id > len(runs) {
				return result
			}
			item := runs[id-1]
			return result + strconv.Itoa(id) + "\t" + item.Method + "\t" + strconv.FormatInt(item.Milli, 10) + "\t" + item.Runner.String() + "\t" + item.Realm + "\n"
		}
		if fields[1] == "operators" {
			offset, err := strconv.Atoi(fields[2])
			if err != nil || offset < 0 {
				panic("invalid operator page offset")
			}
			result := "livinggraph/compute-operators/1\t" + strconv.Itoa(len(operatorNames)) + "\n"
			for i := offset; i < len(operatorNames) && i-offset < 20; i++ {
				op := operators[operatorNames[i]]
				// The legacy registry column describes ratio output. IQR preserves the dataset unit.
				result += operatorNames[i] + "\t" + op.Realm + "\tfalse\n"
			}
			return result
		}
	}
	result := "# LivingGraph compute\n\nPublish immutable bounded methods over pinned revisions, compose published methods and contributed realm operators, and reproduce recorded results.\n\n"
	for i := 0; i < len(methodIDs) && i < 20; i++ {
		item := methods[methodIDs[i]]
		result += "- **" + methodIDs[i] + "** · `" + item.Program + "` on " + item.Dataset + " v" + strconv.Itoa(item.Version) + "\n"
	}
	if len(operatorNames) > 0 {
		result += "\n## Contributed operators\n\n"
		for i := 0; i < len(operatorNames) && i < 20; i++ {
			name := operatorNames[i]
			op := operators[name]
			result += "- **x:" + name + "** from " + op.Realm + " · `" + op.Implementation + "`\n"
		}
	}
	return result
}
