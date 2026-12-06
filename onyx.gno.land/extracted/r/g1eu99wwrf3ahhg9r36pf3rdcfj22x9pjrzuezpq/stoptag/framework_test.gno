package stoptag

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// Framework tests: they cover what the skeleton implements today and must
// pass on every commit. The acceptance scenarios live in acceptance_test.gno.

func TestPkgPathMatchesModule(cur realm, t *testing.T) {
	uassert.Equal(t, pkgPath, cur.PkgPath(), "pkgPath must equal the module in gnomod.toml")
}

func TestStatusAndActionNames(t *testing.T) {
	uassert.Equal(t, "NONE", StatusNone.String())
	uassert.Equal(t, "AVAILABLE", StatusAvailable.String())
	uassert.Equal(t, "CHECKED_OUT", StatusCheckedOut.String())
	uassert.Equal(t, "HELD", StatusHeld.String())
	uassert.Equal(t, "REPAIR_RECORDED", StatusRepairRecorded.String())

	names := map[Action]string{
		ActionRegister:     "register",
		ActionIssue:        "issue",
		ActionReturn:       "return",
		ActionReportFault:  "report-fault",
		ActionHold:         "hold",
		ActionRecordRepair: "record-repair",
		ActionClearRepair:  "clear-repair",
	}
	for a, want := range names {
		uassert.Equal(t, want, a.String())
	}
}

func TestParseCodes(t *testing.T) {
	for _, c := range []FaultCode{FaultNotWorking, FaultDamaged, FaultMissingPart, FaultOther} {
		got, ok := ParseFaultCode(c.String())
		uassert.True(t, ok, c.String())
		uassert.Equal(t, uint8(c), uint8(got))
	}
	for _, c := range []RepairCode{RepairFixed, RepairPartReplaced, RepairNoFaultFound} {
		got, ok := ParseRepairCode(c.String())
		uassert.True(t, ok, c.String())
		uassert.Equal(t, uint8(c), uint8(got))
	}
	// No freeform text, no zero code, no case folding.
	for _, s := range []string{"", "none", "DAMAGED", "broken screen", "damaged "} {
		_, ok := ParseFaultCode(s)
		uassert.False(t, ok, s)
		_, ok = ParseRepairCode(s)
		uassert.False(t, ok, s)
	}
}

func TestTransitionTable(t *testing.T) {
	type key struct {
		action Action
		from   AssetStatus
	}
	want := map[key]AssetStatus{
		{ActionRegister, StatusNone}:              StatusAvailable,
		{ActionIssue, StatusAvailable}:            StatusCheckedOut,
		{ActionReturn, StatusCheckedOut}:          StatusAvailable,
		{ActionReportFault, StatusCheckedOut}:     StatusHeld,
		{ActionHold, StatusAvailable}:             StatusHeld,
		{ActionHold, StatusRepairRecorded}:        StatusHeld,
		{ActionRecordRepair, StatusHeld}:          StatusRepairRecorded,
		{ActionClearRepair, StatusRepairRecorded}: StatusAvailable,
	}
	actions := []Action{ActionRegister, ActionIssue, ActionReturn, ActionReportFault, ActionHold, ActionRecordRepair, ActionClearRepair}
	statuses := []AssetStatus{StatusNone, StatusAvailable, StatusCheckedOut, StatusHeld, StatusRepairRecorded}
	allowed := 0
	for _, a := range actions {
		for _, s := range statuses {
			to, ok := nextStatus(s, a)
			exp, listed := want[key{a, s}]
			uassert.Equal(t, listed, ok, a.String()+" from "+s.String())
			if listed {
				allowed++
				uassert.Equal(t, exp.String(), to.String(), a.String()+" from "+s.String())
			}
		}
	}
	uassert.Equal(t, len(want), allowed)
	uassert.Equal(t, len(want), len(transitions))

	// Checkout is refused in both hold states and only there.
	uassert.True(t, checkoutBlocked(StatusHeld))
	uassert.True(t, checkoutBlocked(StatusRepairRecorded))
	uassert.False(t, checkoutBlocked(StatusAvailable))
	uassert.False(t, checkoutBlocked(StatusCheckedOut))
}

func TestValidLabel(t *testing.T) {
	valid := []string{"AV-TRIPOD-01", "ABC", "M-2", "HDMI-ADAPTER-03", "ABCDEFGHIJKLMNOPQRSTUVWX"}
	for _, s := range valid {
		uassert.True(t, validLabel(s), s)
	}
	invalid := []string{"", "M2", "av-tripod-01", "-AB", "AB-", "A B", "AB_C", "AB/C", "[X](y)", "ABCDEFGHIJKLMNOPQRSTUVWXY", "TRIPÖD"}
	for _, s := range invalid {
		uassert.False(t, validLabel(s), s)
	}
}

func TestRoles_AdminIsFixed(t *testing.T) {
	resetState()
	uassert.True(t, hasRole(tAdmin, RoleAdmin))
	uassert.Equal(t, "admin", RolesOf(tAdmin))
	uassert.False(t, hasRole(tDesk, RoleAdmin))
	uassert.Equal(t, "", RolesOf(tStranger))
	_, ok := ParseRole("admin")
	uassert.False(t, ok, "the admin role is not grantable")
}

func TestRoles_GrantAndRevoke(cur realm, t *testing.T) {
	resetState()
	grantStandardRoles(cur)
	uassert.Equal(t, "desk", RolesOf(tDesk))
	uassert.Equal(t, "maintainer", RolesOf(tMaintainer))
	uassert.Equal(t, "inspector", RolesOf(tInspector))
	uassert.Equal(t, 3, len(staff))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	GrantRole(cross(cur), tAdmin, "desk") // the admin can also be desk
	uassert.Equal(t, "admin,desk", RolesOf(tAdmin))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	GrantRole(cross(cur), tMaintainer, "inspector") // one address may hold two roles
	uassert.Equal(t, "maintainer,inspector", RolesOf(tMaintainer))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	GrantRole(cross(cur), tMaintainer, "inspector") // granting twice is a no-op
	uassert.Equal(t, "maintainer,inspector", RolesOf(tMaintainer))
	uassert.Equal(t, 4, len(staff))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	RevokeRole(cross(cur), tMaintainer, "inspector")
	uassert.Equal(t, "maintainer", RolesOf(tMaintainer))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	RevokeRole(cross(cur), tDesk, "desk") // last role gone: removed from staff
	uassert.Equal(t, "", RolesOf(tDesk))
	uassert.Equal(t, 3, len(staff))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	RevokeRole(cross(cur), tStranger, "desk") // not staff: no-op
	uassert.Equal(t, 3, len(staff))
}

func TestRoles_GrantRejections(cur realm, t *testing.T) {
	resetState()
	grantStandardRoles(cur)

	testing.SetRealm(testing.NewUserRealm(tDesk))
	uassert.AbortsWithMessage(t, cur, ErrNotAdmin.Error(), func() {
		GrantRole(cross(cur), tStranger, "desk")
	})
	testing.SetRealm(testing.NewUserRealm(tInspector))
	uassert.AbortsWithMessage(t, cur, ErrNotAdmin.Error(), func() {
		RevokeRole(cross(cur), tMaintainer, "maintainer")
	})
	for _, role := range []string{"admin", "", "Desk", "borrower"} {
		testing.SetRealm(testing.NewUserRealm(tAdmin))
		uassert.AbortsWithMessage(t, cur, ErrInvalidRole.Error(), func() {
			GrantRole(cross(cur), tStranger, role)
		}, role)
	}
	testing.SetRealm(testing.NewUserRealm(tAdmin))
	uassert.AbortsWithMessage(t, cur, ErrInvalidAddress.Error(), func() {
		GrantRole(cross(cur), address("g1notanaddress"), "desk")
	})
	uassert.Equal(t, "", RolesOf(tStranger))
	uassert.Equal(t, "maintainer", RolesOf(tMaintainer))
	uassert.Equal(t, 3, len(staff))
}

func TestRoles_UppercaseAddressIsCanonical(cur realm, t *testing.T) {
	resetState()
	upper := address(strings.ToUpper(tDesk.String()))
	urequire.True(t, upper.IsValid(), "bech32 accepts the all-uppercase spelling")

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	GrantRole(cross(cur), upper, "desk")
	uassert.Equal(t, "desk", RolesOf(tDesk), "the grant applies to the signer's lowercase address")
	uassert.Equal(t, "desk", RolesOf(upper))
	uassert.Equal(t, tDesk.String(), staff[0].Addr.String(), "stored in canonical form")

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	RevokeRole(cross(cur), upper, "desk")
	uassert.Equal(t, "", RolesOf(tDesk), "revoking by the uppercase spelling removes the grant")
	uassert.Equal(t, 0, len(staff))

	mixed := address("G" + tDesk.String()[1:])
	testing.SetRealm(testing.NewUserRealm(tAdmin))
	uassert.AbortsWithMessage(t, cur, ErrInvalidAddress.Error(), func() {
		GrantRole(cross(cur), mixed, "desk")
	})
	uassert.Equal(t, "", RolesOf(mixed))
}

func TestRoles_StaffLimit(cur realm, t *testing.T) {
	resetState()
	for i := 0; i < MaxStaff; i++ {
		staff = append(staff, staffMember{Addr: testutils.TestAddress("staff-" + strconv.Itoa(i)), Roles: RoleDesk})
	}
	testing.SetRealm(testing.NewUserRealm(tAdmin))
	uassert.AbortsWithMessage(t, cur, ErrStaffLimit.Error(), func() {
		GrantRole(cross(cur), tDesk, "desk")
	})
	uassert.Equal(t, MaxStaff, len(staff))

	testing.SetRealm(testing.NewUserRealm(tAdmin))
	GrantRole(cross(cur), staff[0].Addr, "inspector") // an existing member can still gain a role
	uassert.Equal(t, "desk,inspector", RolesOf(staff[0].Addr))
}

func TestCallerMustBeUser(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewCodeRealm(proxyRealm))
	uassert.AbortsWithMessage(t, cur, ErrCallerNotUser.Error(), func() {
		GrantRole(cross(cur), tDesk, "desk")
	})
	uassert.Equal(t, 0, len(staff))
}

// TestLifecycleFailsClosed pins the framework contract: every lifecycle entry
// point runs its caller and role checks, then rejects the call, and nothing is
// stored. Remove each row as the entry point is implemented (Days 3 to 5).
func TestLifecycleFailsClosed(cur realm, t *testing.T) {
	resetState()
	grantStandardRoles(cur)

	type call struct {
		name    string
		allowed address // a signer with the role the call needs (borrower calls: anyone)
		denied  address // a signer without it ("" when no role is required)
		deniedE error
		fn      func()
	}
	calls := []call{
		{"Register", tAdmin, tDesk, ErrNotAdmin, func() { Register(cross(cur), testLabel) }},
		{"Issue", tDesk, tBorrower, ErrNotDesk, func() { Issue(cross(cur), testLabel, 1, tBorrower) }},
		{"Return", tBorrower, "", nil, func() { Return(cross(cur), testLabel, 2) }},
		{"ReportFault", tBorrower, "", nil, func() { ReportFault(cross(cur), testLabel, 2, "damaged") }},
		{"Hold", tDesk, tMaintainer, ErrNotDesk, func() { Hold(cross(cur), testLabel, 1, "damaged") }},
		{"RecordRepair", tMaintainer, tInspector, ErrNotMaintainer, func() { RecordRepair(cross(cur), testLabel, 3, "fixed") }},
		{"ClearRepair", tInspector, tMaintainer, ErrNotInspector, func() { ClearRepair(cross(cur), testLabel, 4) }},
	}
	for _, c := range calls {
		testing.SetRealm(testing.NewUserRealm(c.allowed))
		uassert.AbortsWithMessage(t, cur, ErrNotImplemented.Error(), c.fn, c.name+" by an allowed signer")
		if c.denied != "" {
			testing.SetRealm(testing.NewUserRealm(c.denied))
			uassert.AbortsWithMessage(t, cur, c.deniedE.Error(), c.fn, c.name+" without the role")
		}
		testing.SetRealm(testing.NewCodeRealm(proxyRealm))
		uassert.AbortsWithMessage(t, cur, ErrCallerNotUser.Error(), c.fn, c.name+" relayed by a realm")
	}
	uassert.Equal(t, 0, len(assets), "a rejected call stores nothing")
	uassert.Equal(t, "", Labels())
}

func TestGetters(t *testing.T) {
	resetState()
	seedAsset(&Asset{Label: testLabel, Status: StatusHeld, Rev: 4})
	seedAsset(&Asset{Label: "MULTIMETER-02", Status: StatusAvailable, Rev: 1})
	uassert.Equal(t, "HELD", StatusOf(testLabel))
	uassert.Equal(t, uint64(4), RevisionOf(testLabel))
	uassert.Equal(t, testLabel+",MULTIMETER-02", Labels())
	uassert.PanicsWithMessage(t, nil, ErrUnknownAsset.Error(), func() { StatusOf("NOPE-01") })
	uassert.PanicsWithMessage(t, nil, ErrUnknownAsset.Error(), func() { RevisionOf("NOPE-01") })
}

func TestRender_Index(cur realm, t *testing.T) {
	resetState()
	out := Render("")
	uassert.True(t, strings.Contains(out, "# StopTag"))
	uassert.True(t, strings.Contains(out, "No assets registered yet."))
	uassert.True(t, strings.Contains(out, "| `"+tAdmin.String()+"` | admin |"))

	grantStandardRoles(cur)
	seedAsset(&Asset{Label: testLabel, Status: StatusRepairRecorded, Rev: 5, Repair: &RepairRevision{Rev: 5}})
	out = Render("")
	uassert.True(t, strings.Contains(out, "[AV-TRIPOD-01]("+strings.TrimPrefix(pkgPath, "gno.land")+":asset/AV-TRIPOD-01)"), out)
	uassert.True(t, strings.Contains(out, "🟡 **REPAIR_RECORDED**"))
	uassert.True(t, strings.Contains(out, "repair rev 5 waits for an independent inspector"))
	uassert.True(t, strings.Contains(out, "| `"+tInspector.String()+"` | inspector |"))
}

func TestRender_AssetPage(t *testing.T) {
	resetState()
	seedAsset(&Asset{
		Label:         testLabel,
		Status:        StatusRepairRecorded,
		Rev:           5,
		Fault:         FaultDamaged,
		Repair:        &RepairRevision{Rev: 5, Code: RepairPartReplaced, Maintainer: tMaintainer, RecordedAt: 1765000000, RecordedHeight: 120},
		UpdatedAt:     1765000000,
		UpdatedHeight: 120,
		History: []Transition{
			{Rev: 1, Action: ActionRegister, From: StatusNone, To: StatusAvailable, Actor: tAdmin, Height: 100, Time: 1764990000},
			{Rev: 4, Action: ActionReportFault, From: StatusCheckedOut, To: StatusHeld, Actor: tBorrower, Code: uint8(FaultDamaged), Height: 110, Time: 1764995000},
			{Rev: 5, Action: ActionRecordRepair, From: StatusHeld, To: StatusRepairRecorded, Actor: tMaintainer, Code: uint8(RepairPartReplaced), Height: 120, Time: 1765000000},
		},
	})
	out := Render("asset/" + testLabel)
	urequire.True(t, strings.HasPrefix(out, "# AV-TRIPOD-01\n"), out)
	uassert.True(t, strings.Contains(out, "| Revision | 5 |"))
	uassert.True(t, strings.Contains(out, "| Fault | damaged |"))
	uassert.True(t, strings.Contains(out, "| Pending repair | rev 5 · part-replaced · recorded by `"+tMaintainer.String()+"`"))
	uassert.True(t, strings.Contains(out, "| 5 | record-repair | HELD → REPAIR_RECORDED |"))
	uassert.True(t, strings.Contains(out, "| 4 | report-fault | CHECKED_OUT → HELD | `"+tBorrower.String()+"` | damaged |"))
	// Newest first.
	uassert.True(t, strings.Index(out, "| 5 | record-repair") < strings.Index(out, "| 1 | register"))
	uassert.True(t, strings.Contains(out, "2025-12-06 05:46"), "block time renders in UTC")
}

func TestRender_UnknownAndInvalidPaths(t *testing.T) {
	resetState()
	uassert.True(t, strings.Contains(Render("asset/NOPE-01"), "No asset is registered under NOPE-01."))
	for _, p := range []string{"asset/<script>", "asset/[x](javascript:y)", "asset/", "foo", "asset"} {
		out := Render(p)
		uassert.True(t, strings.HasPrefix(out, "# Not found"), p)
		uassert.False(t, strings.Contains(out, "script") || strings.Contains(out, "javascript"), p)
	}
}
