// M3 tests: the Render() dashboard. Every claim the README makes about the
// page being readable at a glance is checked here ??? state dot, countdown,
// funds, guardians, heirs.
package vault2

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// shows asserts the dashboard contains want. The message deliberately names
// only the label: uassert formats its messages, and a literal "%" in a share
// such as "60.00%" would be eaten as a verb.
func shows(t *testing.T, out, want, what string) {
	uassert.True(t, strings.Contains(out, want),
		"dashboard must show "+what+" ["+strings.Replace(want, "%", "pct", -1)+"]")
}

func TestRenderHomeIsReadableWhenEmpty(cur realm, t *testing.T) {
	defer resetState()

	out := Render("")
	shows(t, out, "# Dead Man's Switch", "the product name")
	shows(t, out, "No vaults yet", "an honest empty state")
}

func TestRenderHomeListsEveryVaultWithItsUrgency(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("rowner1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, testutils.TestAddress("rheir1"), 6000)
	fundRealm(120000)
	depositAs(cur, owner, id, 120000)

	out := Render("")
	shows(t, out, "**1 vault**", "a correctly pluralised count")
	shows(t, out, "???? 1 ping", "a green dot while healthy")
	shows(t, out, "[#"+strconv.Itoa(id)+"]", "a link to the vault")
	shows(t, out, "120000 ugnot", "the balance")
	shows(t, out, "next ping due in 90d 0h", "a human countdown")

	// The dot changes as the clock runs out ??? the whole point of the page.
	advance(DefaultCheckIn + time.Second)
	out = Render("")
	shows(t, out, "???? 1 aging", "an amber dot once a check-in is missed")

	advance(DefaultAging)
	out = Render("")
	shows(t, out, "???? 1 grace", "a red dot in grace")
}

func TestRenderVaultDetailShowsTheWholePicture(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("rowner2")
	guardian := testutils.TestAddress("rguard1")
	h1 := testutils.TestAddress("rheir2")
	h2 := testutils.TestAddress("rheir3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "tell them I loved them")
	AddGuardian(cross(cur), id, guardian)
	AddHeir(cross(cur), id, h1, 6000)
	AddHeir(cross(cur), id, h2, 4000)
	fundRealm(1000)
	depositAs(cur, owner, id, 1000)

	out := Render(strconv.Itoa(id))
	shows(t, out, "# Vault "+strconv.Itoa(id), "the title")
	shows(t, out, "## Clock", "the clock section")
	shows(t, out, "## Timeline", "the timeline section")
	// Pin each row to *its own* deadline. Labels shifted by one stage still
	// read plausibly on the page, which is exactly how a wrong one shipped to
	// testnet: aging starts when the ping runs out, grace when aging does,
	// claimability when grace does.
	v := mustVault(id)
	shows(t, out, "- ???? **aging begins** "+stamp(v.lastPing.Add(v.checkIn)),
		"aging starts at the ping deadline")
	shows(t, out, "- ???? **grace begins** "+stamp(v.agingDeadline()),
		"grace starts at the aging deadline")
	shows(t, out, "- ???? **claimable** "+stamp(v.claimableAt()),
		"claimability starts at the grace deadline")
	shows(t, out, "## Funds", "the funds section")
	shows(t, out, "## Guardians", "the guardians section")
	shows(t, out, "## Heirs", "the heirs section")
	shows(t, out, "**Liveness:** **live**", "the liveness read-out")
	shows(t, out, "**Check-in every:** 90d 0h", "the check-in period")
	shows(t, out, "Quorum is a strict majority: **1 of 1**", "the quorum")
	shows(t, out, string(h1), "heir one")
	shows(t, out, "60.00" + "%", "heir one's share")
	shows(t, out, "40.00" + "%", "heir two's share")
	shows(t, out, "tell them I loved them", "the owner's last words")
	shows(t, out, "no GRC20 deposits", "an honest note about the token rail")

	// Once settled the timeline stops predicting and says why.
	testing.SetRealm(testing.NewUserRealm(owner))
	Cancel(cross(cur), id)
	out = Render(strconv.Itoa(id))
	shows(t, out, "cancelled by its owner", "an honest settled timeline")
}

func TestRenderNeverClaimsAQuorumOfNothing(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("rowner3")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "nobody watching")

	out := Render(strconv.Itoa(id))
	shows(t, out, "- none registered ??? the vault runs on the timeout alone",
		"an honest guardianless vault")
	// Quorum is size/2+1, so a guardianless vault used to advertise
	// "1 of 0" ??? a strict majority of nothing.
	uassert.False(t, strings.Contains(out, "of 0"),
		"the dashboard must not print a quorum over zero guardians")
}

func TestRenderHandlesUnknownIdsAndPaths(cur realm, t *testing.T) {
	defer resetState()

	shows(t, Render("999"), "Vault not found", "a clean miss for an unknown id")
	shows(t, Render("abc"), "## Paths", "the guide for a non-numeric path")
	shows(t, Render("  "), "No vaults yet", "whitespace trims to the home page")

	// Render must never write state: an unknown id creates nothing.
	uassert.Equal(t, 0, len(sortedVaultIDs()), "queries do not create vaults")
}
