// Package payroll — money streams on Gno.land (Gate A).
// Employer locks GNOT once; it accrues linearly per block; worker withdraws
// vested-anytime; employer cancels to reclaim unvested. Vested math comes from
// the importable pure package p/<ns>/vesting/v1 (composability proof).
package payroll

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g18d9s059hu6cutl97wwxw64936km8em6ue29ruw/vesting/v1"
)

type Stream struct {
	ID           int
	Employer     address
	Worker       address
	RatePerBlock int64
	Total        int64
	Start        int64
	End          int64
	Withdrawn    int64
	Closed       bool
}

var streams []*Stream
var nextID int

// Start opens a stream: -send ugnot = rate*blocks locked from employer.
// Returns stream id.
func Start(cur realm, worker address, ratePerBlock int64, blocks int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	if ratePerBlock <= 0 || blocks <= 0 {
		return "error: bad rate/blocks"
	}
	total := ratePerBlock * blocks
	if total > 1_000_000_000_000 {
		return "error: stream too large"
	}
	sent := unsafe.OriginSend()
	amt := int64(sent.AmountOf("ugnot"))
	if amt < total {
		return "error: need -send >= " + strconv.FormatInt(total, 10)
	}
	employer := cur.Previous().Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	if amt > total {
		bk.SendCoins(pkg, employer, chain.Coins{{"ugnot", amt - total}})
	}
	start := runtime.ChainHeight()
	nextID++
	s := &Stream{
		ID: nextID, Employer: employer, Worker: worker,
		RatePerBlock: ratePerBlock, Total: total,
		Start: start, End: start + blocks,
	}
	streams = append(streams, s)
	return "stream:" + strconv.Itoa(nextID)
}

// VestedSoFar is a view: vested minus withdrawn (no state change).
func VestedSoFar(id int) string {
	s := get(id)
	if s == nil {
		return "not found"
	}
	v := vesting.Vested(s.RatePerBlock, s.Start, s.End, runtime.ChainHeight())
	if v > s.Total {
		v = s.Total
	}
	if s.Closed && v > s.Withdrawn {
		// after cancel, vested-unwithdrawn stays claimable by worker
	}
	return "vested:" + strconv.FormatInt(v, 10) + " withdrawn:" + strconv.FormatInt(s.Withdrawn, 10) + " claimable:" + strconv.FormatInt(v-s.Withdrawn, 10)
}

// Withdraw lets the worker take vested-but-unwithdrawn ugnot.
func Withdraw(cur realm, id int) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	s := get(id)
	if s == nil {
		return "error: not found"
	}
	caller := cur.Previous().Address()
	if caller != s.Worker {
		return "error: only worker"
	}
	v := vesting.Vested(s.RatePerBlock, s.Start, s.End, runtime.ChainHeight())
	if v > s.Total {
		v = s.Total
	}
	claimable := v - s.Withdrawn
	if claimable <= 0 {
		return "error: nothing claimable"
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	bk.SendCoins(pkg, s.Worker, chain.Coins{{"ugnot", claimable}})
	s.Withdrawn += claimable
	return "paid:" + strconv.FormatInt(claimable, 10)
}

// Cancel closes the stream: worker keeps claim to vested-unwithdrawn,
// employer is refunded the unvested remainder.
func Cancel(cur realm, id int) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	s := get(id)
	if s == nil {
		return "error: not found"
	}
	if s.Closed {
		return "error: already closed"
	}
	caller := cur.Previous().Address()
	if caller != s.Employer {
		return "error: only employer"
	}
	v := vesting.Vested(s.RatePerBlock, s.Start, s.End, runtime.ChainHeight())
	if v > s.Total {
		v = s.Total
	}
	unvested := s.Total - v
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	if unvested > 0 {
		bk.SendCoins(pkg, s.Employer, chain.Coins{{"ugnot", unvested}})
	}
	s.Closed = true
	return "cancelled:worker-claimable-" + strconv.FormatInt(v-s.Withdrawn, 10) + ":employer-refunded-" + strconv.FormatInt(unvested, 10)
}

func get(id int) *Stream {
	for _, s := range streams {
		if s.ID == id {
			return s
		}
	}
	return nil
}

func Count() int { return len(streams) }

func Render(path string) string {
	out := "# Payroll\n\n"
	out += "**Money that streams by block.** Employer locks GNOT once (`Start`), the worker's balance accrues linearly every block (`Withdraw` anytime), and `Cancel` returns the unvested remainder to the employer.\n\n"
	out += "Vested math is an importable pure package: `gno.land/p/g18d9s059hu6cutl97wwxw64936km8em6ue29ruw/vesting/v1`.\n\n"
	if path != "" {
		if n, err := strconv.Atoi(path); err == nil {
			s := get(n)
			if s == nil {
				return out + "No stream #" + path + "\n"
			}
			h := runtime.ChainHeight()
			v := vesting.Vested(s.RatePerBlock, s.Start, s.End, h)
			if v > s.Total {
				v = s.Total
			}
			out += "## Stream #" + strconv.Itoa(s.ID) + "\n\n"
			out += "- **employer:** `" + s.Employer.String() + "`\n"
			out += "- **worker:** `" + s.Worker.String() + "`\n"
			out += "- **rate:** " + strconv.FormatInt(s.RatePerBlock, 10) + " ugnot/block\n"
			out += "- **total:** " + strconv.FormatInt(s.Total, 10) + " ugnot\n"
			out += "- **window:** " + strconv.FormatInt(s.Start, 10) + " → " + strconv.FormatInt(s.End, 10) + " (now " + strconv.FormatInt(h, 10) + ")\n"
			out += "- **vested:** " + strconv.FormatInt(v, 10) + " / " + strconv.FormatInt(s.Total, 10) + " ugnot\n"
			out += "- **withdrawn:** " + strconv.FormatInt(s.Withdrawn, 10) + "\n"
			out += "- **claimable now:** " + strconv.FormatInt(v-s.Withdrawn, 10) + "\n"
			if s.Closed {
				out += "- **status:** closed\n"
			} else {
				out += "- **status:** active\n"
			}
			return out
		}
	}
	out += "## Streams (" + strconv.Itoa(len(streams)) + ")\n\n"
	if len(streams) == 0 {
		out += "_None yet._\n"
		return out
	}
	h := runtime.ChainHeight()
	for _, s := range streams {
		v := vesting.Vested(s.RatePerBlock, s.Start, s.End, h)
		if v > s.Total {
			v = s.Total
		}
		status := "active"
		if s.Closed {
			status = "closed"
		}
		out += "- #" + strconv.Itoa(s.ID) + " `" + s.Worker.String() + "` " + strconv.FormatInt(v, 10) + "/" + strconv.FormatInt(s.Total, 10) + " ugnot (" + status + ")\n"
	}
	return out
}
