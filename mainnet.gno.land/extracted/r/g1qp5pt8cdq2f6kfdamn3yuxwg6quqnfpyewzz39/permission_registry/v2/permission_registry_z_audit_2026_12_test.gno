package permission_registry

// Regression tests for the four findings of the portfolio audit of
// 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes.
// W2D-7 was first written by an independent reviewer in wave 2, and W6C-1,
// W6C-3 and W6C-4 in wave 6, as tests that FAILED on v1's bytes; here each
// asserts the fixed behaviour. The self-address, respelled-admin, honest
// re-create, charge-attribution and quota-release cases are new.
//
// This file sorts after permission_registry_test.gno. Every test resets the
// registry first, because the v1 suite's tests do too.

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const auV2Path = "gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/permission_registry/v2"

func auUpper(a address) address { return address(strings.ToUpper(string(a))) }

// auGrantAs grants as `who`, armed in this frame.
func auGrantAs(cur realm, who address, res, perm string, a address) {
	testing.SetRealm(testing.NewUserRealm(who))
	Grant(cross(cur), res, perm, a)
}

// auHeld counts the names `a` keeps from everyone else right now, by the
// auditor's own method: live resources it administers, plus every unexpired
// reservation naming it as admin or creator. It reads the raw maps, not the
// quota code under test.
func auHeld(a address) int {
	held := adminResources[a]
	for _, r := range retired {
		if (r.Admin == a || r.Creator == a) && !time.Now().After(r.Expires) {
			held++
		}
	}
	return held
}

// The harness control every self-address case below relies on.
func TestAudit202612_SelfIsThisRealm(t *testing.T) {
	uassert.Equal(t, string(chain.PackageAddress(auV2Path)), string(self),
		"self must be the v2 realm's own address")
}

// --- W6C-1: reservations are capped and cannot be renewed by cycling ---

// W6C-1a, ported from the wave-6 test, which FAILED on v1: one address
// created and deleted MaxResourcesPerAdmin+5 names, renewed every hold one
// hour before expiry by re-creating and deleting, and still held all of them
// past the original expiry with zero live slots. In v2 the 21st hold is
// refused, the renewal does not move any expiry, the names free at the
// original expiry, and the quota comes back without anyone touching the names.
func TestAudit202612_W6C1a_ReservationsCappedAndNotRenewable(cur realm, t *testing.T) {
	resetState()
	sq := testutils.TestAddress("w6squatter")
	victim := testutils.TestAddress("w6victim")

	testing.SetRealm(testing.NewUserRealm(sq))
	for i := 0; i < MaxResourcesPerAdmin; i++ {
		name := "w6name_" + itoa(i)
		CreateResource(cross(cur), name)
		DeleteResource(cross(cur), name)
	}
	uassert.Equal(t, 0, adminResources[sq], "no live slot is used")
	uassert.Equal(t, MaxResourcesPerAdmin, reservationsOf(sq), "every reservation is charged")
	// the hold that v1 granted without limit is refused
	uassert.AbortsWithMessage(t, cur,
		"per-admin resource limit reached: 0 live resource(s) and 20 deleted name(s) still reserved count against 20",
		func() { CreateResource(cross(cur), "w6name_extra") })

	first := map[string]time.Time{}
	for i := 0; i < MaxResourcesPerAdmin; i++ {
		name := "w6name_" + itoa(i)
		first[name] = retired[name].Expires
	}

	// renew one hour before the original expiry, as the auditor did
	skipSeconds(ReservationPeriod - 3600)
	testing.SetRealm(testing.NewUserRealm(sq))
	for i := 0; i < MaxResourcesPerAdmin; i++ {
		name := "w6name_" + itoa(i)
		// re-creating its own reserved name converts the reservation, so a
		// full quota does not refuse it
		uassert.NotAborts(t, cur, func() {
			CreateResource(cross(cur), name)
			DeleteResource(cross(cur), name)
		}, "the former admin may cycle "+name+" inside its window")
		uassert.True(t, retired[name].Expires.Equal(first[name]),
			"cycling "+name+" inside its window must keep the original expiry")
	}

	// now strictly past the ORIGINAL expiry of every hold
	skipSeconds(7200)
	held := auHeld(sq)
	uassert.True(t, held <= MaxResourcesPerAdmin,
		"one address holds "+itoa(held)+" names (live+reserved)")
	uassert.Equal(t, 0, held, "every renewed hold lapsed at the original expiry")

	testing.SetRealm(testing.NewUserRealm(victim))
	uassert.NotAborts(t, cur, func() { CreateResource(cross(cur), "w6name_0") },
		"a name deleted more than ReservationPeriod ago is claimable by anyone")
	uassert.Equal(t, string(victim), GetAdmin("w6name_0"))

	// the squatter's quota is whole again although 19 of its tombstones were
	// never consulted: lapsed charges are pruned, not leaked
	testing.SetRealm(testing.NewUserRealm(sq))
	for i := 0; i < MaxResourcesPerAdmin; i++ {
		uassert.NotAborts(t, cur, func() { CreateResource(cross(cur), "w6fresh_"+itoa(i)) },
			"lapsed reservations no longer count")
	}
	uassert.Equal(t, MaxResourcesPerAdmin, adminResources[sq])
	uassert.Equal(t, 0, reservationsOf(sq))
}

// W6C-1b. The honest case the non-renewal rule must not break: a name
// re-created inside its window and then kept live PAST that window's end has
// outlived the old reservation, so deleting it gives a fresh full period and
// integrators are protected again.
func TestAudit202612_W6C1b_LiveResourceOutlivingItsWindowGetsAFreshReservation(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	testing.SetRealm(testing.NewUserRealm(admin))
	DeleteResource(cross(cur), "vault")
	original := retired["vault"].Expires

	// re-created inside the window: the old expiry is remembered
	CreateResource(cross(cur), "vault")
	uassert.True(t, heldUntil["vault"].Equal(original), "the in-window re-create inherits the expiry")

	// kept live past it, then deleted
	skipSeconds(ReservationPeriod + 10)
	testing.SetRealm(testing.NewUserRealm(admin))
	DeleteResource(cross(cur), "vault")
	uassert.True(t, retired["vault"].Expires.After(original),
		"a deletion after the inherited expiry starts a fresh reservation")
	_, stale := heldUntil["vault"]
	uassert.False(t, stale, "the inherited expiry dies with the resource")

	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsWithMessage(t, cur,
		"resource name is reserved for its former admin: vault",
		func() { CreateResource(cross(cur), "vault") })

	// and a resource never re-created in a window gets a fresh one as in v1
	testing.SetRealm(testing.NewUserRealm(admin))
	CreateResource(cross(cur), "fresh")
	_, inherited := heldUntil["fresh"]
	uassert.False(t, inherited, "a first creation inherits nothing")
}

// W6C-1c. Who pays for a reservation: the admin who deleted. When the
// ORIGINAL creator reclaims the name, the deleter's charge goes away and the
// creator's live slot replaces it — and the reclaimed resource still carries
// the reservation's expiry, so the creator cannot extend the hold either.
func TestAudit202612_W6C1c_ReservationChargedToTheDeleter(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	handOff(cur, admin, attacker, "vault")

	testing.SetRealm(testing.NewUserRealm(attacker))
	DeleteResource(cross(cur), "vault")
	expires := retired["vault"].Expires
	uassert.Equal(t, 1, reservationsOf(attacker), "the deleter is charged")
	uassert.Equal(t, 0, reservationsOf(admin), "the creator is not")

	// an hour later, so a fresh period would end later than this one
	skipSeconds(3600)
	testing.SetRealm(testing.NewUserRealm(admin))
	CreateResource(cross(cur), "vault")
	// read the raw list before any pruning read can tidy it
	_, listed := reservedBy[attacker]
	uassert.False(t, listed, "a consumed reservation's charge is removed at once, not left to expire")
	uassert.Equal(t, 0, reservationsOf(attacker), "a consumed reservation is no longer charged")
	uassert.Equal(t, 1, adminResources[admin])
	uassert.True(t, heldUntil["vault"].Equal(expires), "the reclaimed resource carries the expiry")

	DeleteResource(cross(cur), "vault")
	uassert.True(t, retired["vault"].Expires.Equal(expires),
		"the creator's own delete inside the window does not extend it")
	uassert.Equal(t, 1, len(reservedBy[admin]), "one reservation, one entry")
	uassert.Equal(t, 1, reservationsOf(admin))

	// the same admin cycling the same name never double-counts it
	CreateResource(cross(cur), "vault")
	DeleteResource(cross(cur), "vault")
	uassert.Equal(t, 1, len(reservedBy[admin]), "still one entry after a cycle")
	uassert.Equal(t, 1, reservationsOf(admin))
}

// W6C-1d. The quota check counts reservations at consent time too: a nominee
// whose live resources plus reservations fill the quota cannot accept.
func TestAudit202612_W6C1d_AcceptAdminCountsReservations(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	testing.SetRealm(testing.NewUserRealm(newAdmin))
	for i := 0; i < MaxResourcesPerAdmin; i++ {
		CreateResource(cross(cur), "nom_"+itoa(i))
		DeleteResource(cross(cur), "nom_"+itoa(i))
	}
	testing.SetRealm(testing.NewUserRealm(admin))
	TransferAdmin(cross(cur), "vault", newAdmin)

	testing.SetRealm(testing.NewUserRealm(newAdmin))
	uassert.AbortsWithMessage(t, cur,
		"accepting would exceed the per-admin resource limit: 0 live resource(s) and 20 deleted name(s) still reserved count against 20",
		func() { AcceptAdmin(cross(cur), "vault") })
	uassert.Equal(t, string(admin), GetAdmin("vault"))
}

// --- W2D-7: addresses that can never act are refused ---

// W2D-7a, ported from the wave-2 test, which FAILED on v1: Grant to the
// uppercase spelling of alice was accepted, invisible to Has(alice), and a
// second holder slot for the same account.
func TestAudit202612_W2D7a_GrantRefusesUppercaseHolder(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	up := auUpper(alice)
	if !up.IsValid() || up == alice {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	uassert.AbortsWithMessage(t, cur, "holder address must be written in lowercase: "+string(up),
		func() { auGrantAs(cur, admin, "vault", "withdraw", up) },
		"W2D-7: Grant must refuse a non-canonical (uppercase) holder spelling")
	uassert.False(t, Has("vault", "withdraw", up), "nothing was stored under the respelling")
	uassert.Equal(t, 0, len(permList["vault"]), "the refused grant created no permission")

	// the canonical spelling is granted once, and the duplicate guard holds
	auGrantAs(cur, admin, "vault", "withdraw", alice)
	uassert.True(t, Has("vault", "withdraw", alice))
	uassert.AbortsContains(t, cur, "permission already granted",
		func() { auGrantAs(cur, admin, "vault", "withdraw", alice) })
	uassert.Equal(t, 1, len(permissions["vault"]["withdraw"]), "one account, one holder slot")
}

// W2D-7b. Grant keeps v1's message for a non-address and refuses this
// realm's own address, which can never be a caller of any consumer.
func TestAudit202612_W2D7b_GrantRefusesNonAddressAndSelf(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsWithMessage(t, cur, "invalid address: junk",
		func() { Grant(cross(cur), "vault", "withdraw", address("junk")) })
	uassert.AbortsWithMessage(t, cur, "invalid address: ",
		func() { Grant(cross(cur), "vault", "withdraw", address("")) })
	uassert.AbortsWithMessage(t, cur, "this realm cannot hold a permission",
		func() { Grant(cross(cur), "vault", "withdraw", self) })
	uassert.False(t, Has("vault", "withdraw", self))
	uassert.Equal(t, 0, len(permList["vault"]))
}

// W2D-7c. TransferAdmin: an uppercase nominee (including the sitting admin
// respelled, which v1's "already the admin" check missed) and this realm are
// refused; nothing is staged.
func TestAudit202612_W2D7c_TransferAdminRefusesUppercaseAndSelf(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	testing.SetRealm(testing.NewUserRealm(admin))
	for _, bad := range []address{auUpper(newAdmin), auUpper(admin)} {
		if !bad.IsValid() {
			t.Fatalf("control: uppercase spelling must pass IsValid")
		}
		uassert.AbortsWithMessage(t, cur, "new admin address must be written in lowercase: "+string(bad),
			func() { TransferAdmin(cross(cur), "vault", bad) })
	}
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin of a resource",
		func() { TransferAdmin(cross(cur), "vault", self) })
	uassert.AbortsWithMessage(t, cur, "invalid new admin address: junk",
		func() { TransferAdmin(cross(cur), "vault", address("junk")) })
	uassert.Equal(t, "none", GetPendingAdmin("vault"), "no refused nomination was staged")

	TransferAdmin(cross(cur), "vault", newAdmin)
	uassert.Equal(t, string(newAdmin), GetPendingAdmin("vault"), "a canonical nominee is staged as in v1")
}

// --- W6C-3: names cannot carry markdown into Render ---

// W6C-3, ported from the wave-6 test, which FAILED on v1: "__vault__" was
// emitted verbatim into an H2 (bold "vault" under another admin) and
// "__withdraw__" into a table cell. The charset and Has are unchanged.
func TestAudit202612_W6C3_RenderEscapesNames(cur realm, t *testing.T) {
	resetState()
	createVault(cur)
	testing.SetRealm(testing.NewUserRealm(attacker))
	CreateResource(cross(cur), "__vault__")
	Grant(cross(cur), "__vault__", "__withdraw__", attacker)

	out := Render("")
	uassert.False(t, strings.Contains(out, "## __vault__"),
		"markdown emphasis delimiters entered a rendered resource name")
	uassert.False(t, strings.Contains(out, "| __withdraw__ |"),
		"markdown emphasis delimiters entered a rendered permission name")
	uassert.True(t, strings.Contains(out, "## \\_\\_vault\\_\\_\n"), "the name is shown, escaped")
	uassert.True(t, strings.Contains(out, "| \\_\\_withdraw\\_\\_ |"), "the permission is shown, escaped")
	uassert.True(t, strings.Contains(out, "## vault\n"), "a name without '_' renders as in v1")

	// storage, queries and Has are exact: the escape exists only in Render
	uassert.True(t, Has("__vault__", "__withdraw__", attacker), "Has takes the stored name")
	uassert.False(t, Has("\\_\\_vault\\_\\_", "__withdraw__", attacker), "the escaped form is not a name")
	uassert.Equal(t, "vault, __vault__", ListResources())
	uassert.Equal(t, "__withdraw__", GetPermissions("__vault__", attacker))
	uassert.True(t, isValidName("a_b_c"), "the charset still admits '_'")
}

// --- W6C-4: the creator's reclaim right is visible before consent ---

// W6C-4, ported from the wave-6 test, which FAILED on v1: after a second
// handoff the creator appeared on no read surface a nominee could inspect,
// yet could recapture the name the next time it was deleted.
func TestAudit202612_W6C4_CreatorVisibleToNominee(cur realm, t *testing.T) {
	resetState()
	creator := testutils.TestAddress("w6creator")
	mid := testutils.TestAddress("w6mid")
	buyer := testutils.TestAddress("w6buyer")

	testing.SetRealm(testing.NewUserRealm(creator))
	CreateResource(cross(cur), "brand")
	uassert.Equal(t, string(creator), GetCreator("brand"))
	uassert.False(t, strings.Contains(Render(""), "(not the admin;"),
		"no note while the creator is the admin")

	handOff(cur, creator, mid, "brand")
	testing.SetRealm(testing.NewUserRealm(mid))
	TransferAdmin(cross(cur), "brand", buyer)

	// everything the nominee can read before consenting
	views := GetAdmin("brand") + "|" + GetPendingAdmin("brand") + "|" +
		ListResources() + "|" + GetPermissions("brand", buyer) + "|" + Render("")
	uassert.True(t, strings.Contains(views, string(creator)),
		"the creator's standing reclaim right must appear on a read surface the nominee can inspect")
	uassert.Equal(t, string(creator), GetCreator("brand"), "GetCreator survives two handoffs")
	uassert.True(t, strings.Contains(Render(""),
		"**Creator:** `"+string(creator)+"` (not the admin; may still re-create this name during its reservation if it is deleted)"),
		"the page says what the creator may do")

	testing.SetRealm(testing.NewUserRealm(buyer))
	AcceptAdmin(cross(cur), "brand")
	DeleteResource(cross(cur), "brand")
	uassert.Equal(t, "not found", GetCreator("brand"), "a deleted resource has no live creator")
	uassert.Equal(t, "not found", GetCreator("ghost"))

	// the right the page disclosed is the right that exists
	testing.SetRealm(testing.NewUserRealm(creator))
	CreateResource(cross(cur), "brand")
	uassert.Equal(t, string(creator), GetAdmin("brand"))
}
