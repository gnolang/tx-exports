package router

import (
	"chain"
	"strconv"
)

// Accounting snapshots are bounded state deltas for an external event reader.
// They never iterate providers or retain a transaction history in realm state.
// A sale may jump many scales; its old scale must be emitted explicitly so a
// reader can retain that final index even after a large rescale.
func vaultIndexJSON(side *vaultSide, scale uint64) string {
	return liveObject(liveText("scale", strconv.FormatUint(scale, 10)),
		liveText("sum", side.sumAt(scale).String()), liveText("time", indexAt(side.times, scale).String()))
}

func vaultSideSnapshotJSON(side *vaultSide, changedScale uint64, award sideAward) string {
	indices := []string{vaultIndexJSON(side, side.scale)}
	if changedScale != side.scale && side.deposits != 0 {
		indices = append(indices, vaultIndexJSON(side, changedScale))
	}
	return liveObject(liveText("total", side.total.String()), liveText("product", side.product.String()),
		liveText("scale", strconv.FormatUint(side.scale, 10)), liveText("collateral", side.collateral.String()),
		liveText("deposits", strconv.Itoa(side.deposits)), liveText("unowned", side.unowned.String()),
		liveText("ownedTime", side.ownedTime.String()), liveBool("awarded", side.awarded),
		liveText("pot", side.pot.String()), liveText("credited", side.credited.String()),
		liveText("released", side.released.String()), liveText("participants", strconv.Itoa(side.participants)),
		liveBool("resetIndices", side.deposits == 0), "\"indices\":"+liveArray(indices),
		"\"award\":"+liveObject(liveText("pot", award.pot.String()),
			liveText("exposure", award.exposure.String()), liveText("dt", strconv.FormatInt(award.dt, 10))))
}

func emitVaultSnapshotAt(marketId string, changedYesScale, changedNoScale uint64) {
	v := getVault(marketId)
	c := &v.budgetClock
	yesAward, noAward := awards(marketId, v)
	poolId, _ := poolFor(marketId)
	budget := liveObject(liveText("amount", v.Budget.String()), liveText("start", strconv.FormatInt(c.start, 10)),
		liveText("last", strconv.FormatInt(c.last, 10)), liveBool("priced", c.priced),
		liveText("baseline", c.baseline.String()), liveBool("frozen", c.frozen),
		liveText("priceBps", strconv.FormatInt(c.priceBps, 10)), liveText("allocated", c.allocated.String()))
	fields := []string{"version", "1", "marketId", marketId,
		"poolId", poolId, "budget", budget,
		"yes", vaultSideSnapshotJSON(v.yes, changedYesScale, yesAward),
		"no", vaultSideSnapshotJSON(v.no, changedNoScale, noAward)}
	// Fee identifiers have no pre-existing length limit. Identity is the pool
	// hash; optional metadata must not make a valid legacy pool uncallable.
	if feeId := FeeIdOf(marketId); len(feeId) <= 4096 {
		fields = append(fields, "feeId", feeId)
	} else {
		fields = append(fields, "feeIdOmitted", "true")
	}
	chain.Emit("VaultAccountingSnapshot", fields...)
}

func emitVaultSnapshot(marketId string) {
	v := getVault(marketId)
	emitVaultSnapshotAt(marketId, v.yes.scale, v.no.scale)
}

func vaultStakeSnapshotJSON(st *sideStake) string {
	rewards := "null"
	if st.pendingRewards != nil {
		rewards = liveString(st.pendingRewards.String())
	}
	return liveObject(liveText("amount", st.amount.String()), liveText("product", st.product.String()),
		liveText("sum", st.sum.String()), liveText("time", st.time.String()),
		liveText("scale", strconv.FormatUint(st.scale, 10)), liveText("pending", st.pending.String()),
		"\"pendingRewards\":"+rewards, liveText("claimed", st.claimed.String()),
		liveText("score", st.score.String()), liveBool("realized", st.realized))
}

func emitVaultPositionSnapshot(marketId string, owner address) {
	p := getPositionIfAny(marketId, owner)
	yes, no := "null", "null"
	lastDeposit, cooldown := int64(0), int64(0)
	if p != nil {
		yes, no = vaultStakeSnapshotJSON(p.yes), vaultStakeSnapshotJSON(p.no)
		lastDeposit, cooldown = p.LastDeposit, p.Cooldown
	}
	chain.Emit("VaultPositionSnapshot", "version", "1", "marketId", marketId,
		"owner", owner.String(), "exists", boolString(p != nil),
		"lastDeposit", strconv.FormatInt(lastDeposit, 10), "cooldown", strconv.FormatInt(cooldown, 10),
		"yes", yes, "no", no)
}
