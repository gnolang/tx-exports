package coldchain

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/groundtruth/v1"
)

var (
	operator = testutils.TestAddress("operator")
	witness1 = testutils.TestAddress("witness1")
	witness2 = testutils.TestAddress("witness2")
	witness3 = testutils.TestAddress("witness3")
	buyer    = testutils.TestAddress("buyer")
	seller   = testutils.TestAddress("seller")
	keeper   = testutils.TestAddress("keeper")
)

func TestColdChainL2Matrix(cur realm, t *testing.T) {
	gtAddr := chain.PackageAddress("gno.land/r/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/groundtruth/v1")
	ccAddr := chain.PackageAddress("gno.land/r/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/coldchain/v1")

	// Register sensor (minWitnesses=3) & 3 witnesses on Groundtruth.
	testing.SetRealm(testing.NewUserRealm(operator))
	groundtruth.RegisterSensor(cross(cur), "insulin-box-9", "temp_c", "mC", 0, 3)

	stake := chain.NewCoins(chain.NewCoin("ugnot", groundtruth.MinWitnessStakeUgnot))
	testing.IssueCoins(gtAddr, chain.NewCoins(chain.NewCoin("ugnot", groundtruth.MinWitnessStakeUgnot*3)))

	testing.SetOriginSend(stake)
	groundtruth.RegisterWitness(cross(cur), "insulin-box-9", witness1)
	testing.SetOriginSend(stake)
	groundtruth.RegisterWitness(cross(cur), "insulin-box-9", witness2)
	testing.SetOriginSend(stake)
	groundtruth.RegisterWitness(cross(cur), "insulin-box-9", witness3)

	// Advance mock height by testing at h-1..h (assuming h >= 2; fallback if h==1).
	h := runtime.ChainHeight()
	startH := h - 1
	endH := h
	if startH <= 0 {
		startH = 1
		endH = 2
	}

	// L2 #1, #2, #3: invalid OpenShipment parameters abort.
	escrow := chain.NewCoins(chain.NewCoin("ugnot", 5_000_000))
	testing.IssueCoins(ccAddr, chain.NewCoins(chain.NewCoin("ugnot", 25_000_000)))
	testing.SetRealm(testing.NewUserRealm(buyer))

	testing.SetOriginSend(escrow)
	uassert.AbortsWithMessage(t, cur, "invalid height window", func() {
		OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 0, startH, startH)
	})
	testing.SetOriginSend(escrow)
	uassert.AbortsWithMessage(t, cur, "invalid shipment parameters", func() {
		OpenShipment(cross(cur), "insulin-box-9", seller, 9000, 8000, 0, startH, endH)
	})
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "shipment requires positive ugnot escrow", func() {
		OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 0, startH, endH)
	})

	// L2 #4 / F3: unknown shipment Settle aborts.
	uassert.AbortsWithMessage(t, cur, "unknown shipment", func() {
		Settle(cross(cur), 999)
	})

	// F1: early Settle before endHeight aborts.
	testing.SetOriginSend(escrow)
	idEarly := OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 0, h, h+10)
	uassert.AbortsWithMessage(t, cur, "shipment window not yet closed", func() {
		Settle(cross(cur), idEarly)
	})

	// L2 #10: window with no feed data -> fail-closed REFUNDED_BUYER.
	testing.SetOriginSend(escrow)
	idNoData := OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 0, startH, endH)
	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.Equal(t, "REFUNDED_BUYER", Settle(cross(cur), idNoData))

	// L2 #6: Settle twice aborts.
	uassert.AbortsWithMessage(t, cur, "shipment already settled", func() {
		Settle(cross(cur), idNoData)
	})

	// Submit 1 compliant block (startH) and 1 spoiled block (endH) across 3 witnesses.
	for _, w := range []address{witness1, witness2, witness3} {
		testing.SetRealm(testing.NewUserRealm(w))
		groundtruth.SubmitReading(cross(cur), "insulin-box-9", 4200, startH, 1)
		groundtruth.SubmitReading(cross(cur), "insulin-box-9", 9500, endH, 2)
	}

	// L2 #8 vs #9: excursions == MaxExcursions (1 == 1) -> PAID_SELLER;
	// excursions == MaxExcursions + 1 (1 > 0) -> REFUNDED_BUYER.
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(escrow)
	idBoundaryOk := OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 1, startH, endH)

	testing.SetOriginSend(escrow)
	idSpoiled := OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 0, startH, endH)

	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.Equal(t, "PAID_SELLER", Settle(cross(cur), idBoundaryOk))
	uassert.Equal(t, "REFUNDED_BUYER", Settle(cross(cur), idSpoiled))

	rendered := Render("")
	uassert.True(t, strings.Contains(rendered, "REFUNDED_BUYER"))
	uassert.True(t, strings.Contains(rendered, "PAID_SELLER"))

	// Cross-realm fail-closed check: unresolved conflict refunds buyer
	// without locking escrow, and conflict remains slashable afterward.
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(escrow)
	idConflict := OpenShipment(cross(cur), "insulin-box-9", seller, 2000, 8000, 1, startH, endH)

	testing.SetRealm(testing.NewUserRealm(witness3))
	groundtruth.SubmitReading(cross(cur), "insulin-box-9", 18900, endH, 99)

	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.Equal(t, "REFUNDED_BUYER", Settle(cross(cur), idConflict))

	slashRes := groundtruth.DisputeEquivocation(cross(cur), "insulin-box-9", witness3, endH)
	uassert.Equal(t, "SLASHED: equivocation proven", slashRes)

	// Metric/unit validation: non-temp_c/mC sensor rejected by OpenShipment.
	testing.SetRealm(testing.NewUserRealm(operator))
	groundtruth.RegisterSensor(cross(cur), "humidity-1", "humidity", "pct", 0, 1)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(escrow)
	uassert.AbortsWithMessage(t, cur, "sensor metric/unit must be temp_c/mC", func() {
		OpenShipment(cross(cur), "humidity-1", seller, 10, 60, 0, startH, endH)
	})
}
