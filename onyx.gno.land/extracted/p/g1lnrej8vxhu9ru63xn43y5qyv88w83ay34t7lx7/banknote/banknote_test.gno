package banknote

import (
	"math"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestIsValidSymbolBoundaries(t *testing.T) {
	valid := []string{"ale", "grant26", "freigeld", "abcdefghijklmnop", "a00"}
	for _, sym := range valid {
		uassert.True(t, IsValidSymbol(sym), "expected valid symbol: "+sym)
	}

	invalid := []string{
		"",
		"a",
		"ab",                // too short (2)
		"abcdefghijklmnopq", // too long (17)
		"1abc",              // starts with digit
		"Abc",               // uppercase
		"abc_def",           // underscore
		"abc-def",           // hyphen
		"abc/def",           // slash
		"abc:def",           // colon
	}
	for _, sym := range invalid {
		uassert.False(t, IsValidSymbol(sym), "expected invalid symbol: "+sym)
	}
}

func TestSpecValidationAndOverflowGuards(t *testing.T) {
	// Valid expiring spec.
	exp := Spec{
		Symbol:         "grant",
		Title:          "Builder Stipend",
		Mode:           ModeExpiring,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   1100,
		MaxSupply:      10000,
	}
	urequire.NoError(t, exp.Validate())

	// Overflow: MaxSupply * BackingPerUnit > MaxInt64/2.
	ov := exp
	ov.BackingPerUnit = 1_000_000_000
	ov.MaxSupply = math.MaxInt64 / 100
	uassert.Error(t, ov.Validate())

	// Expiring without expiry height rejected.
	noExp := exp
	noExp.ExpiryHeight = 0
	uassert.Error(t, noExp.Validate())

	// ExpiryHeight <= StartHeight rejected.
	badExp := exp
	badExp.ExpiryHeight = 100
	uassert.Error(t, badExp.Validate())

	// Demurrage floor out of bounds rejected.
	dem := Spec{
		Symbol:         "freigeld",
		Title:          "Commons Freigeld",
		Mode:           ModeDemurrage,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   1100,
		FloorBps:       10000, // must be < 10000
		MaxSupply:      10000,
	}
	uassert.Error(t, dem.Validate())
	dem.FloorBps = 6000
	urequire.NoError(t, dem.Validate())

	// CoFunded without MerchantOnly must fail (self-arbitrage defense).
	cof := Spec{
		Symbol:         "brew",
		Title:          "Tavern Match Note",
		Mode:           ModeCoFunded,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   0,
		MatchBps:       5000,
		MerchantOnly:   false,
		MaxSupply:      10000,
	}
	uassert.Error(t, cof.Validate())
	cof.MerchantOnly = true
	urequire.NoError(t, cof.Validate())

	// CoFunded with tiny BackingPerUnit where sponsor match truncates to 0.
	tinyCof := cof
	tinyCof.BackingPerUnit = 1
	tinyCof.MatchBps = 5000
	uassert.Error(t, tinyCof.Validate())

	// Control character in title rejected.
	ctrl := exp
	ctrl.Title = "Bad\nTitle"
	uassert.Error(t, ctrl.Validate())
}

func TestQuoteExpiringBoundaries(t *testing.T) {
	spec := Spec{
		Symbol:         "grant",
		Title:          "Grant Note",
		Mode:           ModeExpiring,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   500,
		MaxSupply:      1000,
	}

	// Expiry - 1: full payout.
	q, err := Quote(spec, 7, 499)
	urequire.NoError(t, err)
	uassert.False(t, q.Expired)
	uassert.Equal(t, int64(7000), q.GrossBacking)
	uassert.Equal(t, int64(7000), q.HolderPayout)
	uassert.Equal(t, int64(0), q.CommonsShare)
	uassert.Equal(t, int64(10000), q.RateBps)

	// Exact Expiry: expired, zero holder payout.
	q, err = Quote(spec, 7, 500)
	urequire.NoError(t, err)
	uassert.True(t, q.Expired)
	uassert.Equal(t, int64(0), q.HolderPayout)
	uassert.Equal(t, int64(0), q.RateBps)

	// Expiry + 1: expired.
	q, err = Quote(spec, 7, 501)
	urequire.NoError(t, err)
	uassert.True(t, q.Expired)
}

func TestQuoteDemurrageZeroDustInvariant(t *testing.T) {
	// Sweep 120 prime/odd combinations of units, backing, floor, duration, and heights
	// to prove HolderPayout + CommonsShare == GrossBacking with zero rounding dust.
	backings := []int64{1, 3, 7, 13, 997, 1000, 1000003}
	floors := []int64{0, 3333, 5000, 6000, 8750, 9999}
	unitsList := []int64{1, 2, 7, 19, 101}

	checked := 0
	for _, backing := range backings {
		for _, floor := range floors {
			spec := Spec{
				Symbol:         "freigeld",
				Title:          "Freigeld Test",
				Mode:           ModeDemurrage,
				BackingPerUnit: backing,
				StartHeight:    1000,
				ExpiryHeight:   1000 + 7919, // prime duration
				FloorBps:       floor,
				MaxSupply:      1_000_000,
			}
			urequire.NoError(t, spec.Validate())
			heights := []int64{999, 1000, 1001, 2345, 4959, 8918}
			for _, h := range heights {
				for _, u := range unitsList {
					q, err := Quote(spec, u, h)
					urequire.NoError(t, err)
					urequire.False(t, q.Expired)
					urequire.Equal(t, q.GrossBacking, q.HolderPayout+q.CommonsShare)
					urequire.True(t, q.HolderPayout >= 0)
					urequire.True(t, q.CommonsShare >= 0)
					urequire.True(t, q.RateBps >= floor && q.RateBps <= BpsScale)
					checked++
				}
			}
		}
	}
	uassert.True(t, checked > 1000)
}

func TestQuoteDemurrageMidpointAndFloor(t *testing.T) {
	spec := Spec{
		Symbol:         "freigeld",
		Title:          "Freigeld",
		Mode:           ModeDemurrage,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   1100, // duration 1000
		FloorBps:       6000, // 60% floor -> 40% total decay
		MaxSupply:      10000,
	}

	// Halfway (height 600): rate should be 8000 bps (80%).
	q, err := Quote(spec, 10, 600)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(8000), q.RateBps)
	uassert.Equal(t, int64(8000), q.HolderPayout)
	uassert.Equal(t, int64(2000), q.CommonsShare)
	uassert.Equal(t, q.GrossBacking, q.HolderPayout+q.CommonsShare)

	// Just before expiry (height 1099): rate near floor.
	q, err = Quote(spec, 10, 1099)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(6004), q.RateBps)
	uassert.Equal(t, q.GrossBacking, q.HolderPayout+q.CommonsShare)
}

func TestCoFundSplitAndPaymentInversion(t *testing.T) {
	spec := Spec{
		Symbol:         "brew",
		Title:          "Tavern Brew",
		Mode:           ModeCoFunded,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   0,
		MatchBps:       5000,
		MerchantOnly:   true,
		MaxSupply:      5000,
	}
	userCost, sponsorCost, gross, err := CoFundSplit(spec, 5)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(2500), userCost)
	uassert.Equal(t, int64(2500), sponsorCost)
	uassert.Equal(t, int64(5000), gross)

	// Exact multiple accepted.
	units, match, gross2, err := CoFundUnitsForPayment(spec, 2500)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(5), units)
	uassert.Equal(t, int64(2500), match)
	uassert.Equal(t, int64(5000), gross2)

	// Non-multiple rejected (zero dust).
	_, _, _, err = CoFundUnitsForPayment(spec, 2501)
	uassert.Error(t, err)

	// Odd split (33.33% match on 1000 backing -> sponsor=333, user=667, sum=1000).
	odd := spec
	odd.MatchBps = 3333
	u1, s1, g1, err := CoFundSplit(odd, 1)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(333), s1)
	uassert.Equal(t, int64(667), u1)
	uassert.Equal(t, g1, u1+s1)

	units3, match3, gross3, err := CoFundUnitsForPayment(odd, 667*3)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(3), units3)
	uassert.Equal(t, int64(999), match3)
	uassert.Equal(t, int64(3000), gross3)
}

func TestReclaimSplitDemurrageAndDonations(t *testing.T) {
	dem := Spec{
		Symbol:         "freigeld",
		Title:          "Freigeld",
		Mode:           ModeDemurrage,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   1100,
		FloorBps:       6000, // 40% to commons, 60% to issuer on unredeemed supply
		MaxSupply:      1000,
	}
	// 10 unredeemed units (10,000 backing), 500 pending commons, plus 250 accidental donation = 10,750 vault.
	res, err := ReclaimSplit(dem, 10, 500, 0, 10750)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(10000), res.RemainingBacking)
	uassert.Equal(t, int64(4000), res.ExpiredCommonsShare)
	uassert.Equal(t, int64(4500), res.CommonsPayout)
	uassert.Equal(t, int64(6250), res.IssuerPayout)
	uassert.Equal(t, int64(250), res.ExcessDonation)
	uassert.Equal(t, int64(10750), res.CommonsPayout+res.IssuerPayout)
}

func TestSVGRenderingSizeAndXMLEscaping(t *testing.T) {
	spec := Spec{
		Symbol:         "freigeld",
		Title:          `Commons <script>"&"</script>`,
		Mode:           ModeDemurrage,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   5100,
		FloorBps:       6000,
		MaxSupply:      5000,
	}

	rawNote := BuildNoteSVG(spec, "/gno.land/r/g1test/mintmark:freigeld", 25000, 25, 1100)
	uassert.True(t, strings.HasPrefix(rawNote, "<svg "))
	uassert.True(t, strings.HasSuffix(rawNote, "</svg>"))
	uassert.False(t, strings.Contains(rawNote, "<script>"), "raw script tag must be XML-escaped")
	uassert.True(t, strings.Contains(rawNote, "&lt;script&gt;"))
	uassert.True(t, len(rawNote) < 6000, "note SVG should stay compact (<6KB)")

	mdImg := RenderNoteSVG(spec, "/gno.land/r/g1test/mintmark:freigeld", 25000, 25, 1100)
	uassert.True(t, strings.Contains(mdImg, "data:image/svg+xml;base64,"))

	rawCurve := BuildDecayCurveSVG(spec, 2600)
	uassert.True(t, strings.HasPrefix(rawCurve, "<svg "))
	uassert.True(t, strings.HasSuffix(rawCurve, "</svg>"))
	uassert.True(t, len(rawCurve) < 4000, "decay SVG should stay compact (<4KB)")

	rawSolv := BuildSolvencyBarSVG("freigeld", 26000, 20000, 5000, 0)
	uassert.True(t, strings.HasPrefix(rawSolv, "<svg "))
	uassert.True(t, strings.HasSuffix(rawSolv, "</svg>"))
	uassert.True(t, strings.Contains(rawSolv, "OVERCOLLATERALIZED"))
	uassert.True(t, len(rawSolv) < 4000, "solvency SVG should stay compact (<4KB)")
}

func TestLargeInt64MulDivNoOverflow(t *testing.T) {
	// Near MaxInt64/2 backing where naive a*b would overflow int64.
	spec := Spec{
		Symbol:         "whale",
		Title:          "Large Backing Series",
		Mode:           ModeDemurrage,
		BackingPerUnit: 1_000_000_000_000, // 1M GNOT/unit
		StartHeight:    1_000_000,
		ExpiryHeight:   11_000_000,
		FloorBps:       5000,
		MaxSupply:      1_000_000, // gross = 1e18 < MaxInt64/2 (~4.6e18)
	}
	urequire.NoError(t, spec.Validate())
	q, err := Quote(spec, 1_000_000, 6_000_000) // midpoint = 7500 bps
	urequire.NoError(t, err)
	uassert.Equal(t, int64(7500), q.RateBps)
	uassert.Equal(t, q.GrossBacking, q.HolderPayout+q.CommonsShare)
	uassert.Equal(t, int64(750_000_000_000_000_000), q.HolderPayout)
}

func TestQuoteRejectsZeroAndOverflowUnits(t *testing.T) {
	spec := Spec{
		Symbol:         "grant",
		Title:          "Grant",
		Mode:           ModeExpiring,
		BackingPerUnit: 1_000_000,
		StartHeight:    100,
		ExpiryHeight:   200,
		MaxSupply:      1000,
	}
	_, err := Quote(spec, 0, 150)
	uassert.Error(t, err)
	_, err = Quote(spec, -5, 150)
	uassert.Error(t, err)
	_, err = Quote(spec, math.MaxInt64/1000, 150)
	uassert.Error(t, err)
}

func TestFormatIntAndFormatBps(t *testing.T) {
	uassert.Equal(t, "0", FormatInt(0))
	uassert.Equal(t, "999", FormatInt(999))
	uassert.Equal(t, "1,000", FormatInt(1000))
	uassert.Equal(t, "1,234,567,890", FormatInt(1234567890))
	uassert.Equal(t, "-42,500", FormatInt(-42500))
	uassert.Equal(t, "100.0%", FormatBps(10000))
	uassert.Equal(t, "87.5%", FormatBps(8750))
	uassert.Equal(t, "60.0%", FormatBps(6000))
	uassert.Equal(t, "0.0%", FormatBps(0))
}

func TestModeStringAndLabel(t *testing.T) {
	uassert.Equal(t, "expiring", ModeExpiring.String())
	uassert.Equal(t, "demurrage", ModeDemurrage.String())
	uassert.Equal(t, "cofunded", ModeCoFunded.String())
	uassert.Equal(t, "unknown", Mode(99).String())
	uassert.Equal(t, "Expiring Grant", ModeExpiring.Label())
	uassert.Equal(t, "Gesell Demurrage", ModeDemurrage.Label())
	uassert.Equal(t, "Co-Funded Merchant", ModeCoFunded.Label())
}

func TestSVGAltTextBlocksMarkdownBreakout(t *testing.T) {
	spec := Spec{
		Symbol:         "safeone",
		Title:          `Test](https://evil.example/x) [a`,
		Mode:           ModeExpiring,
		BackingPerUnit: 1000,
		StartHeight:    100,
		ExpiryHeight:   500,
		MaxSupply:      100,
	}
	urequire.NoError(t, spec.Validate())
	mdImg := RenderNoteSVG(spec, "/gno.land/r/g1test/mintmark:safeone", 1000, 1, 150)
	uassert.True(t, strings.HasPrefix(mdImg, "![safeone banknote](data:image/svg+xml;base64,"))
	uassert.False(t, strings.Contains(mdImg, "https://evil.example/x"), "alt text must never leak markdown breakout URL")

	solvImg := RenderSolvencyBarSVG(`bad](https://evil.example/y)`, 1000, 1000, 0, 0)
	uassert.Equal(t, 1, strings.Count(solvImg, "]("))
	uassert.False(t, strings.Contains(solvImg, "](https://evil.example/y)"))
}
