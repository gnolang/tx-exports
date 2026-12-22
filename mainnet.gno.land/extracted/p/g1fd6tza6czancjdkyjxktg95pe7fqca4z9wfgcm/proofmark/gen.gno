package proofmark

import (
	"chain"
	"strconv"
	"strings"
)

// Gen describes one kind of test input: how to produce a value, how to make a
// given value simpler, and how to print it in a report.
//
// Generate receives a size that grows from 0 to Config.MaxSize over a run, so
// early cases are small and later ones larger.
//
// Shrink returns candidates that are simpler than v, boldest first. It returns
// nil when v is already as simple as the generator can make it. Every
// candidate must be a value the generator could have produced.
type Gen interface {
	Generate(r *Rand, size int) any
	Shrink(v any) []any
	Format(v any) string
}

// ---- integers ----

type intGen struct {
	lo, hi int64
}

// IntRange generates int64 values in [lo, hi]. One draw in eight is a boundary
// value (lo, hi, or the value nearest zero and its neighbours). Values shrink
// toward zero when the range contains it, otherwise toward the end nearest zero.
func IntRange(lo, hi int64) Gen {
	if lo > hi {
		panic("proofmark: IntRange needs lo <= hi")
	}
	return intGen{lo: lo, hi: hi}
}

// origin is the simplest value of the range.
func (g intGen) origin() int64 {
	if g.lo <= 0 && g.hi >= 0 {
		return 0
	}
	if g.lo > 0 {
		return g.lo
	}
	return g.hi
}

func (g intGen) Generate(r *Rand, size int) any {
	o := g.origin()
	if r.Intn(8) == 0 {
		edges := []int64{g.lo, g.hi, o}
		if o < g.hi {
			edges = append(edges, o+1)
		}
		if o > g.lo {
			edges = append(edges, o-1)
		}
		return edges[r.Intn(len(edges))]
	}
	// Small sizes draw from a window around the origin so early cases are small.
	lo, hi := g.lo, g.hi
	if size < 60 {
		w := int64(size)*int64(size) + 1
		if uint64(o)-uint64(lo) > uint64(w) {
			lo = o - w
		}
		if uint64(hi)-uint64(o) > uint64(w) {
			hi = o + w
		}
	}
	return r.Int64Range(lo, hi)
}

func (g intGen) Shrink(v any) []any {
	x := v.(int64)
	o := g.origin()
	if x == o {
		return nil
	}
	out := []any{o}
	// x and o lie on the same side of zero or o is zero, so x-o cannot overflow.
	for d := (x - o) / 2; d != 0; d /= 2 {
		out = append(out, x-d)
	}
	return out
}

func (g intGen) Format(v any) string {
	return strconv.FormatInt(v.(int64), 10)
}

// ---- booleans ----

type boolGen struct{}

// Bool generates true or false. true shrinks to false.
func Bool() Gen {
	return boolGen{}
}

func (boolGen) Generate(r *Rand, size int) any {
	return r.Intn(2) == 1
}

func (boolGen) Shrink(v any) []any {
	if v.(bool) {
		return []any{false}
	}
	return nil
}

func (boolGen) Format(v any) string {
	return strconv.FormatBool(v.(bool))
}

// ---- strings ----

type stringGen struct {
	alphabet []rune
	maxLen   int
}

// StringOf generates strings of at most maxLen characters drawn from alphabet.
// Strings shrink by losing characters and by replacing characters with the
// first one of the alphabet.
func StringOf(alphabet string, maxLen int) Gen {
	rs := []rune(alphabet)
	if len(rs) == 0 {
		panic("proofmark: StringOf needs a non-empty alphabet")
	}
	if maxLen < 0 {
		panic("proofmark: StringOf needs maxLen >= 0")
	}
	return stringGen{alphabet: rs, maxLen: maxLen}
}

// printable is the visible ASCII range plus space.
const printable = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"

// ASCII generates printable ASCII strings of at most maxLen characters.
func ASCII(maxLen int) Gen {
	return StringOf(printable, maxLen)
}

func (g stringGen) Generate(r *Rand, size int) any {
	limit := g.maxLen
	if size < limit {
		limit = size
	}
	n := r.Intn(limit + 1)
	rs := make([]rune, n)
	for i := range rs {
		rs[i] = g.alphabet[r.Intn(len(g.alphabet))]
	}
	return string(rs)
}

// shrinkPositions bounds how many single-position candidates a shrink step
// proposes, so shrinking a long value stays cheap.
const shrinkPositions = 24

func (g stringGen) Shrink(v any) []any {
	rs := []rune(v.(string))
	n := len(rs)
	if n == 0 {
		return nil
	}
	out := []any{""}
	if n > 1 {
		out = append(out, string(rs[:n/2]), string(rs[n/2:]))
	}
	for i := 0; i < n && i < shrinkPositions; i++ {
		cut := make([]rune, 0, n-1)
		cut = append(cut, rs[:i]...)
		cut = append(cut, rs[i+1:]...)
		out = append(out, string(cut))
	}
	simplest := g.alphabet[0]
	for i := 0; i < n && i < shrinkPositions; i++ {
		if rs[i] == simplest {
			continue
		}
		plain := make([]rune, n)
		copy(plain, rs)
		plain[i] = simplest
		out = append(out, string(plain))
	}
	return out
}

func (g stringGen) Format(v any) string {
	return strconv.Quote(v.(string))
}

// ---- choices ----

type oneOfGen struct {
	values []any
	labels []string
}

// OneOf picks one of the given values. A value shrinks to the values listed
// before it, so list the simplest first. Values must be comparable with ==.
func OneOf(values ...any) Gen {
	if len(values) == 0 {
		panic("proofmark: OneOf needs at least one value")
	}
	return oneOfGen{values: values}
}

// Labeled is OneOf with a printable name for each value, for values that have
// no useful text form of their own. labels and values must have equal length.
func Labeled(labels []string, values []any) Gen {
	if len(values) == 0 || len(labels) != len(values) {
		panic("proofmark: Labeled needs one label per value")
	}
	return oneOfGen{values: values, labels: labels}
}

func (g oneOfGen) index(v any) int {
	for i, c := range g.values {
		if c == v {
			return i
		}
	}
	return -1
}

func (g oneOfGen) Generate(r *Rand, size int) any {
	return g.values[r.Intn(len(g.values))]
}

func (g oneOfGen) Shrink(v any) []any {
	i := g.index(v)
	if i <= 0 {
		return nil
	}
	out := make([]any, i)
	copy(out, g.values[:i])
	return out
}

func (g oneOfGen) Format(v any) string {
	if g.labels != nil {
		if i := g.index(v); i >= 0 {
			return g.labels[i]
		}
	}
	return FormatValue(v)
}

// Actors generates one of n distinct, valid addresses, printed as actor0,
// actor1 and so on. The same n always gives the same addresses, so a model and
// the system under test can refer to the same accounts.
func Actors(n int) Gen {
	if n <= 0 {
		panic("proofmark: Actors needs n > 0")
	}
	labels := make([]string, n)
	values := make([]any, n)
	for i := 0; i < n; i++ {
		labels[i] = "actor" + strconv.Itoa(i)
		values[i] = Actor(i)
	}
	return Labeled(labels, values)
}

// Actor returns the address Actors uses for index i.
func Actor(i int) address {
	return chain.PackageAddress("gno.land/r/proofmark/actor/" + strconv.Itoa(i))
}

// ---- slices ----

type sliceGen struct {
	elem   Gen
	maxLen int
}

// SliceOf generates []any of at most maxLen elements drawn from elem. Slices
// shrink by losing elements, then by shrinking the elements that remain.
func SliceOf(elem Gen, maxLen int) Gen {
	if maxLen < 0 {
		panic("proofmark: SliceOf needs maxLen >= 0")
	}
	return sliceGen{elem: elem, maxLen: maxLen}
}

func (g sliceGen) Generate(r *Rand, size int) any {
	limit := g.maxLen
	if size < limit {
		limit = size
	}
	n := r.Intn(limit + 1)
	out := make([]any, n)
	for i := range out {
		out[i] = g.elem.Generate(r, size)
	}
	return out
}

func (g sliceGen) Shrink(v any) []any {
	xs := v.([]any)
	n := len(xs)
	if n == 0 {
		return nil
	}
	out := []any{[]any{}}
	if n > 1 {
		out = append(out, cloneSlice(xs[:n/2]), cloneSlice(xs[n/2:]))
	}
	for i := 0; i < n && i < shrinkPositions; i++ {
		cut := make([]any, 0, n-1)
		cut = append(cut, xs[:i]...)
		cut = append(cut, xs[i+1:]...)
		out = append(out, cut)
	}
	for i := 0; i < n && i < shrinkPositions; i++ {
		for _, c := range g.elem.Shrink(xs[i]) {
			smaller := cloneSlice(xs)
			smaller[i] = c
			out = append(out, smaller)
		}
	}
	return out
}

func (g sliceGen) Format(v any) string {
	xs := v.([]any)
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = g.elem.Format(x)
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

func cloneSlice(xs []any) []any {
	out := make([]any, len(xs))
	copy(out, xs)
	return out
}

// ---- printing ----

// FormatValue prints the value types the built-in generators produce. Other
// types print as "<value>"; give them names with Labeled.
func FormatValue(v any) string {
	switch x := v.(type) {
	case nil:
		return "nil"
	case string:
		return strconv.Quote(x)
	case bool:
		return strconv.FormatBool(x)
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case uint64:
		return strconv.FormatUint(x, 10)
	case address:
		return string(x)
	case error:
		return x.Error()
	case []any:
		parts := make([]string, len(x))
		for i, e := range x {
			parts[i] = FormatValue(e)
		}
		return "[" + strings.Join(parts, ", ") + "]"
	}
	return "<value>"
}
