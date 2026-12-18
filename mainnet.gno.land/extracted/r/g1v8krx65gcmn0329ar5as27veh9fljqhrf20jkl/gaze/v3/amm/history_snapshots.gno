package amm

import (
	"chain"
	"strconv"

	poolmath "gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
)

// PoolSnapshot records committed reserves and the accumulator inputs needed
// by history readers. In particular a reader can extend the probability
// through idle blocks to the close without asking an old-height qeval for
// unversioned realm objects. No history or provider list is stored here.
func poolSnapshotFields(p *poolmath.Pool) []string {
	liquid := !p.Reserve0.IsZero() && !p.Reserve1.IsZero()
	spot, probability := int64(0), "0"
	if liquid {
		spot, probability = p.YesBps(), p.YesProbability().String()
	}
	closeCumulative := "0"
	if p.Hook.Active && nowUnix() >= p.Hook.State.Close {
		closeCumulative = p.CumulativeAtClose().String()
	}
	fields := []string{"version", "1", "poolId", p.Id, "marketId", p.Hook.MarketId,
		"id0", p.Id0, "id1", p.Id1,
		"yesIsToken0", strconv.FormatBool(!p.Hook.Active || p.Hook.YesIsToken0),
		"active", strconv.FormatBool(p.Hook.Active), "liquid", strconv.FormatBool(liquid),
		"reserve0", p.Reserve0.String(), "reserve1", p.Reserve1.String(), "supply", p.Supply.String(),
		"spotYesBps", strconv.FormatInt(spot, 10), "yesProbability", probability,
		"probabilityScale", strconv.FormatInt(poolmath.ProbabilityScale, 10),
		"yesCumulative", p.YesCumulative.String(), "lastTime", strconv.FormatInt(p.BlockTimestampLast, 10),
		"cumulativeAtClose", closeCumulative, "close", strconv.FormatInt(p.Hook.State.Close, 10),
		"resolved", strconv.FormatBool(p.Hook.State.Resolved),
		"observedAt", strconv.FormatInt(nowUnix(), 10), "observedHeight", strconv.FormatInt(currentHeight(), 10)}
	if len(p.FeeId) <= 4096 {
		fields = append(fields, "feeId", p.FeeId)
	} else {
		fields = append(fields, "feeIdOmitted", "true")
	}
	return fields
}

func emitPoolSnapshot(p *poolmath.Pool) {
	chain.Emit("PoolSnapshot", poolSnapshotFields(p)...)
}
