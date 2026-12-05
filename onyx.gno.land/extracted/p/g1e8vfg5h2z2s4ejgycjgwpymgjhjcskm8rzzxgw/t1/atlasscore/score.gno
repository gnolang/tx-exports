// Package atlasscore turns raw probe reports about a public endpoint into a
// health verdict. It is pure: no storage, no realm calls, so every rule is
// covered by unit tests and can be reused by any registry or client.
//
// A probe is one prober's latest observation of one endpoint: the block height
// the endpoint reported, the round-trip latency, whether the request succeeded,
// and the chain height at which the probe was recorded on-chain.
package atlasscore

// Probe is a single prober's latest observation of an endpoint.
type Probe struct {
	Height    int64 // latest block height reported by the endpoint (0 if unknown)
	LatencyMs int64 // round-trip time measured by the prober
	OK        bool  // the endpoint answered a status request correctly
	At        int64 // chain height at which the probe was recorded
}

// Status is the health verdict for an endpoint.
type Status int

const (
	StatusUnknown Status = iota // no probe has ever been recorded
	StatusStale                 // probes exist, but none is recent enough to trust
	StatusDown                  // most recent probes report a failure
	StatusLagging               // answering, but behind the chain's reference height
	StatusLive                  // answering and close to the reference height
)

func (s Status) String() string {
	switch s {
	case StatusLive:
		return "live"
	case StatusLagging:
		return "lagging"
	case StatusDown:
		return "down"
	case StatusStale:
		return "stale"
	}
	return "unknown"
}

// Params tune the verdict. Ages are measured in chain blocks so the result is
// deterministic for every node that replays the chain.
type Params struct {
	MaxLag int64 // blocks behind the reference height still counted as live
	MaxAge int64 // a probe older than this many chain blocks is ignored
}

// DefaultParams suits Gno chains with block times of a few seconds. On onyx-1
// (about 3.7 s per block, measured 05.12.2026) a probe counts for roughly
// 37 minutes, and a node may trail the reference by about 75 seconds.
func DefaultParams() Params {
	return Params{MaxLag: 20, MaxAge: 600}
}

// Result is the verdict plus the numbers it is based on.
type Result struct {
	Status    Status
	Height    int64 // median height reported by fresh successful probes
	Lag       int64 // reference height minus Height, never negative
	LatencyMs int64 // median latency of fresh successful probes
	Fresh     int   // probes recent enough to count
	OKCount   int   // fresh probes that succeeded
}

// Median returns the median of xs (the lower middle value for even lengths),
// or 0 for an empty slice. The input is not modified.
func Median(xs []int64) int64 {
	if len(xs) == 0 {
		return 0
	}
	c := make([]int64, len(xs))
	copy(c, xs)
	// Insertion sort: inputs are small (a handful of probers or endpoints).
	for i := 1; i < len(c); i++ {
		for j := i; j > 0 && c[j] < c[j-1]; j-- {
			c[j], c[j-1] = c[j-1], c[j]
		}
	}
	return c[(len(c)-1)/2]
}

// IsFresh reports whether a probe recorded at height at still counts at
// chain height now.
func IsFresh(at, now int64, p Params) bool {
	return at <= now && now-at <= p.MaxAge
}

// Evaluate computes the verdict for one endpoint.
//
//   - no probes at all             -> unknown
//   - no fresh probes              -> stale
//   - fewer than half fresh OK     -> down
//   - lag above MaxLag             -> lagging
//   - otherwise                    -> live
//
// reference is the chain's reference height (see Reference); pass 0 when it is
// not known. Lag is not judged when either height is unknown (0).
func Evaluate(probes []Probe, now, reference int64, p Params) Result {
	var r Result
	if len(probes) == 0 {
		r.Status = StatusUnknown
		return r
	}
	var heights, latencies []int64
	for _, pr := range probes {
		if !IsFresh(pr.At, now, p) {
			continue
		}
		r.Fresh++
		if pr.OK {
			r.OKCount++
			heights = append(heights, pr.Height)
			latencies = append(latencies, pr.LatencyMs)
		}
	}
	if r.Fresh == 0 {
		r.Status = StatusStale
		return r
	}
	if r.OKCount*2 < r.Fresh {
		r.Status = StatusDown
		return r
	}
	r.Height = Median(heights)
	r.LatencyMs = Median(latencies)
	// Lag is judged only when both heights are known: some endpoint kinds
	// (gnoweb, indexers) may answer without reporting a block height.
	if r.Height > 0 && reference > r.Height {
		r.Lag = reference - r.Height
	}
	if r.Lag > p.MaxLag {
		r.Status = StatusLagging
	} else {
		r.Status = StatusLive
	}
	return r
}

// Reference returns the reference height for a chain: the median of the
// heights of its endpoints that currently answer. Using the median means a
// single endpoint (or prober) reporting an absurd height cannot drag the
// reference: it would have to be backed by the majority of endpoints.
func Reference(endpointHeights []int64) int64 {
	var hs []int64
	for _, h := range endpointHeights {
		if h > 0 {
			hs = append(hs, h)
		}
	}
	return Median(hs)
}
