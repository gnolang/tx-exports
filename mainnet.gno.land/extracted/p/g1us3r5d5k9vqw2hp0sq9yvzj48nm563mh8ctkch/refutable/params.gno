// Package refutable turns a quantitative claim into code that anyone can
// try to break.
//
// A paper author implements Model: the parameters it accepts, each with a
// declared valid domain [Min, Max]; a deterministic Simulate; and a list of
// Claims, each with a Check over the simulation result. Readers explore the
// model through Render query strings (see ParseLenient). Anyone can submit a
// counter-example: a parameter set inside the declared domain for which a
// claim's Check fails. Book.Submit re-runs the model on chain and only
// records counter-examples that really break the claim. The Book is
// append-only: entries cannot be edited or removed by anyone.
//
// All arithmetic is int64 fixed-point (see MulDiv). The GnoVM implements
// floats in software, so they would be deterministic too, but integers keep
// gas low and make claim thresholds exact and easy to reproduce off-chain.
package refutable

import (
	"errors"
	"net/url"
	"strconv"
	"strings"
)

// Bounds that keep Render and transactions well inside gas limits.
const (
	MaxParams    = 16  // parameters per model
	MaxSteps     = 120 // simulation steps (e.g. months)
	MaxSeries    = 12  // metrics per result
	MaxQueryLen  = 512 // bytes of a parameter query string
	MaxKeyLen    = 24
	MaxLabelLen  = 80
)

// ParamSpec declares one model parameter. [Min, Max] is the author's declared
// valid domain: counter-examples must lie inside it.
type ParamSpec struct {
	Key     string // query key, e.g. "churn"
	Label   string // human label, e.g. "Monthly churn"
	Unit    string // e.g. "%/month"
	Help    string // one-line explanation
	Default int64
	Min     int64
	Max     int64
	Step    int64 // values must be Min + k*Step
}

// ValidateSpecs checks that a model's parameter declarations are sane.
func ValidateSpecs(specs []ParamSpec) error {
	if len(specs) == 0 || len(specs) > MaxParams {
		return errors.New("refutable: a model needs 1.." + strconv.Itoa(MaxParams) + " parameters")
	}
	seen := map[string]bool{}
	for _, s := range specs {
		if s.Key == "" || len(s.Key) > MaxKeyLen || !isKey(s.Key) {
			return errors.New("refutable: invalid parameter key " + strconv.Quote(s.Key))
		}
		if seen[s.Key] {
			return errors.New("refutable: duplicate parameter key " + s.Key)
		}
		seen[s.Key] = true
		if len(s.Label) > MaxLabelLen {
			return errors.New("refutable: label too long for " + s.Key)
		}
		if s.Step <= 0 || s.Min > s.Max {
			return errors.New("refutable: invalid domain for " + s.Key)
		}
		if s.Default < s.Min || s.Default > s.Max || (s.Default-s.Min)%s.Step != 0 {
			return errors.New("refutable: default outside domain for " + s.Key)
		}
	}
	return nil
}

func isKey(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
			return false
		}
	}
	return true
}

// Params is an immutable, validated assignment of a value to every
// parameter of a model, in declaration order.
type Params struct {
	specs []ParamSpec
	vals  []int64
}

// Defaults returns the author's default parameter set.
func Defaults(specs []ParamSpec) Params {
	vals := make([]int64, len(specs))
	for i, s := range specs {
		vals[i] = s.Default
	}
	return Params{specs: specs, vals: vals}
}

// Specs returns the parameter declarations.
func (p Params) Specs() []ParamSpec { return p.specs }

// Len returns the number of parameters.
func (p Params) Len() int { return len(p.vals) }

// At returns the value of the i-th parameter.
func (p Params) At(i int) int64 { return p.vals[i] }

// Get returns the value for key. It panics on an unknown key, which is a
// programming error in the model, never user input.
func (p Params) Get(key string) int64 {
	for i, s := range p.specs {
		if s.Key == key {
			return p.vals[i]
		}
	}
	panic("refutable: unknown parameter " + key)
}

// With returns a copy of p with key set to v (no domain check: use it only
// to build examples, then pass them through ParseStrict if needed).
func (p Params) With(key string, v int64) Params {
	vals := make([]int64, len(p.vals))
	copy(vals, p.vals)
	for i, s := range p.specs {
		if s.Key == key {
			vals[i] = v
			return Params{specs: p.specs, vals: vals}
		}
	}
	panic("refutable: unknown parameter " + key)
}

// IsDefault reports whether the i-th parameter equals its default.
func (p Params) IsDefault(i int) bool { return p.vals[i] == p.specs[i].Default }

// Encode returns the canonical form: every key, in declaration order.
// Two parameter sets are identical iff their canonical forms are equal.
func (p Params) Encode() string { return p.encode(true) }

// EncodeChanged returns only the keys that differ from the defaults, in
// declaration order. Short and URL-friendly; parses back to the same set.
func (p Params) EncodeChanged() string { return p.encode(false) }

func (p Params) encode(all bool) string {
	var sb strings.Builder
	for i, s := range p.specs {
		if !all && p.IsDefault(i) {
			continue
		}
		if sb.Len() > 0 {
			sb.WriteString("&")
		}
		sb.WriteString(s.Key)
		sb.WriteString("=")
		sb.WriteString(strconv.FormatInt(p.vals[i], 10))
	}
	return sb.String()
}

// ParseStrict parses a query string ("churn=10&grants=250") for use in a
// transaction. Missing keys take their defaults. It rejects unknown or
// repeated keys, non-integers, off-step values and anything outside the
// declared domain.
func ParseStrict(specs []ParamSpec, query string) (Params, error) {
	if err := ValidateSpecs(specs); err != nil {
		return Params{}, err
	}
	if len(query) > MaxQueryLen {
		return Params{}, errors.New("parameter string too long")
	}
	query = strings.TrimPrefix(strings.TrimSpace(query), "?")
	values, err := url.ParseQuery(query)
	if err != nil {
		return Params{}, errors.New("malformed parameter string: " + err.Error())
	}
	p := Defaults(specs)
	// Visit keys in sorted order so the reported error never depends on
	// map iteration order.
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sortStrings(keys)
	for _, key := range keys {
		vs := values[key]
		i := indexOf(specs, key)
		if i < 0 {
			return Params{}, errors.New("unknown parameter " + strconv.Quote(key))
		}
		if len(vs) != 1 {
			return Params{}, errors.New("parameter " + key + " given more than once")
		}
		v, err := strconv.ParseInt(strings.TrimSpace(vs[0]), 10, 64)
		if err != nil {
			return Params{}, errors.New("parameter " + key + " must be an integer")
		}
		s := specs[i]
		if v < s.Min || v > s.Max {
			return Params{}, errors.New("parameter " + key + "=" + strconv.FormatInt(v, 10) +
				" is outside the declared domain [" + strconv.FormatInt(s.Min, 10) + ", " + strconv.FormatInt(s.Max, 10) + "]")
		}
		if (v-s.Min)%s.Step != 0 {
			return Params{}, errors.New("parameter " + key + " must be a multiple of " + strconv.FormatInt(s.Step, 10) + " from " + strconv.FormatInt(s.Min, 10))
		}
		p.vals[i] = v
	}
	return p, nil
}

// ParseLenient parses a query string for Render: it never fails. Unknown
// keys and non-integers are ignored, out-of-domain values are clamped and
// off-step values rounded down. Every adjustment is reported as a warning.
func ParseLenient(specs []ParamSpec, query string) (Params, []string) {
	p := Defaults(specs)
	var warns []string
	if len(query) > MaxQueryLen {
		return p, []string{"query too long, using defaults"}
	}
	values, err := url.ParseQuery(strings.TrimPrefix(query, "?"))
	if err != nil {
		warns = append(warns, "could not fully parse the query")
	}
	// Iterate in declaration order so warnings are deterministic.
	for i, s := range specs {
		vs, ok := values[s.Key]
		if !ok || len(vs) == 0 {
			continue
		}
		v, err := strconv.ParseInt(strings.TrimSpace(vs[len(vs)-1]), 10, 64)
		if err != nil {
			warns = append(warns, "`"+s.Key+"` is not an integer, using the default")
			continue
		}
		if v < s.Min {
			warns = append(warns, "`"+s.Key+"` clamped to the domain minimum "+strconv.FormatInt(s.Min, 10))
			v = s.Min
		} else if v > s.Max {
			warns = append(warns, "`"+s.Key+"` clamped to the domain maximum "+strconv.FormatInt(s.Max, 10))
			v = s.Max
		}
		if r := (v - s.Min) % s.Step; r != 0 {
			v -= r
			warns = append(warns, "`"+s.Key+"` rounded to the step grid ("+strconv.FormatInt(v, 10)+")")
		}
		p.vals[i] = v
	}
	n := 0
	for key := range values {
		if indexOf(specs, key) < 0 {
			n++
		}
	}
	if n > 0 {
		warns = append(warns, Plural(n, "unknown parameter")+" ignored")
	}
	return p, warns
}

func indexOf(specs []ParamSpec, key string) int {
	for i, s := range specs {
		if s.Key == key {
			return i
		}
	}
	return -1
}

func sortStrings(a []string) {
	for i := 1; i < len(a); i++ {
		for j := i; j > 0 && a[j] < a[j-1]; j-- {
			a[j], a[j-1] = a[j-1], a[j]
		}
	}
}

// Plural returns "1 claim" / "2 claims".
func Plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}
