// PKGPATH: gno.land/r/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosuretavern/filetests/z_0_filetest

// End-to-end happy path: submit -> triage -> validate -> fund -> award
// -> fix -> disclose, with the on-chain pot and the reporter's balance
// moving as expected. A filetest is its own package that imports the
// realm (see boards/disperse in the Gno repo); it does not share the
// realm's package scope. Run with:
//   gno test -run "_filetest.gno" --update-golden-tests
// then read the regenerated // Output block and confirm it is sane
// before committing.

package z_0_filetest

import (
	"chain"
	"chain/banker"
	"testing"

	tavern "gno.land/r/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosuretavern"
)

func main(cur realm) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	keeper := tavern.Keeper()
	tavernAddr := chain.PackageAddress("gno.land/r/g1jql7jslgmvch08r0ckdgykkqvz6uh8rlzr04x9/disclosuretavern")

	// alice submits a report
	testing.SetRealm(testing.NewUserRealm(alice))
	id := tavern.SubmitReport(cross(cur), "SQL injection in login", "api.example.com", "High", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
	println("submitted report id:", id)
	println("status:", tavern.GetReport(id).Status.String())

	// keeper triages and validates
	testing.SetRealm(testing.NewUserRealm(keeper))
	tavern.Triage(cross(cur), id, "reproduced on staging")
	println("after triage:", tavern.GetReport(id).Status.String())
	tavern.Validate(cross(cur), id, "confirmed, impact high")
	println("after validate:", tavern.GetReport(id).Status.String())

	// alice funds the pot with 1_000_000 ugnot
	testing.IssueCoins(tavernAddr, chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1000000)})
	testing.SetRealm(testing.NewUserRealm(alice))
	tavern.FundPot(cross(cur))
	println("pot:", tavern.PotBalance())

	// keeper awards 250_000 ugnot to alice
	testing.SetRealm(testing.NewUserRealm(keeper))
	tavern.AwardBounty(cross(cur), id, 250000)
	println("after award:", tavern.GetReport(id).Status.String(), "pot:", tavern.PotBalance())
	println("alice balance:", banker.NewReadonlyBanker().GetCoin(alice, "ugnot"))

	// fix and disclose
	tavern.MarkFixed(cross(cur), id, "patched in v1.2.3")
	println("after fix:", tavern.GetReport(id).Status.String())
	tavern.Disclose(cross(cur), id, "public advisory published")
	println("after disclose:", tavern.GetReport(id).Status.String())
	st := tavern.Stats()
	println("stats: reports", st.TotalReports, "validated", st.ValidatedTotal, "disclosed", st.DisclosedTotal, "awarded", st.TotalAwarded)
}

// Output:
// submitted report id: 1
// status: Received
// after triage: Triaged
// after validate: Validated
// pot: 1000000
// after award: Awarded pot: 750000
// alice balance: 250000
// after fix: Fixed
// after disclose: Disclosed
// stats: reports 1 validated 1 disclosed 1 awarded 250000
