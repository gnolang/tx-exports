package splitbill

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Fixed test addresses (valid bech32).
var (
	alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	bob   = address("g13awn2575t8s2vf3svlprc4dg0e9z5wchejdxk8")
	carol = address("g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc")
)

func reset() {
	parties = nil
}

func TestCreateAndJoin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateParty(cross(cur), "Friday Tavern Night")
	if id != 0 {
		t.Fatalf("want party id 0, got %d", id)
	}
	if PartyCount() != 1 {
		t.Fatalf("want 1 party, got %d", PartyCount())
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	JoinParty(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(carol))
	JoinParty(cross(cur), id)

	p := parties[id]
	if len(p.Members) != 3 {
		t.Fatalf("want 3 members, got %d", len(p.Members))
	}
	if p.Host != alice {
		t.Fatalf("want host alice, got %s", p.Host)
	}
}

func TestFullFlow(cur realm, t *testing.T) {
	reset()

	// Alice opens the table, Bob and Carol join.
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateParty(cross(cur), "Tavern Night")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinParty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinParty(cross(cur), id)

	// Alice fronts 90 for everyone; Bob fronts 60 shared by Alice+Bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	AddExpense(cross(cur), id, 90, "ale round", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	AddExpense(cross(cur), id, 60, "stew pot",
		bob.String()+","+alice.String())

	// alice: +90-30-30 = +30 ; bob: -30+60-30 = 0 ; carol: -30
	bal := GetBalances(id)
	if !strings.Contains(bal, alice.String()+" 30") {
		t.Fatalf("unexpected balances:\n%s", bal)
	}
	settle := GetSettlement(id)
	if !strings.Contains(settle, carol.String()+" -> "+alice.String()+" : 30 ugnot") {
		t.Fatalf("unexpected settlement:\n%s", settle)
	}

	// Carol pays her 30 into the pot. In a real transaction the send
	// envelope lands the coins at the realm address before execution;
	// simulate that landing with IssueCoins.
	realmAddr := chain.PackageAddress("gno.land/r/g17tyclpp2dmgf4wgyu6h3e2kwgwhukugp5jdr0s/splitbill")
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 30}})
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 30}})
	PayShare(cross(cur), id)

	// Anyone can now trigger distribution; Alice ends up with the 30.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Distribute(cross(cur), id)

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if got := banker_.GetCoin(alice, "ugnot"); got != 30 {
		t.Fatalf("alice should hold 30 ugnot after distribution, got %d", got)
	}
	if got := banker_.GetCoin(realmAddr, "ugnot"); got != 0 {
		t.Fatalf("pot should be empty after distribution, got %d", got)
	}
	if !parties[id].Settled {
		t.Fatal("party should be marked settled")
	}

	// Host closes the table.
	CloseParty(cross(cur), id)
	if !parties[id].Closed {
		t.Fatal("party should be marked closed")
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateParty(cross(cur), "Render Night")
	AddExpense(cross(cur), 0, 42, "mead", "")

	board := Render("party/0")
	if !strings.Contains(board, "Render Night") {
		t.Fatalf("board missing party name:\n%s", board)
	}
	if !strings.Contains(board, "Balances") {
		t.Fatalf("board missing balances:\n%s", board)
	}
	index := Render("")
	if !strings.Contains(index, "Render Night") {
		t.Fatalf("index missing party:\n%s", index)
	}
}

func TestCleanText(t *testing.T) {
	got := cleanText("  Evil | [link](x) #tag\nline  ", 48)
	if strings.ContainsAny(got, "|[]#\n") {
		t.Fatalf("cleanText left markdown specials in %q", got)
	}
}
