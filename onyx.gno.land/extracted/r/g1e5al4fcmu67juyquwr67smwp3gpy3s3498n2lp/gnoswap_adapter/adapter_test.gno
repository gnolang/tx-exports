package gnoswap_adapter

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
)

func TestAdapterMetadataAndRouteFormatting(cur realm, t *testing.T) {
	// Ensure NewVenue satisfies the stateless venue.Venue interface.
	var v venue.Venue = NewVenue()
	if v == nil {
		t.Fatal("expected non-nil Venue")
	}

	if GetAdapterAddress() == address("") {
		t.Fatal("expected initialized adapter address")
	}
	if GetRouterAddress() == address("") {
		t.Fatal("expected initialized router address")
	}

	if fee := GetPairFee(WugnotTokenKey, GnsTokenKey); fee != DefaultPoolFee {
		t.Fatalf("expected default fee %d, got %d", DefaultPoolFee, fee)
	}
	if feeRev := GetPairFee(GnsTokenKey, WugnotTokenKey); feeRev != DefaultPoolFee {
		t.Fatalf("expected symmetric default fee %d, got %d", DefaultPoolFee, feeRev)
	}

	route := BuildSingleHopRoute(WugnotTokenKey, GnsTokenKey, 3000)
	expected := "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"
	if route != expected {
		t.Fatalf("expected route %q, got %q", expected, route)
	}

	// Non-admin SetPairFee must abort
	attacker := testutils.TestAddress("attacker")
	testing.SetRealm(testing.NewUserRealm(attacker))
	r := revive(func() {
		SetPairFee(cross(cur), WugnotTokenKey, GnsTokenKey, 500)
	})
	if r == nil {
		t.Fatal("expected non-admin SetPairFee to abort")
	}

	// Quote rejects invalid input amounts cleanly without hitting router
	if _, err := v.Quote(WugnotTokenKey, GnsTokenKey, 0); err == nil {
		t.Fatal("expected error for zero amountIn")
	}
	if _, err := v.Quote(WugnotTokenKey, WugnotTokenKey, 100); err == nil {
		t.Fatal("expected error for identical tokenIn/tokenOut")
	}

	rendered := Render("")
	if !strings.Contains(rendered, "Anthesis GnoSwap Adapter") || !strings.Contains(rendered, RouterPkgPath) {
		t.Fatalf("unexpected Render output: %s", rendered)
	}
}
