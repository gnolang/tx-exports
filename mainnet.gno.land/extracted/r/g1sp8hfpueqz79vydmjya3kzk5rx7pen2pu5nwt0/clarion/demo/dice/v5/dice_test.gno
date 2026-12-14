package dice

import (
	"chain"
	"testing"

	pbeacon "gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon"
	beacon "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6"
)

const beaconPath = "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon/v6"

var (
	beaconAddr = chain.PackageAddress(beaconPath)
	player     = address("g1player000000000000000000000000000000p0")
	alice      = address("g1alice0000000000000000000000000000000a0")
	bob        = address("g1bob00000000000000000000000000000000b0")
)

// join is one real Join transaction: the bond lands on the beacon with the
// message, then the user calls Join. The beacon only counts what its
// balance holds above its escrow, so top it up to that first.
func join(cur realm, who address, id uint64, name string) {
	bond := beacon.RequiredBond(id)
	testing.SetRealm(testing.NewCodeRealm(beaconPath))
	testing.IssueCoins(beaconAddr, chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", bond)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(who))
	beacon.Join(cross(cur), id, pbeacon.Combine([]byte("s-"+name), []byte("t-"+name)))
}

func reveal(cur realm, who address, id uint64, name string) {
	testing.SetRealm(testing.NewUserRealm(who))
	beacon.Reveal(cross(cur), id, []byte("s-"+name), []byte("t-"+name))
}

func endsAt(id uint64) (commit, reveal int64) {
	rec, _ := beacon.GetRequest(id)
	f := split(rec)
	return atoi(f[1]), atoi(f[2])
}

func TestRollAndClaim(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(player))
	rollID, reqID, _ := Roll(cross(cur))

	join(cur, alice, reqID, "a")
	join(cur, bob, reqID, "b")
	cd, rd := endsAt(reqID)
	testing.SetHeight(cd + 1)
	reveal(cur, alice, reqID, "a")
	reveal(cur, bob, reqID, "b")
	testing.SetHeight(rd + 1)

	testing.SetRealm(testing.NewUserRealm(player))
	face, ok := Claim(cross(cur), rollID)
	if !ok || face < 1 || face > 6 {
		t.Fatalf("expected a face 1..6, got %d ok=%v", face, ok)
	}
	result, fulfilled := beacon.GetRandomness(reqID)
	if !fulfilled || faceOf(result) != face {
		t.Fatal("face must come from the beacon's published result")
	}
	if rec, _ := beacon.GetRequest(reqID); !contains(rec, "demo/dice/v5") {
		t.Fatalf("the beacon should credit the dice realm as consumer: %s", rec)
	}
	// A second claim returns the stored face.
	testing.SetRealm(testing.NewUserRealm(bob))
	if again, _ := Claim(cross(cur), rollID); again != face {
		t.Fatal("claim must be stable")
	}
}

func TestRollWithTooFewRevealsIsClosedAsFailed(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(player))
	rollID, reqID, _ := Roll(cross(cur))
	join(cur, alice, reqID, "a2")
	cd, rd := endsAt(reqID)
	testing.SetHeight(cd + 1)
	reveal(cur, alice, reqID, "a2")
	testing.SetHeight(rd + 1)

	testing.SetRealm(testing.NewUserRealm(player))
	if _, ok := Claim(cross(cur), rollID); ok {
		t.Fatal("one reveal is below the beacon's minimum: the roll must fail")
	}
	if rec, _ := GetRoll(rollID); !contains(rec, "|true|true|0") {
		t.Fatalf("roll should be recorded as done and failed: %s", rec)
	}
}

func split(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '|' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}

func atoi(s string) int64 {
	var n int64
	for i := 0; i < len(s); i++ {
		n = n*10 + int64(s[i]-'0')
	}
	return n
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
