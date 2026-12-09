package graph

import (
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
)

// The whole graph is one lineage map of strings. Every key starts with a
// one-letter table and carries the scope, so a child graph that writes only
// its own scopes can never collide with its parent's keys, and a migration
// moves rows without knowing what they mean.
//
//	o/<scope>/<from>/<to>  -> "<weight>:<height>"   what from declared
//	i/<scope>/<to>/<from>  -> "<weight>:<height>"   the same edge, indexed by target
//	m/<scope>/<a>/<b>      -> "<mutual>"            only while mutual > 0, both directions
//	c/<scope>/<a>          -> "<label address>"     absent means a's own address
//	x/<scope>/<a>          -> "<addr>:<score>,...;<bumps>@<window start>"
//
// A scope never contains '/', which ValidateScope guarantees, so a prefix is
// always unambiguous. Values are strings, not structs: an encoded row costs
// its bytes, a stored struct ~780 B more (EFFECTIVE_GNO.md 2.1).
const (
	tOut     = "o/"
	tIn      = "i/"
	tMutual  = "m/"
	tCluster = "c/"
	tMatch   = "x/"
)

func edgeKey(scope string, from, to address) string {
	return tOut + scope + "/" + from.String() + "/" + to.String()
}

func inKey(scope string, to, from address) string {
	return tIn + scope + "/" + to.String() + "/" + from.String()
}

func mutualKey(scope string, a, b address) string {
	return tMutual + scope + "/" + a.String() + "/" + b.String()
}

func clusterKey(scope string, a address) string { return tCluster + scope + "/" + a.String() }

func matchKey(scope string, a address) string { return tMatch + scope + "/" + a.String() }

// prefixRange is the [start, end) range covering every key under prefix,
// which always ends in '/': the byte after '/' is '0'.
func prefixRange(prefix string) (string, string) {
	return prefix, prefix[:len(prefix)-1] + "0"
}

func outPrefix(scope string, from address) string {
	return tOut + scope + "/" + from.String() + "/"
}

func inPrefix(scope string, to address) string {
	return tIn + scope + "/" + to.String() + "/"
}

func mutualPrefix(scope string, a address) string {
	return tMutual + scope + "/" + a.String() + "/"
}

// lastSegment is the address after the final '/'.
func lastSegment(key string) address {
	return address(key[strings.LastIndex(key, "/")+1:])
}

func encodeEdge(w int, h int64) string {
	return strconv.Itoa(w) + ":" + strconv.FormatInt(h, 10)
}

func decodeEdge(v string) (int, int64) {
	i := strings.Index(v, ":")
	if i < 0 {
		return 0, 0
	}
	w, _ := strconv.Atoi(v[:i])
	h, _ := strconv.ParseInt(v[i+1:], 10, 64)
	return w, h
}

// slots is one person's match list plus the bump counter that protects it.
type slots struct {
	list        []affinity.Match
	bumps       int
	windowStart int64
}

func encodeSlots(s slots) string {
	parts := make([]string, 0, len(s.list))
	for _, m := range s.list {
		parts = append(parts, m.Addr.String()+":"+strconv.Itoa(m.Score))
	}
	return strings.Join(parts, ",") + ";" + strconv.Itoa(s.bumps) + "@" +
		strconv.FormatInt(s.windowStart, 10)
}

func decodeSlots(v string) slots {
	var s slots
	semi := strings.Index(v, ";")
	if semi < 0 {
		return s
	}
	if list := v[:semi]; list != "" {
		for _, item := range strings.Split(list, ",") {
			c := strings.Index(item, ":")
			if c < 0 {
				continue
			}
			score, _ := strconv.Atoi(item[c+1:])
			s.list = append(s.list, affinity.Match{Addr: address(item[:c]), Score: score})
		}
	}
	tail := v[semi+1:]
	if at := strings.Index(tail, "@"); at >= 0 {
		s.bumps, _ = strconv.Atoi(tail[:at])
		s.windowStart, _ = strconv.ParseInt(tail[at+1:], 10, 64)
	}
	return s
}
