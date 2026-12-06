// Package rpcatlas is RPC Atlas: an open, on-chain registry of public Gno
// endpoints (RPC, websocket, gnoweb, indexers) and their health as observed
// by independent probers.
//
//   - Anyone lists an endpoint. The lister is shown next to it, and gets an
//     "active validator" badge only if the lister is the operator address of a
//     valoper whose signing key is in the current validator set.
//   - Anyone probes. Only each prober's latest observation per endpoint is
//     kept, so storage does not grow with time.
//   - The verdict (live / lagging / down / stale / unknown) is computed by the
//     pure package atlasscore from fresh probes only, against a per-chain
//     reference height (the median of the endpoints that answer).
package rpcatlas

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	score "gno.land/p/g1e8vfg5h2z2s4ejgycjgwpymgjhjcskm8rzzxgw/atlasscore"
	valopers "gno.land/r/gnops/valopers"
	validators "gno.land/r/sys/validators/v0"
)

const (
	MaxEndpointsPerLister = 20
	MaxProbersPerEndpoint = 16
	MaxURLLen             = 200
	MaxLabelLen           = 48
	MaxChainIDLen         = 32
	MaxBatchLines         = 50
	MaxLatencyMs          = 120000
)

// Kinds of endpoints the atlas accepts.
var kinds = []string{"rpc", "ws", "gnoweb", "indexer"}

// Endpoint is one listed public access point.
type Endpoint struct {
	ID      int
	ChainID string
	Kind    string
	URL     string
	Label   string
	Lister  address
	AddedAt int64 // chain height

	probes *avl.Tree // prober address -> score.Probe
}

var (
	// A probe stays fresh for 2000 blocks (about 2 hours on onyx-1), so a prober
	// that runs once an hour can miss one run without its endpoints going stale.
	params      = score.Params{MaxLag: 20, MaxAge: 2000}
	endpoints   = avl.NewTree() // padded id -> *Endpoint
	byURL       = avl.NewTree() // chainID + " " + url -> id
	listerCount = avl.NewTree() // lister address -> int
	nextID      = 0
)

// Register lists a public endpoint and returns its id.
func Register(cur realm, chainID, kind, url, label string) int {
	lister := cur.Previous().Address()
	chainID = strings.TrimSpace(chainID)
	kind = strings.ToLower(strings.TrimSpace(kind))
	url = strings.TrimSpace(url)
	label = strings.TrimSpace(label)

	if err := checkChainID(chainID); err != "" {
		panic(err)
	}
	if !validKind(kind) {
		panic("kind must be one of: " + strings.Join(kinds, ", "))
	}
	if err := checkURL(kind, url); err != "" {
		panic(err)
	}
	if len(label) > MaxLabelLen || strings.ContainsAny(label, "\n\r") {
		panic(ufmt.Sprintf("label must be one line of at most %d bytes", MaxLabelLen))
	}
	key := chainID + " " + url
	if byURL.Has(key) {
		panic("endpoint already listed for this chain")
	}
	n := countOf(lister)
	if n >= MaxEndpointsPerLister {
		panic(ufmt.Sprintf("a lister can have at most %d endpoints", MaxEndpointsPerLister))
	}

	nextID++
	e := &Endpoint{
		ID:      nextID,
		ChainID: chainID,
		Kind:    kind,
		URL:     url,
		Label:   label,
		Lister:  lister,
		AddedAt: runtime.ChainHeight(),
		probes:  avl.NewTree(),
	}
	endpoints.Set(idKey(e.ID), e)
	byURL.Set(key, e.ID)
	listerCount.Set(lister.String(), n+1)
	return e.ID
}

// Remove deletes an endpoint. Only its lister can remove it.
func Remove(cur realm, id int) {
	e := mustGet(id)
	if cur.Previous().Address() != e.Lister {
		panic("only the lister can remove this endpoint")
	}
	endpoints.Remove(idKey(id))
	byURL.Remove(e.ChainID + " " + e.URL)
	n := countOf(e.Lister) - 1
	if n <= 0 {
		listerCount.Remove(e.Lister.String())
	} else {
		listerCount.Set(e.Lister.String(), n)
	}
}

// Probe records the caller's latest observation of one endpoint.
// height is the block height the endpoint reported (0 if it did not answer).
func Probe(cur realm, id int, height int64, latencyMs int64, ok bool) {
	prober := cur.Previous().Address()
	recordProbe(prober, mustGet(id), height, latencyMs, ok)
}

// ProbeBatch records several observations in one transaction. batch holds up
// to MaxBatchLines entries separated by ";" or newlines, each
// "id:height:latencyMs:ok" with ok = 1 or 0. Entries for endpoints that no
// longer exist are skipped; a malformed entry aborts the whole batch.
// It returns the number of observations recorded.
func ProbeBatch(cur realm, batch string) int {
	prober := cur.Previous().Address()
	batch = strings.ReplaceAll(batch, "\n", ";")
	var lines []string
	for _, l := range strings.Split(batch, ";") {
		if l = strings.TrimSpace(l); l != "" {
			lines = append(lines, l)
		}
	}
	if len(lines) > MaxBatchLines {
		panic(ufmt.Sprintf("at most %d entries per batch", MaxBatchLines))
	}
	recorded := 0
	for _, l := range lines {
		f := strings.Split(l, ":")
		if len(f) != 4 {
			panic("malformed entry: " + l)
		}
		id, err1 := strconv.Atoi(f[0])
		height, err2 := strconv.ParseInt(f[1], 10, 64)
		latency, err3 := strconv.ParseInt(f[2], 10, 64)
		if err1 != nil || err2 != nil || err3 != nil || (f[3] != "0" && f[3] != "1") {
			panic("malformed entry: " + l)
		}
		raw := endpoints.Get(idKey(id))
		if raw == nil {
			continue
		}
		recordProbe(prober, raw.(*Endpoint), height, latency, f[3] == "1")
		recorded++
	}
	return recorded
}

func recordProbe(prober address, e *Endpoint, height, latencyMs int64, ok bool) {
	if height < 0 {
		panic("height must not be negative")
	}
	if latencyMs < 0 || latencyMs > MaxLatencyMs {
		panic(ufmt.Sprintf("latency must be between 0 and %d ms", MaxLatencyMs))
	}
	if !ok {
		height = 0
	}
	key := prober.String()
	if !e.probes.Has(key) && e.probes.Size() >= MaxProbersPerEndpoint {
		if !evictStale(e) {
			panic("all prober slots of this endpoint hold fresh probes; try again later")
		}
	}
	e.probes.Set(key, score.Probe{
		Height:    height,
		LatencyMs: latencyMs,
		OK:        ok,
		At:        runtime.ChainHeight(),
	})
}

// evictStale drops the oldest observation, but only if it is already stale.
// A full endpoint thus keeps accepting new probers as old ones go quiet,
// while a burst of new addresses cannot push out probers that are active.
func evictStale(e *Endpoint) bool {
	now := runtime.ChainHeight()
	oldestKey, oldestAt := "", int64(-1)
	e.probes.Iterate("", "", func(k string, v any) bool {
		at := v.(score.Probe).At
		if oldestAt < 0 || at < oldestAt {
			oldestKey, oldestAt = k, at
		}
		return false
	})
	if oldestKey == "" || score.IsFresh(oldestAt, now, params) {
		return false
	}
	e.probes.Remove(oldestKey)
	return true
}

// ---- reading ----

// Snapshot is the computed state of one endpoint.
type Snapshot struct {
	Endpoint  *Endpoint
	Result    score.Result
	Reference int64
	LastProbe int64 // chain height of the newest probe, 0 if none
}

func probesOf(e *Endpoint) ([]score.Probe, int64) {
	var out []score.Probe
	var last int64
	e.probes.Iterate("", "", func(_ string, v any) bool {
		p := v.(score.Probe)
		out = append(out, p)
		if p.At > last {
			last = p.At
		}
		return false
	})
	return out, last
}

// references computes each chain's reference height at chain height now.
func references(now int64) map[string]int64 {
	heights := map[string][]int64{}
	endpoints.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Endpoint)
		probes, _ := probesOf(e)
		r := score.Evaluate(probes, now, 0, params)
		if r.Status == score.StatusLive || r.Status == score.StatusLagging {
			heights[e.ChainID] = append(heights[e.ChainID], r.Height)
		}
		return false
	})
	out := map[string]int64{}
	for chain, hs := range heights {
		out[chain] = score.Reference(hs)
	}
	return out
}

func snapshot(e *Endpoint, now int64, refs map[string]int64) Snapshot {
	probes, last := probesOf(e)
	ref := refs[e.ChainID]
	return Snapshot{Endpoint: e, Result: score.Evaluate(probes, now, ref, params), Reference: ref, LastProbe: last}
}

// GetSnapshot returns the computed state of one endpoint.
func GetSnapshot(id int) Snapshot {
	now := runtime.ChainHeight()
	return snapshot(mustGet(id), now, references(now))
}

// StatusOf returns a one-line status for an endpoint, handy for qeval.
func StatusOf(id int) string {
	s := GetSnapshot(id)
	r := s.Result
	return ufmt.Sprintf("%s height=%d lag=%d latency=%dms probes=%d/%d", r.Status.String(), r.Height, r.Lag, r.LatencyMs, r.OKCount, r.Fresh)
}

// LiveEndpoints returns the URLs of live endpoints of the given chain and
// kind, fastest first. Wallets and apps can call it to pick a working node.
func LiveEndpoints(chainID, kind string) []string {
	now := runtime.ChainHeight()
	refs := references(now)
	var live []Snapshot
	endpoints.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Endpoint)
		if e.ChainID != chainID || e.Kind != kind {
			return false
		}
		s := snapshot(e, now, refs)
		if s.Result.Status == score.StatusLive {
			live = append(live, s)
		}
		return false
	})
	for i := 1; i < len(live); i++ {
		for j := i; j > 0 && live[j].Result.LatencyMs < live[j-1].Result.LatencyMs; j-- {
			live[j], live[j-1] = live[j-1], live[j]
		}
	}
	out := make([]string, len(live))
	for i, s := range live {
		out[i] = s.Endpoint.URL
	}
	return out
}

// ProbeTargets lists every endpoint for probers, one per line:
// "<id> <kind> <chainID> <url>", in id order. Fields never contain spaces.
func ProbeTargets() string {
	var b strings.Builder
	endpoints.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Endpoint)
		b.WriteString(strconv.Itoa(e.ID) + " " + e.Kind + " " + e.ChainID + " " + e.URL + "\n")
		return false
	})
	return b.String()
}

// IsActiveValidatorOperator reports whether addr is the operator address of a
// valoper profile whose current signing address is in the validator set.
// A valoper profile alone proves nothing (registration is open to anyone);
// being in the active set does.
func IsActiveValidatorOperator(addr address) bool {
	out := valopers.Render(addr.String())
	// GetByAddr panics on unknown addresses and a cross-realm panic cannot be
	// recovered, so ask the realm's own Render first.
	if strings.HasPrefix(out, "unknown address") || strings.HasPrefix(out, "invalid address") {
		return false
	}
	v := valopers.GetByAddr(addr)
	return validators.IsValidator(v.SigningAddress)
}

// ---- helpers ----

func mustGet(id int) *Endpoint {
	raw := endpoints.Get(idKey(id))
	if raw == nil {
		panic("unknown endpoint id " + strconv.Itoa(id))
	}
	return raw.(*Endpoint)
}

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}

func countOf(a address) int {
	raw := listerCount.Get(a.String())
	if raw == nil {
		return 0
	}
	return raw.(int)
}

func validKind(k string) bool {
	for _, x := range kinds {
		if x == k {
			return true
		}
	}
	return false
}

func checkChainID(c string) string {
	if c == "" || len(c) > MaxChainIDLen {
		return ufmt.Sprintf("chain id must be 1 to %d characters", MaxChainIDLen)
	}
	for _, r := range c {
		if !((r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '.' || r == '_') {
			return "chain id may contain only a-z, 0-9, '-', '.', '_'"
		}
	}
	return ""
}

func checkURL(kind, u string) string {
	if len(u) > MaxURLLen {
		return ufmt.Sprintf("url must be at most %d bytes", MaxURLLen)
	}
	scheme := "https://"
	if kind == "ws" {
		scheme = "wss://"
	}
	if !strings.HasPrefix(u, scheme) || len(u) <= len(scheme) {
		return "url for kind " + kind + " must start with " + scheme
	}
	// Characters that could break a markdown table or link are refused, so the
	// URL can be rendered as-is.
	if strings.ContainsAny(u, " \t\n\r|()[]<>\"'`\\") {
		return "url contains characters that are not allowed"
	}
	return ""
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

