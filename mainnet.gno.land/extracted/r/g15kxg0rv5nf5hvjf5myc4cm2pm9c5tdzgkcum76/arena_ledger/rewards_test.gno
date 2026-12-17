package arena_ledger

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"
	"testing"
	"time"
)

func TestMajoritySettlesOnce(t *testing.T) {
	alice := address("g16aehkv63k62ege7z7c7g5zc58mljklvtdkxd3u")
	bob := address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	carol := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	m := &match{
		roster: []address{alice, bob, carol},
		votes:  make(map[address]string),
		totals: make(map[string]int),
		public: true,
		entry:  publicEntry,
		boost:  3600000,
	}
	before := community
	table := "1:3,5:1,2:4"
	approve(m, alice, table)
	if m.closed || Claimable(bob) != 0 {
		t.Fatal("one vote settled a three-player match")
	}
	if approve(m, bob, table) != 0 {
		t.Fatal("Quick Play charged a deployer fee")
	}
	if !m.closed || m.result != table {
		t.Fatal("majority did not settle")
	}
	if Claimable(bob) != 4320000 || Claimable(carol) != 2160000 || Claimable(alice) != 720000 {
		t.Fatal("incorrect prize split")
	}
	if community-before != 2400000 {
		t.Fatal("incorrect community contribution")
	}
	defer func() {
		if recover() == nil {
			t.Fatal("closed match accepted another vote")
		}
	}()
	approve(m, carol, table)
}

func TestConflictingVotesAndRefunds(t *testing.T) {
	alice := address("g16aehkv63k62ege7z7c7g5zc58mljklvtdkxd3u")
	bob := address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	carol := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	m := &match{roster: []address{alice, bob, carol}, votes: make(map[address]string), totals: make(map[string]int), public: true, boost: 700, entry: 3501}
	aliceBefore := Claimable(alice)
	bobBefore := Claimable(bob)
	carolBefore := Claimable(carol)
	before := community
	approve(m, alice, "1:0,0:1,0:0")
	approve(m, bob, "0:1,1:0,0:0")
	if m.closed {
		t.Fatal("different proposals were combined")
	}
	refund(m)
	if !m.closed || Claimable(alice)-aliceBefore != 3501 || Claimable(bob)-bobBefore != 3501 ||
		Claimable(carol)-carolBefore != 3501 || community-before != 700 {
		t.Fatal("expiry failed to return escrow and release boost")
	}
}

func TestQuickPlayReservesOnlyFullBoosts(cur realm, t *testing.T) {
	host := address("g16aehkv63k62ege7z7c7g5zc58mljklvtdkxd3u")
	previousCommunity := community
	defer func() { community = previousCommunity }()
	community = 15599999

	cases := []struct {
		id        string
		players   int
		boost     int64
		remaining int64
	}{
		{"boostthree01", 3, 3600000, 11999999},
		{"boostshort01", 10, 0, 11999999},
		{"boostten0001", 10, 12000000, 0},
		{"boostempty01", 3, 0, 0},
	}
	for _, tc := range cases {
		if tc.id == "boostten0001" {
			community++ // Reach the ten-player threshold exactly.
		}
		roster := make([]address, tc.players)
		roster[0] = host
		m := &match{host: host, roster: roster, public: true, minimum: 3, entry: publicEntry, round: defaultRound, joinUntil: time.Now().Unix() + lobbySeconds}
		matches[tc.id] = m
		testing.SetRealm(testing.NewUserRealm(host))
		testing.SetOriginSend(nil)
		Start(cross(cur), tc.id)
		if m.starts == 0 || m.boost != tc.boost || community != tc.remaining {
			t.Fatal("incorrect boost reservation for " + tc.id)
		}
		delete(matches, tc.id)
	}
}

func TestThreeWalletMatchAndClaim(cur realm, t *testing.T) {
	oldClaims := claims
	claims = make(map[address]int64)
	defer func() { claims = oldClaims }()
	const id = "testmatch001"
	alice := address("g16aehkv63k62ege7z7c7g5zc58mljklvtdkxd3u")
	bob := address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	carol := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	const entry int64 = 2521
	payment := chain.Coins{{Denom: "ugnot", Amount: entry}}
	realmAddress := unsafe.CurrentRealm().Address()
	testing.IssueCoins(realmAddress, chain.Coins{{Denom: "ugnot", Amount: 3 * entry}})
	// A funded community pool must have no effect on the private round.
	oldCommunity := community
	community = 10000
	defer func() { community = oldCommunity }()
	bank := banker.NewReadonlyBanker()
	deployerBefore := bank.GetCoin(admin, "ugnot")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(payment)
	OpenPaid(cross(cur), id, "foundry", 3, entry, 90)
	if !strings.HasSuffix(MatchStatus(id), "|false|2521|2446|90") {
		t.Fatal("private match did not publish its price and net prize pool")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: legacyEntry}})
	func() {
		defer func() {
			if recover() != "send exactly 2521ugnot" {
				t.Fatal("join accepted the default payment for a custom-priced room")
			}
		}()
		enter(get(id), bob)
	}()
	testing.SetOriginSend(payment)
	JoinMatch(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(payment)
	JoinMatch(cross(cur), id)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	Start(cross(cur), id)
	if get(id).boost != 0 || community != 10000 {
		t.Fatal("private round reserved community funds")
	}

	testing.SkipHeights(16 + 90) // past the start lead-in and the 90s round
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), id, "3:1,2:2,1:3")
	if Claimable(alice) != 0 || bank.GetCoin(admin, "ugnot") != deployerBefore {
		t.Fatal("first vote paid before majority")
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	Dispute(cross(cur), id)
	if !strings.Contains(Render("ballot/"+id+"/"+carol.String()), "disputed") {
		t.Fatal("dispute was not recorded")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, "3:1,2:2,1:3")
	if Claimable(alice) != 4403 || Claimable(bob) != 2201 || Claimable(carol) != 733 ||
		bank.GetCoin(admin, "ugnot")-deployerBefore != 226 || community != 10000 {
		t.Fatal("custom entry was not fully allocated")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	before := bank.GetCoin(alice, "ugnot")
	ClaimRewards(cross(cur))
	if bank.GetCoin(alice, "ugnot")-before != 4403 || Claimable(alice) != 0 {
		t.Fatal("claim did not move GNOT and clear liability")
	}
}

func TestPublicQuickPlayCostsTwoGNOT(cur realm, t *testing.T) {
	const id = "publicroom01"
	previousPublic := publicID
	defer func() {
		publicID = previousPublic
		delete(matches, id)
	}()
	const price int64 = 2000000
	testing.SetRealm(testing.NewUserRealm(address("g16aehkv63k62ege7z7c7g5zc58mljklvtdkxd3u")))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: price}})
	Open(cross(cur), id, "foundry", 3, true)
	if PublicMatch() != id || !strings.HasSuffix(MatchStatus(id), "|true|2000000|1200000|120") {
		t.Fatal("Quick Play did not publish its two GNOT price")
	}
	testing.SetRealm(testing.NewUserRealm(address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: price}})
	JoinMatch(cross(cur), id)
	if len(get(id).roster) != 2 {
		t.Fatal("Quick Play did not register both funded seats")
	}
}
