package pulse

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	owner    = testutils.TestAddress("owner")
	heir1    = testutils.TestAddress("heir1")
	heir2    = testutils.TestAddress("heir2")
	heir3    = testutils.TestAddress("heir3")
	guardian = testutils.TestAddress("guardian")
	keeper   = testutils.TestAddress("keeper")
	stranger = testutils.TestAddress("stranger")
)

func TestValidateCanonicalAddress(t *testing.T) {
	uassert.NoError(t, ValidateCanonicalAddress(owner))
	uassert.Error(t, ValidateCanonicalAddress(""))
	uassert.Error(t, ValidateCanonicalAddress("not-an-address"))
	uassert.Error(t, ValidateCanonicalAddress(address(strings.ToUpper(owner.String()))))
}

func TestParseHeirsSpecValidAndInvalid(t *testing.T) {
	spec := heir1.String() + ":6000, " + heir2.String() + ":4000"
	heirs, err := ParseHeirsSpec(spec)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(heirs))
	uassert.Equal(t, int64(6000), heirs[0].Bps)
	uassert.Equal(t, int64(4000), heirs[1].Bps)

	// Must sum to 10000
	_, err = ParseHeirsSpec(heir1.String() + ":5000," + heir2.String() + ":4999")
	uassert.Error(t, err)

	// Reject duplicates
	_, err = ParseHeirsSpec(heir1.String() + ":5000," + heir1.String() + ":5000")
	uassert.Error(t, err)

	// Reject zero bps
	_, err = ParseHeirsSpec(heir1.String() + ":10000," + heir2.String() + ":0")
	uassert.Error(t, err)

	// Reject empty
	_, err = ParseHeirsSpec("")
	uassert.Error(t, err)
}

func TestSwitchValidationGuards(t *testing.T) {
	validHeirs := []Heir{{Addr: heir1, Bps: 10000}}

	// Owner cannot be own heir
	_, err := NewSwitch(owner, "", []Heir{{Addr: owner, Bps: 10000}}, 3600, 600, 100, 1000)
	uassert.Error(t, err)

	// Guardian cannot be owner
	_, err = NewSwitch(owner, owner, validHeirs, 3600, 600, 100, 1000)
	uassert.Error(t, err)

	// Heartbeat too short
	_, err = NewSwitch(owner, "", validHeirs, 10, 600, 100, 1000)
	uassert.Error(t, err)

	// Grace too short
	_, err = NewSwitch(owner, "", validHeirs, 3600, 10, 100, 1000)
	uassert.Error(t, err)

	// Keeper bounty too high (>500 bps)
	_, err = NewSwitch(owner, "", validHeirs, 3600, 600, 501, 1000)
	uassert.Error(t, err)
}

func TestSwitchFullLifecycleAndVeto(t *testing.T) {
	heirs := []Heir{
		{Addr: heir1, Bps: 6000},
		{Addr: heir2, Bps: 4000},
	}
	sw, err := NewSwitch(owner, guardian, heirs, 1000, 500, 100, 10_000)
	uassert.NoError(t, err)
	uassert.Equal(t, "ACTIVE", sw.StatusAt(10_000).String())
	uassert.Equal(t, int64(1000), sw.RemainingSec(10_000))
	uassert.Equal(t, 50, sw.ProgressPct(10_500))

	// Cannot trigger grace while active
	uassert.Error(t, sw.TriggerGrace(keeper, 10_999))

	// Becomes SILENT at 11_000
	uassert.Equal(t, "SILENT", sw.StatusAt(11_000).String())

	// Keeper triggers grace at 11_050
	uassert.NoError(t, sw.TriggerGrace(keeper, 11_050))
	uassert.Equal(t, "GRACE", sw.StatusAt(11_050).String())
	uassert.Equal(t, int64(11_550), sw.GraceDeadline())

	// Owner vetoes grace with a single CheckIn!
	aborted, err := sw.CheckIn(owner, 11_400)
	uassert.NoError(t, err)
	uassert.True(t, aborted)
	uassert.Equal(t, "ACTIVE", sw.StatusAt(11_400).String())
	uassert.Equal(t, int64(12_400), sw.HeartbeatDeadline())

	// Stranger cannot check in
	_, err = sw.CheckIn(stranger, 11_500)
	uassert.Error(t, err)
}

func TestSwitchGuardianExtensionAndExecution(t *testing.T) {
	heirs := []Heir{
		{Addr: heir1, Bps: 3333},
		{Addr: heir2, Bps: 3333},
		{Addr: heir3, Bps: 3334},
	}
	sw, err := NewSwitch(owner, guardian, heirs, 1000, 500, 100, 20_000)
	uassert.NoError(t, err)

	// Silence -> Grace
	uassert.NoError(t, sw.TriggerGrace(keeper, 21_000))
	uassert.Equal(t, int64(21_500), sw.GraceDeadline())

	// Non-guardian rejected
	uassert.Error(t, sw.GuardianExtend(stranger, 21_100))

	// Guardian extends once: grace doubles from 500s -> 1000s (deadline 22_000)
	uassert.NoError(t, sw.GuardianExtend(guardian, 21_100))
	uassert.Equal(t, int64(22_000), sw.GraceDeadline())
	uassert.Equal(t, "GRACE", sw.StatusAt(21_600).String())

	// Cannot extend a second time in the same grace window
	uassert.Error(t, sw.GuardianExtend(guardian, 21_600))

	// Cannot execute before extended deadline
	_, err = sw.Execute(keeper, 1_000_001, 21_999)
	uassert.Error(t, err)

	// Execute at 22_000 with odd balance: verify zero stuck dust invariant!
	const bal int64 = 1_000_001
	plan, err := sw.Execute(keeper, bal, 22_000)
	uassert.NoError(t, err)
	uassert.Equal(t, "SETTLED", sw.StatusAt(22_000).String())

	// 1% of 1_000_001 = 10_000 ugnot keeper bounty; 990_001 distributed to 3 heirs.
	uassert.Equal(t, int64(10_000), plan.KeeperBounty)
	var sum int64 = plan.KeeperBounty
	for _, p := range plan.HeirPayouts {
		sum += p.Amount
	}
	uassert.Equal(t, bal, sum)

	// Double execution rejected
	_, err = sw.Execute(keeper, bal, 22_001)
	uassert.Error(t, err)
}

func TestComputePayoutsOverflowSafety(t *testing.T) {
	heirs := []Heir{
		{Addr: heir1, Bps: 7000},
		{Addr: heir2, Bps: 3000},
	}
	sw, err := NewSwitch(owner, "", heirs, 1000, 500, 250, 1000)
	uassert.NoError(t, err)

	// Huge balance near int64 limit/1000 must not overflow int64 multiplication
	const huge int64 = 900_000_000_000_000_003 // 900 billion GNOT in ugnot
	plan, err := sw.ComputePayouts(huge, keeper)
	uassert.NoError(t, err)
	var total int64 = plan.KeeperBounty
	for _, p := range plan.HeirPayouts {
		uassert.True(t, p.Amount > 0)
		total += p.Amount
	}
	uassert.Equal(t, huge, total)
}

func TestSwitchCancelByOwnerOnly(t *testing.T) {
	sw, err := NewSwitch(owner, "", []Heir{{Addr: heir1, Bps: 10000}}, 1000, 500, 0, 1000)
	uassert.NoError(t, err)

	uassert.Error(t, sw.Cancel(stranger))
	uassert.NoError(t, sw.Cancel(owner))
	uassert.Equal(t, "CANCELED", sw.StatusAt(5000).String())
	uassert.Error(t, sw.TriggerGrace(keeper, 5000))
}

func TestHeartbeatOwnerSuccessionLifecycle(t *testing.T) {
	ho, err := NewHeartbeatOwner(owner, heir1, guardian, 1000, 500, 10_000)
	uassert.NoError(t, err)
	uassert.Equal(t, owner.String(), ho.Owner().String())
	uassert.Equal(t, heir1.String(), ho.Successor().String())
	uassert.Equal(t, "ACTIVE", ho.StatusAt(10_500).String())

	// Owner action automatically refreshes heartbeat when not in grace
	ho.AssertOwner(owner, 10_500)
	uassert.Equal(t, int64(11_500), ho.HeartbeatDeadline())

	// Goes silent at 11_500
	uassert.Equal(t, "SILENT", ho.StatusAt(11_500).String())
	uassert.NoError(t, ho.StartHandover(heir1, 11_500))
	uassert.Equal(t, "GRACE", ho.StatusAt(11_500).String())

	// Guardian delays once
	uassert.NoError(t, ho.GuardianDelay(guardian, 11_600))
	uassert.Equal(t, int64(12_500), ho.GraceDeadline())

	// Finalize after extended grace expires
	oldO, newO, err := ho.FinalizeHandover(12_500)
	uassert.NoError(t, err)
	uassert.Equal(t, owner.String(), oldO.String())
	uassert.Equal(t, heir1.String(), newO.String())
	uassert.Equal(t, heir1.String(), ho.Owner().String())
	uassert.Equal(t, owner.String(), ho.Successor().String())
	uassert.Equal(t, uint64(1), ho.HandoverCount())
	uassert.Equal(t, "ACTIVE", ho.StatusAt(12_500).String())
}

func TestRenderRingDataURIAndFormatDuration(t *testing.T) {
	uri := RenderRingDataURI(StatusActive, 75, "29d 4h left")
	uassert.True(t, strings.HasPrefix(uri, "data:image/svg+xml;base64,"))
	uassert.Equal(t, "2d 3h", FormatDuration(2*86400+3*3600))
	uassert.Equal(t, "5m 10s", FormatDuration(310))
	uassert.Equal(t, "45s", FormatDuration(45))
}
