package compute

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/r/g1ejfrgs5k3c6375jzz7laynqcajr3r495g9wmzj/dataset"
)

const (
	schema   = "integer-series/1"
	protocol = "bounded-stack/1"
	scale    = int64(1000)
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
	Steps   int
	Depth   int
	Unit    string
}

type quantity struct {
	Milli int64
	Unit  string
}

type execution struct {
	Method string
	Milli  int64
	Runner address
}

var methods = map[string]definition{}
var methodIDs []string
var runs []execution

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
	steps, depth := len(instructions), 1
	for _, instruction := range instructions {
		if strings.HasPrefix(instruction, "@") {
			reference := method(instruction[1:])
			steps += reference.Steps
			if reference.Depth+1 > depth {
				depth = reference.Depth + 1
			}
		}
	}
	if steps > maxWork || depth > maxDepth {
		panic("program exceeds its dependency budget")
	}
	item := definition{Owner: caller.Address(), Dataset: source, Version: version, Parent: parent, Program: program, Steps: steps, Depth: depth}
	// Check input existence, stack shape and arithmetic before publishing immutable code.
	item.Unit = evaluate(cur, item).Unit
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

func evaluate(cur realm, item definition) quantity {
	_, count, sum, peak, unit := dataset.ResolveTyped(cross(cur), item.Dataset, item.Version)
	stack := []quantity{}
	for _, instruction := range strings.Split(item.Program, ",") {
		value := quantity{}
		switch instruction {
		case "count":
			value = quantity{count * scale, "1"}
		case "sum":
			value = quantity{sum * scale, unit}
		case "mean":
			value = quantity{sum * scale / count, unit}
		case "peak":
			value = quantity{peak * scale, unit}
		default:
			if strings.HasPrefix(instruction, "@") {
				value = evaluate(cur, method(instruction[1:]))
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

func Preview(cur realm, id string) int64 {
	return evaluate(cur, method(id)).Milli
}

func Record(cur realm, id string) int {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("record requires a user")
	}
	value := Preview(cur, id)
	runs = append(runs, execution{id, value, caller.Address()})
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
		item.Parent + "\t" + schema + "\t" + protocol + "\t" + strconv.Itoa(item.Steps) + "\t" + strconv.Itoa(item.Depth) + "\t" + item.Unit + "\t" + item.Program + "\n"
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
	return "# LivingGraph compute\n\nPublish immutable bounded methods over pinned integer series, compose previously published methods, and reproduce recorded results.\n"
}
