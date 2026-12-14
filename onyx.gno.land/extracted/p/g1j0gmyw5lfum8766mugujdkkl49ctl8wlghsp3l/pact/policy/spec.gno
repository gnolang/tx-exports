// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import (
	"strconv"
	"strings"
	"time"
)

// Spec is a declarative rule tree. Compile constructs only the canonical
// built-in types in this package. There is no callback field.
type Spec struct {
	Op       string
	Name     string
	Denom    string
	Party    string
	Addrs    []string
	Min      int64
	Max      int64
	Cap      int64
	Bucket   int64
	Window   int64
	Start    int64
	End      int64
	Children []Spec
}

func groupOp(op string) bool {
	return op == "all" || op == "any" || op == "not"
}

// AllSpec, AnySpec, and NotSpec build group nodes.
func AllSpec(children ...Spec) Spec { return Spec{Op: "all", Children: children} }

// AnySpec builds an any-node.
func AnySpec(children ...Spec) Spec { return Spec{Op: "any", Children: children} }

// NotSpec builds a not-node around one child.
func NotSpec(child Spec) Spec { return Spec{Op: "not", Children: []Spec{child}} }

// PauseSpec builds a pause guard.
func PauseSpec() Spec { return Spec{Op: "pause"} }

// AllowSpec builds an allowlist node. addrs are address strings.
func AllowSpec(party string, addrs ...string) Spec {
	return Spec{Op: "allow", Party: party, Addrs: append([]string(nil), addrs...)}
}

// DenySpec builds a denylist node.
func DenySpec(party string, addrs ...string) Spec {
	return Spec{Op: "deny", Party: party, Addrs: append([]string(nil), addrs...)}
}

// AmountSpec builds a per-transaction amount limit.
func AmountSpec(denom string, minAmt, maxAmt int64) Spec {
	return Spec{Op: "amount", Denom: denom, Min: minAmt, Max: maxAmt}
}

// SpendSpec builds a fixed-bucket spending cap.
func SpendSpec(name, denom, party string, capAmt, bucketSec, window int64) Spec {
	return Spec{
		Op: "spend", Name: name, Denom: denom, Party: party,
		Cap: capAmt, Bucket: bucketSec, Window: window,
	}
}

// RateSpec builds a per-bucket transaction count limit.
func RateSpec(name, party string, maxN, bucketSec int64) Spec {
	return Spec{Op: "rate", Name: name, Party: party, Max: maxN, Bucket: bucketSec}
}

// WindowSpec builds a time window. Unix seconds, 0 means that bound is unset.
func WindowSpec(start, end int64) Spec {
	return Spec{Op: "window", Start: start, End: end}
}

// Compile constructs a canonical Policy. Unknown ops and extra children on
// leaves return an error. The result never calls out to caller-supplied code.
func (s Spec) Compile() (Policy, error) {
	return compileSpec(s, 0)
}

func compileSpec(s Spec, depth int) (Policy, error) {
	if depth > MaxSpecDepth {
		return nil, ErrSpecDepth
	}
	switch s.Op {
	case "all", "any":
		if len(s.Children) == 0 || len(s.Children) > MaxChildren {
			return nil, ErrSpecChild
		}
		ps := make([]Policy, len(s.Children))
		for i, c := range s.Children {
			p, err := compileSpec(c, depth+1)
			if err != nil {
				return nil, err
			}
			ps[i] = p
		}
		if s.Op == "all" {
			return All(ps...), nil
		}
		return Any(ps...), nil
	case "not":
		if len(s.Children) != 1 {
			return nil, ErrSpecChild
		}
		inner, err := compileSpec(s.Children[0], depth+1)
		if err != nil {
			return nil, err
		}
		return Not(inner), nil
	case "pause":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		return NewPauseGuard(), nil
	case "allow", "deny":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		addrs, err := parseAddrList(s.Addrs)
		if err != nil {
			return nil, err
		}
		if s.Op == "allow" {
			return NewAllowlist(s.Name, s.Party, addrs)
		}
		return NewDenylist(s.Name, s.Party, addrs)
	case "amount":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		return NewAmountLimit(s.Name, s.Denom, s.Min, s.Max)
	case "spend":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		return NewSpendingCap(s.Name, s.Denom, s.Party, s.Cap, s.Bucket, s.Window)
	case "rate":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		return NewRateLimit(s.Name, s.Party, s.Max, s.Bucket)
	case "window":
		if len(s.Children) != 0 {
			return nil, ErrSpecChild
		}
		var start, end time.Time
		if s.Start != 0 {
			if s.Start < 0 {
				return nil, ErrBadWindow
			}
			start = time.Unix(s.Start, 0)
		}
		if s.End != 0 {
			if s.End < 0 {
				return nil, ErrBadWindow
			}
			end = time.Unix(s.End, 0)
		}
		return NewTimeWindow(s.Name, start, end)
	default:
		return nil, ErrUnknownOp
	}
}

func parseAddrList(in []string) ([]address, error) {
	out := make([]address, len(in))
	for i, s := range in {
		if !validAddress(s) {
			return nil, ErrBadAddress
		}
		out[i] = address(s)
	}
	return out, nil
}

// MustCompile panics when Compile fails.
func MustCompile(s Spec) Policy {
	p, err := s.Compile()
	if err != nil {
		panic(err.Error())
	}
	return p
}

// Canonical returns a stable text form. ParseText(Canonical()) round-trips
// the fields Compile reads.
func (s Spec) Canonical() string {
	var b strings.Builder
	writeSpec(&b, s, 0)
	return b.String()
}

func writeSpec(b *strings.Builder, s Spec, depth int) {
	pad := strings.Repeat("  ", depth)
	b.WriteString(pad)
	b.WriteString(s.Op)
	writeKV(b, "name", s.Name)
	switch s.Op {
	case "allow", "deny":
		writeKV(b, "party", s.Party)
		if len(s.Addrs) > 0 {
			b.WriteString(" addrs=")
			b.WriteString(strings.Join(s.Addrs, ","))
		}
	case "amount":
		writeKV(b, "denom", s.Denom)
		b.WriteString(" min=")
		b.WriteString(strconv.FormatInt(s.Min, 10))
		b.WriteString(" max=")
		b.WriteString(strconv.FormatInt(s.Max, 10))
	case "spend":
		writeKV(b, "denom", s.Denom)
		writeKV(b, "party", s.Party)
		b.WriteString(" cap=")
		b.WriteString(strconv.FormatInt(s.Cap, 10))
		b.WriteString(" bucket=")
		b.WriteString(strconv.FormatInt(s.Bucket, 10))
		b.WriteString(" window=")
		b.WriteString(strconv.FormatInt(s.Window, 10))
	case "rate":
		writeKV(b, "party", s.Party)
		b.WriteString(" max=")
		b.WriteString(strconv.FormatInt(s.Max, 10))
		b.WriteString(" bucket=")
		b.WriteString(strconv.FormatInt(s.Bucket, 10))
	case "window":
		b.WriteString(" start=")
		b.WriteString(strconv.FormatInt(s.Start, 10))
		b.WriteString(" end=")
		b.WriteString(strconv.FormatInt(s.End, 10))
	}
	b.WriteByte('\n')
	if groupOp(s.Op) {
		for _, c := range s.Children {
			writeSpec(b, c, depth+1)
		}
		b.WriteString(pad)
		b.WriteString("end\n")
	}
}

func writeKV(b *strings.Builder, k, v string) {
	if v == "" {
		return
	}
	b.WriteByte(' ')
	b.WriteString(k)
	b.WriteByte('=')
	b.WriteString(v)
}
