package graph

import (
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
)

// The whole graph is one lineage map of strings. Every key starts with a
// one-letter table and carries the scope, so a child graph that writes only
// its own scopes can never collide with its parent's keys, and a migration
// moves rows without knowing what they mean.
//
//	o/<scope>/<from>/<to>  -> "<w>:<h>[:<rw>:<rh>]"  what from declared; rw/rh: to's weight for from, and its height
//	i/<scope>/<to>/<from>  -> "<w>:<h>"              the same edge, indexed by target
//	u/<scope>/<a>          -> "<deg>|<label>|<bumps>@<window>|<addr>:<score>,...|<strength>"
//	l/<scope>/<label>      -> "<total>"              the strength of a cluster: the sum of its members'
//	m/<scope>/m            -> "<total>"              twice the scope's total mutual weight
//
// The last two are what the modularity move needs (exploration loop 2,
// DESIGN.md): one row per cluster, one per scope. Strengths are on the x100
// scale of mutualAt and as of each person's last touch.
//
// Three edge and person rows where there were five. The mutual affinity of a pair needs no
// row of its own: each side's edge carries the other side's weight (rw), so
// Mutual is one read and Mutuals is the scan of a's own edges. Everything
// derived about one person (out-degree, cluster label, match list, bump
// counter) shares one row, which is absent while all of it is empty. On a B+
// tree a row is ~490 B of storage, nearly all of it node overhead, so a row
// saved is worth far more than any byte shaved off a value.
//
// A scope never contains '/', which ValidateScope guarantees, so a prefix is
// always unambiguous. Values are strings, not structs: an encoded row costs
// its bytes, a stored struct ~780 B more (EFFECTIVE_GNO.md 2.1).
const (
	tOut    = "o/"
	tIn     = "i/"
	tPerson = "u/"
	tTotal  = "l/"
	tScope  = "m/"
)

func totalKey(scope string, label address) string { return tTotal + scope + "/" + label.String() }

func scopeKey(scope string) string { return tScope + scope + "/m" }

func edgeKey(scope string, from, to address) string {
	return tOut + scope + "/" + from.String() + "/" + to.String()
}

func inKey(scope string, to, from address) string {
	return tIn + scope + "/" + to.String() + "/" + from.String()
}

func personKey(scope string, a address) string { return tPerson + scope + "/" + a.String() }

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

// scopeOf is the scope segment of any graph key, and whether the key has
// one: everything between the first and the second '/'.
func scopeOf(key string) (string, bool) {
	i := strings.IndexByte(key, '/')
	if i < 0 {
		return "", false
	}
	j := strings.IndexByte(key[i+1:], '/')
	if j < 0 {
		return "", false
	}
	return key[i+1 : i+1+j], true
}

// lastSegment is the address after the final '/'.
func lastSegment(key string) address {
	return address(key[strings.LastIndex(key, "/")+1:])
}

// edgeVal is one o/ or i/ row.
type edgeVal struct {
	w     int
	h     int64
	rw    int   // the other side's weight for this pair (o/ rows only)
	rh    int64 // the height the other side wrote it at (o/ rows only)
	hasRW bool  // whether the other side declared anything
}

func (e edgeVal) mutual() int {
	if !e.hasRW {
		return 0
	}
	return affinity.MutualOf(e.w, e.rw)
}

// mutualAt is the pair's mutual affinity at block now, each side's weight
// decayed from the height it was written at, scaled by 100 (0..10000) so a
// decayed tie keeps its resolution. With hl 0 it is mutual() * 100.
func (e edgeVal) mutualAt(now, hl int64) int {
	if !e.hasRW || e.w <= 0 || e.rw <= 0 {
		return 0
	}
	return affinity.MutualOf(decay(e.w*100, now-e.h, hl), decay(e.rw*100, now-e.rh, hl))
}

// decay scales x by 2^(-age/hl): exact at every whole half-life, linear in
// between, rounded, in integers. hl <= 0 or age <= 0 leaves x as it is. A
// write is never in the future of a read on chain; a negative age only
// happens when a caller passes an old height, and counts as fresh.
func decay(x int, age, hl int64) int {
	if hl <= 0 || age <= 0 {
		return x
	}
	k := age / hl
	if k >= 20 {
		return 0
	}
	r := age % hl
	return int((int64(x)*(2*hl-r) + hl) / (2 * hl) >> uint(k))
}

// An o/ row with a reverse weight carries the reverse height too, so a
// decayed mutual is still one read: "w:h:rw:rh". A row written before the
// height was carried ("w:h:rw") reads its own height for both sides.
func encodeEdge(e edgeVal) string {
	s := strconv.Itoa(e.w) + ":" + strconv.FormatInt(e.h, 10)
	if e.hasRW {
		s += ":" + strconv.Itoa(e.rw) + ":" + strconv.FormatInt(e.rh, 10)
	}
	return s
}

func decodeEdge(v string) edgeVal {
	var e edgeVal
	f := strings.SplitN(v, ":", 4)
	if len(f) < 2 {
		return e
	}
	e.w = atoi(f[0])
	e.h, _ = strconv.ParseInt(f[1], 10, 64)
	if len(f) >= 3 {
		e.rw, e.hasRW, e.rh = atoi(f[2]), true, e.h
	}
	if len(f) == 4 {
		e.rh, _ = strconv.ParseInt(f[3], 10, 64)
	}
	return e
}

// person is everything derived about one address in one scope.
type person struct {
	deg         int     // edges declared in this scope, so the MaxOut check is one read
	label       address // cluster label; "" means the person's own address
	bumps       int
	windowStart int64
	list        []affinity.Match
	st          int64 // decayed mutual strength as of the last relabel, x100
}

func (p person) empty() bool {
	return p.deg == 0 && p.label == "" && p.bumps == 0 && len(p.list) == 0 && p.st == 0
}

func encodePerson(p person) string {
	parts := make([]string, 0, len(p.list))
	for _, m := range p.list {
		parts = append(parts, m.Addr.String()+":"+strconv.Itoa(m.Score))
	}
	s := strconv.Itoa(p.deg) + "|" + p.label.String() + "|" + strconv.Itoa(p.bumps) + "@" +
		strconv.FormatInt(p.windowStart, 10) + "|" + strings.Join(parts, ",")
	if p.st != 0 {
		s += "|" + strconv.FormatInt(p.st, 10)
	}
	return s
}

func decodePerson(v string) person {
	var p person
	f := strings.SplitN(v, "|", 5)
	if len(f) < 4 {
		return p
	}
	if len(f) == 5 {
		p.st, _ = strconv.ParseInt(f[4], 10, 64)
	}
	p.deg = atoi(f[0])
	p.label = address(f[1])
	if at := strings.IndexByte(f[2], '@'); at >= 0 {
		p.bumps = atoi(f[2][:at])
		p.windowStart, _ = strconv.ParseInt(f[2][at+1:], 10, 64)
	}
	if f[3] != "" {
		for _, item := range strings.Split(f[3], ",") {
			c := strings.IndexByte(item, ':')
			if c < 0 {
				continue
			}
			p.list = append(p.list, affinity.Match{Addr: address(item[:c]), Score: atoi(item[c+1:])})
		}
	}
	return p
}

// labelOf reads only the label field, without decoding the match list: a
// relabel reads one per neighbour.
func labelOf(v string) address {
	i := strings.IndexByte(v, '|')
	if i < 0 {
		return ""
	}
	j := strings.IndexByte(v[i+1:], '|')
	if j < 0 {
		return ""
	}
	return address(v[i+1 : i+1+j])
}

func atoi(s string) int {
	n := 0
	neg := false
	for i := 0; i < len(s); i++ {
		if i == 0 && s[i] == '-' {
			neg = true
			continue
		}
		if s[i] < '0' || s[i] > '9' {
			return 0
		}
		n = n*10 + int(s[i]-'0')
	}
	if neg {
		return -n
	}
	return n
}
