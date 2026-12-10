// Package graph is the affinity graph: the implementation of the affinity
// package's Reader, on a lineage map, with progressive discovery, clusters
// and an incremental matching.
//
// A realm owns one *Graph, keeps it unexported, writes to it on behalf of the
// caller it verified, and hands everyone else a [View]:
//
//	var g, _ = graph.NewRoot("", graph.Options{})        // a canonical graph
//	ch, err := g.Set("", caller, to, 50, runtime.ChainHeight()) // for the verified caller
//	func Reader() graph.View { return g.View() }          // an affinity.Reader
//
// Any realm can run its own graph attached to somebody else's:
//
//	var mine, _ = graph.NewChild("myapp:", gen1.Reader(), graph.Options{})
//
// It reads every scope outside its prefix live through the parent, owns the
// scopes under its prefix outright (the parent's rows there are hidden), and
// has no power over the parent.
//
// What each part does and what it costs is in DESIGN.md, beside the affinity
// package. Live demo: the affinity realms under r/moul/affinity, and the
// example realms beside them.
package graph

import (
	"errors"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
)

const (
	// MaxOut is how many edges one person may declare per scope. It bounds
	// every per-person walk below, and therefore every read and write.
	MaxOut = 64
	// HopFanout is how many of the strongest mutual ties Suggest expands at
	// each of its two hops, and how many ties vote in a relabel.
	HopFanout = 16
	// MaxSuggest caps a Suggest answer.
	MaxSuggest = 20
	// MaxList caps Out and In.
	MaxList = 64
	// MatchSlots is k, the size of a match list.
	MatchSlots = 8
	// MaxBumps is how many times one person can lose a match to somebody
	// else's better proposal inside BumpWindow blocks.
	MaxBumps = 4
	// BumpWindow is the bump counter's window, in blocks.
	BumpWindow = 1000
	// HalfLife is the default age, in blocks, at which an edge counts half
	// in suggestions and clusters: 90 days at 3 s a block. Decay is computed
	// when read, from the height each side wrote its edge at, so it costs no
	// write; rewriting an edge, even at the same weight, makes it fresh.
	HalfLife = 2592000
)

// Options choose how a graph is built, once, at construction.
type Options struct {
	// Snapshots puts the graph on a copy-on-write tree so Snapshot and Pin
	// work, at about 4.4x the storage per row. Leave it off unless this
	// graph's owner actually takes snapshots: the canonical graph does not.
	Snapshots bool
	// Heir makes a child read its parent's rows in its own scopes too,
	// instead of owning them outright. It is for an heir taking over a
	// parent that can no longer write those scopes (paused or frozen): with
	// a live parent writing them, the child's matches, labels and counts
	// would go stale under the parent's writes. An heir takes the parent's
	// prefix exactly: a narrower one would let a migration delete rows the
	// heir cannot keep, a wider one would claim scopes the parent never had.
	Heir bool
	// HalfLife is the age in blocks at which an edge counts half in
	// suggestions and clusters: 0 for the package's HalfLife, negative for
	// no decay. A short-lived scope (an event) wants a short one. Mutual,
	// Mutuals, Out and Matches always report the weights as declared.
	HalfLife int64
}

// Graph is a writable affinity graph. Use [NewRoot] or [NewChild].
type Graph struct {
	kv     *lineage.Map
	prefix string
	owns   bool  // a child that hides its parent's rows under prefix
	hl     int64 // resolved half-life; 0 means no decay
}

// MaxHalfLife bounds Options.HalfLife (about 100,000 years at 3 s), so
// decay's integer arithmetic cannot overflow; "never" is a negative one.
const MaxHalfLife = 1 << 40

// halfLifeOf resolves o.HalfLife; inherited is what 0 means.
func halfLifeOf(o Options, inherited int64) (int64, error) {
	switch {
	case o.HalfLife == 0:
		return inherited, nil
	case o.HalfLife < 0:
		return 0, nil
	case o.HalfLife > MaxHalfLife:
		return 0, errors.New("graph: a half-life is at most " + strconv.FormatInt(MaxHalfLife, 10) +
			" blocks; a negative one means no decay")
	}
	return o.HalfLife, nil
}

// validatePrefix accepts "" or a valid scope ending in ':'. Prefixes match
// raw strings, so without the separator "dao" would also own "daoist".
func validatePrefix(prefix string) error {
	if err := affinity.ValidateScope(prefix); err != nil {
		return err
	}
	if prefix != "" && prefix[len(prefix)-1] != ':' {
		return errors.New("graph: a prefix ends with ':' (" + strconv.Quote(prefix) +
			" would also claim every scope that merely starts with it)")
	}
	return nil
}

// NewRoot makes a graph that may write only scopes starting with prefix
// ("" for any scope, otherwise a name ending in ':').
func NewRoot(prefix string, o Options) (*Graph, error) {
	if err := validatePrefix(prefix); err != nil {
		return nil, err
	}
	hl, err := halfLifeOf(o, HalfLife)
	if err != nil {
		return nil, err
	}
	kv, err := lineage.NewWith(nil, lineage.Root, lineage.Options{Snapshots: o.Snapshots})
	if err != nil {
		return nil, err
	}
	return &Graph{kv: kv, prefix: prefix, hl: hl}, nil
}

// NewChild makes a graph over parent that may write only scopes starting
// with prefix. A parent obtained from SnapshotView or Pin attaches as Pinned,
// any other as Follow.
//
// Unless o.Heir is set, the child's own scopes are its alone: the
// parent's rows under prefix are hidden, so prefix cannot be "" (it would
// hide the whole parent).
//
// A child decays with its parent's half-life unless o.HalfLife says
// otherwise, and then that half-life applies to every scope it reads, its
// parent's included. An heir keeps its parent's: the cluster totals it
// inherits were computed with it.
func NewChild(prefix string, parent View, o Options) (*Graph, error) {
	if err := validatePrefix(prefix); err != nil {
		return nil, err
	}
	if parent.kv == nil {
		return nil, errors.New("graph: a child needs a parent View; use NewRoot for a root")
	}
	hl, err := halfLifeOf(o, parent.hl)
	if err != nil {
		return nil, err
	}
	if o.Heir && hl != parent.hl {
		return nil, errors.New("graph: an heir keeps its parent's half-life; leave Options.HalfLife at 0")
	}
	src := parent.kv
	if !o.Heir {
		if prefix == "" {
			return nil, errors.New("graph: a child owns the scopes under its prefix, and \"\" would hide its whole parent; pass a prefix, or Options.Heir for an heir")
		}
		src = masked{r: src, prefix: prefix}
	} else if prefix != parent.prefix {
		// An heir takes over exactly what its parent owned. Narrower, a
		// Migrate would delete rows from the parent that Absorb cannot keep;
		// wider, it would claim scopes whose rows come from further up, from a
		// graph that may still be live.
		return nil, errors.New("graph: an heir takes its parent's prefix exactly: " +
			strconv.Quote(parent.prefix) + ", not " + strconv.Quote(prefix))
	}
	mode := lineage.Follow
	if parent.pinned {
		mode = lineage.Pinned
	}
	kv, err := lineage.NewWith(src, mode, lineage.Options{Snapshots: o.Snapshots})
	if err != nil {
		return nil, err
	}
	return &Graph{kv: kv, prefix: prefix, owns: !o.Heir, hl: hl}, nil
}

// View is the read-only, live handle to give other realms.
func (g *Graph) View() View {
	return View{kv: g.kv.View(), prefix: g.prefix, over: g.heirOver(), hl: g.hl}
}

func (g *Graph) read() View { return View{kv: g.kv, prefix: g.prefix, hl: g.hl} }

// heirOver is, for an heir, the parent it was built over; nil otherwise.
func (g *Graph) heirOver() lineage.Reader {
	if g.owns {
		return nil
	}
	return g.kv.Parent()
}

// parentReader is the parent this graph reads through, without the mask a
// child that owns its scopes puts over it; nil for a root.
func (g *Graph) parentReader() lineage.Reader {
	p := g.kv.Parent()
	if m, ok := p.(masked); ok {
		return m.r
	}
	return p
}

// Reparent moves a FOLLOW child onto next, the heir of the graph it follows,
// so it keeps reading the rows its paused parent migrates away. next must be
// the View of a graph built with Options.Heir directly over this child's
// current parent ([View.HeirOf]); anything else is refused, so a child can
// never be pointed at unrelated data. The child's own rows and its own
// scopes are untouched. Who may trigger it is the owning realm's call: the
// rule it should apply is that next is the heir the parent itself
// registered.
func (g *Graph) Reparent(next View) error {
	old := g.parentReader()
	if old == nil {
		return errors.New("graph: a root has no parent to replace")
	}
	if !next.heirOf(old) {
		return errors.New("graph: Reparent takes only an heir built directly over this graph's parent")
	}
	var src lineage.Reader = next.kv
	if g.owns {
		src = masked{r: src, prefix: g.prefix}
	}
	return g.kv.Reparent(src)
}

// Prefix is the scope prefix this graph may write.
func (g *Graph) Prefix() string { return g.prefix }

// Reads, for the owning realm's convenience. Same answers as View.

func (g *Graph) Edge(scope string, from, to address) (affinity.Edge, bool) {
	return g.read().Edge(scope, from, to)
}
func (g *Graph) Out(scope string, from address, limit int) []affinity.Edge {
	return g.read().Out(scope, from, limit)
}
func (g *Graph) In(scope string, to, after address, limit int) []affinity.Edge {
	return g.read().In(scope, to, after, limit)
}
func (g *Graph) Mutual(scope string, a, b address) int { return g.read().Mutual(scope, a, b) }
func (g *Graph) Mutuals(scope string, a address, limit int) []affinity.Match {
	return g.read().Mutuals(scope, a, limit)
}
func (g *Graph) Suggest(scope string, a address, n int) []affinity.Suggestion {
	return g.read().Suggest(scope, a, n)
}
func (g *Graph) Cluster(scope string, a address) address { return g.read().Cluster(scope, a) }
func (g *Graph) Matches(scope string, a address, limit int) []affinity.Match {
	return g.read().Matches(scope, a, limit)
}

func (g *Graph) checkScope(scope string) error {
	if err := affinity.ValidateScope(scope); err != nil {
		return err
	}
	if !strings.HasPrefix(scope, g.prefix) {
		return errors.New("graph: this graph writes only scopes starting with " +
			strconv.Quote(g.prefix) + ", not " + strconv.Quote(scope))
	}
	return nil
}

// ValidAddress is IsValid, lowercase only: bech32 accepts an all-uppercase
// spelling of the same address, which would otherwise be a second identity
// (a self-edge, a separate page, a separate In list).
//
// One byte, not a loop over all of them: bech32 refuses a mixed-case string,
// so once IsValid holds the address is all lowercase or all uppercase, and
// its first byte says which. It runs twice per write, and the 40-byte loops
// (strings.ToLower in round 3, a byte loop after) cost up to 8% of a write's
// gas in the interpreter. TestValidAddress pins the mixed-case refusal this
// relies on.
func ValidAddress(a address) bool {
	s := string(a)
	return len(s) > 0 && (s[0] < 'A' || s[0] > 'Z') && a.IsValid()
}

func checkPair(from, to address) error {
	if !ValidAddress(from) || !ValidAddress(to) {
		return errors.New("graph: invalid address (lowercase bech32 only)")
	}
	if from == to {
		return errors.New("graph: an affinity for yourself is not an edge")
	}
	return nil
}

// Change is what a write did beyond the edge itself: what a realm emits so an
// indexer can rebuild matches and clusters from events alone.
type Change struct {
	// Changed reports that the edge itself changed: false for removing an
	// edge that did not exist, which is then nothing to announce.
	Changed bool
	// Unmatched lists the matches the write dissolved: the pair's own, when
	// its mutual affinity fell to zero (one side lowered, removed or vetoed).
	Unmatched []Unmatch
	// Relabeled lists whose cluster label moved, in the order relabelled.
	Relabeled []address
}

// Unmatch is one dissolved match: A lost B. The match is gone at both ends;
// A is the side the event is about (the one displaced, for a bump).
type Unmatch struct {
	A, B address
}

// Set records from's affinity for to in scope, at block height, and reports
// what changed besides the edge. Weight 0 removes the edge (a tombstone when
// a parent layer holds it). The caller is responsible for from being the
// verified caller: this package cannot see who is asking.
//
// One Set writes at most nine rows: the edge in both indexes, the other
// side's edge (its copy of this weight and height), both people's rows, up
// to three cluster totals and the scope total. It reads two edges and two
// person rows, and for each of the two relabels scans one person's edges (at
// most MaxOut), reads HopFanout labels and up to ModCandidates+1 cluster
// totals.
func (g *Graph) Set(scope string, from, to address, weight int, height int64) (Change, error) {
	if err := g.checkScope(scope); err != nil {
		return Change{}, err
	}
	if err := checkPair(from, to); err != nil {
		return Change{}, err
	}
	if err := affinity.ValidateWeight(weight); err != nil {
		return Change{}, err
	}
	v := g.read()
	t := g.begin(scope)
	_, existed := v.edge(scope, from, to)
	back, hasBack := v.edge(scope, to, from)
	pf := t.get(from)
	ek, ik := edgeKey(scope, from, to), inKey(scope, to, from)
	if weight == 0 {
		if _, err := g.kv.Delete(ek); err != nil {
			return Change{}, err
		}
		if _, err := g.kv.Delete(ik); err != nil {
			return Change{}, err
		}
		if existed && pf.deg > 0 {
			pf.deg--
			t.put(from, pf)
		}
	} else {
		if !existed {
			if pf.deg >= MaxOut {
				return Change{}, errors.New("graph: " + strconv.Itoa(MaxOut) +
					" edges already declared in this scope; remove one first")
			}
			pf.deg++
			t.put(from, pf)
		}
		e := edgeVal{w: weight, h: height, rw: back.w, rh: back.h, hasRW: hasBack}
		if err := g.kv.Set(ek, encodeEdge(e)); err != nil {
			return Change{}, err
		}
		if err := g.kv.Set(ik, encodeEdge(edgeVal{w: weight, h: height})); err != nil {
			return Change{}, err
		}
	}
	// The other side's row carries this weight and its height; a rewrite at
	// the same weight still refreshes the height, which is what decay reads.
	if hasBack {
		nb := back
		nb.rw, nb.hasRW, nb.rh = weight, weight != 0, height
		if weight == 0 {
			nb.rh = 0
		}
		if nb != back {
			if err := g.kv.Set(edgeKey(scope, to, from), encodeEdge(nb)); err != nil {
				return Change{}, err
			}
		}
	}
	mu := 0
	if hasBack {
		mu = affinity.MutualOf(weight, back.w)
	}
	t.rescore(from, to, mu)
	t.relabel(from, height)
	t.relabel(to, height)
	t.change.Changed = existed || weight != 0
	return t.change, t.save()
}

// Remove is Set with weight 0.
func (g *Graph) Remove(scope string, from, to address, height int64) (Change, error) {
	return g.Set(scope, from, to, 0, height)
}

// Refresh recomputes a's cluster label from its neighbours' current labels,
// with ties decayed to block height. Labels move only when touched, so this
// is how somebody whose friends regrouped, or whose ties aged, catches up
// without writing an edge.
func (g *Graph) Refresh(scope string, a address, height int64) (Change, error) {
	if err := g.checkScope(scope); err != nil {
		return Change{}, err
	}
	t := g.begin(scope)
	t.relabel(a, height)
	return t.change, t.save()
}

// tx batches the person rows one write touches, so a person who appears
// twice (an endpoint who is also a displaced match) is read and saved once.
type tx struct {
	g      *Graph
	scope  string
	cache  map[address]person
	order  []address // first-touch order: saving walks it, never the map
	dirty  map[address]bool
	change Change

	// The cluster totals and the scope total, the same way.
	tots     map[address]int64
	totOrder []address
	totDirty map[address]bool
	m2       int64
	m2Loaded bool
	m2Dirty  bool
}

func (g *Graph) begin(scope string) *tx {
	return &tx{g: g, scope: scope, cache: map[address]person{}, dirty: map[address]bool{},
		tots: map[address]int64{}, totDirty: map[address]bool{}}
}

func (t *tx) get(a address) person {
	if p, ok := t.cache[a]; ok {
		return p
	}
	p := t.g.read().person(t.scope, a)
	t.cache[a] = p
	t.order = append(t.order, a)
	return p
}

func (t *tx) put(a address, p person) {
	t.cache[a] = p
	t.dirty[a] = true
}

func (t *tx) save() error {
	for _, a := range t.order {
		if !t.dirty[a] {
			continue
		}
		p := t.cache[a]
		k := personKey(t.scope, a)
		if p.empty() {
			if _, err := t.g.kv.Delete(k); err != nil {
				return err
			}
			continue
		}
		sortMatches(p.list)
		if err := t.g.kv.Set(k, encodePerson(p)); err != nil {
			return err
		}
	}
	return t.saveTotals()
}

// relabel is one local modularity move for a at block now (one Louvain step,
// exploration loop 2: it beat label propagation on every planted graph with
// drift, DESIGN.md "Measured: suggestions and clusters").
//
// a's strength k(a) is the sum of its decayed mutual ties, refreshed here
// and kept in its person row; each cluster's total strength tot(L) and the
// scope's 2m are rows kept current with it. Among a's current label and the
// ModCandidates labels its HopFanout strongest ties weigh most, a takes the
// one with the largest gain k(a,L) - k(a)*tot(L)/2m (tot without a for its
// own), in integers; a tie keeps the current label, then goes to the
// smallest address. Joining a cluster pays only when the ties into it beat
// what its size would predict, which is what stops one label from flooding
// the graph through a few bridges. With no mutual tie, a is its own cluster.
//
// Only a's own strength is refreshed: its neighbours' are as of their last
// touch, so a cluster's total lags its members' decay until they act.
func (t *tx) relabel(a address, now int64) {
	all := t.g.read().mutualsAt(t.scope, a, now)
	var st int64
	for _, n := range all {
		st += int64(n.Score)
	}
	ties := all
	if len(ties) > HopFanout {
		ties = ties[:HopFanout]
	}
	p := t.get(a)
	cur := a
	if p.label != "" {
		cur = p.label
	}
	if d := st - p.st; d != 0 {
		p.st = st
		t.put(a, p)
		t.addTotal(cur, d)
		t.m2 = t.scopeTotal() + d
		t.m2Dirty = true
	}
	best := a
	if len(ties) > 0 {
		kaL := map[address]int64{}
		var labels []address
		for _, n := range ties {
			l := t.labelOf(n.Addr)
			if _, seen := kaL[l]; !seen {
				labels = append(labels, l)
			}
			kaL[l] += int64(n.Score)
		}
		sort.Sort(byPull{labels, kaL})
		if len(labels) > ModCandidates {
			labels = labels[:ModCandidates]
		}
		sort.Sort(addrs(labels))
		m2 := t.scopeTotal()
		gain := func(l address) int64 {
			tot := t.total(l)
			if l == cur {
				tot -= p.st
			}
			return kaL[l] - share(st, tot, m2)
		}
		best = cur
		bg := gain(cur)
		for _, l := range labels {
			if l == cur {
				continue
			}
			if g := gain(l); g > bg {
				best, bg = l, g
			}
		}
	}
	if best != cur {
		t.addTotal(cur, -p.st)
		t.addTotal(best, p.st)
	}
	nl := best
	if nl == a {
		nl = ""
	}
	if nl != p.label {
		p.label = nl
		t.put(a, p)
		t.change.Relabeled = append(t.change.Relabeled, a)
	}
}

// share is st*tot/m2 without overflow: st is at most MaxOut*10000, under
// 2^20, so tot and m2 are scaled down together while either passes 2^40.
func share(st, tot, m2 int64) int64 {
	for tot > 1<<40 || m2 > 1<<40 {
		tot >>= 1
		m2 >>= 1
	}
	if m2 <= 0 {
		m2 = 1
	}
	return st * tot / m2
}

// ModCandidates is how many of the labels a's ties carry a relabel weighs
// besides a's own, the ones its ties pull toward most: each costs a row
// read, and the harness found no change from weighing all of them.
const ModCandidates = 4

// byPull orders labels by the tie weight pulling toward them, then address.
type byPull struct {
	l []address
	w map[address]int64
}

func (s byPull) Len() int      { return len(s.l) }
func (s byPull) Swap(i, j int) { s.l[i], s.l[j] = s.l[j], s.l[i] }
func (s byPull) Less(i, j int) bool {
	if s.w[s.l[i]] != s.w[s.l[j]] {
		return s.w[s.l[i]] > s.w[s.l[j]]
	}
	return s.l[i] < s.l[j]
}

type addrs []address

func (s addrs) Len() int           { return len(s) }
func (s addrs) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }
func (s addrs) Less(i, j int) bool { return s[i] < s[j] }

// total is cluster l's strength as this transaction sees it.
func (t *tx) total(l address) int64 {
	if v, ok := t.tots[l]; ok {
		return v
	}
	var v int64
	if raw, ok := t.g.kv.Get(totalKey(t.scope, l)); ok {
		v, _ = strconv.ParseInt(raw, 10, 64)
	}
	t.tots[l] = v
	t.totOrder = append(t.totOrder, l)
	return v
}

func (t *tx) addTotal(l address, d int64) {
	t.tots[l] = t.total(l) + d
	t.totDirty[l] = true
}

// scopeTotal is twice the scope's total mutual weight, as of each person's
// last touch.
func (t *tx) scopeTotal() int64 {
	if !t.m2Loaded {
		if raw, ok := t.g.kv.Get(scopeKey(t.scope)); ok {
			t.m2, _ = strconv.ParseInt(raw, 10, 64)
		}
		t.m2Loaded = true
	}
	return t.m2
}

// saveTotals writes the cluster and scope totals this transaction moved; a
// total back at zero deletes its row.
func (t *tx) saveTotals() error {
	put := func(k string, v int64) error {
		if v == 0 {
			_, err := t.g.kv.Delete(k)
			return err
		}
		return t.g.kv.Set(k, strconv.FormatInt(v, 10))
	}
	for _, l := range t.totOrder {
		if t.totDirty[l] {
			if err := put(totalKey(t.scope, l), t.tots[l]); err != nil {
				return err
			}
		}
	}
	if t.m2Dirty {
		return put(scopeKey(t.scope), t.m2)
	}
	return nil
}

// labelOf is n's label as this transaction sees it: a pending relabel in the
// same call wins over the stored row.
func (t *tx) labelOf(n address) address {
	var l address
	if p, ok := t.cache[n]; ok {
		l = p.label
	} else if raw, ok := t.g.kv.Get(personKey(t.scope, n)); ok {
		l = labelOf(raw)
	}
	if l == "" {
		return n
	}
	return l
}
