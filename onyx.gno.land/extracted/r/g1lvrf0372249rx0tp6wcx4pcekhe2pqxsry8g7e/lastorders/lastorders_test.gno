package lastorders

import (
	"chain"
	"chain/banker"
	"os"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer"
)

func TestPseudoRandomWinnerIndex(_ realm, t *testing.T) {
	if pickWinnerIndex(0, 42) != -1 {
		t.Fatal("empty raffle must not select a winner")
	}
	for i := 0; i < 20; i++ {
		index := pickWinnerIndex(3, int64(i))
		if index < 0 || index >= 3 {
			t.Fatal("winner index is outside the ticket list")
		}
	}
}

// TestRaffleCloseMovesTicketPotAndKeeperTip runs the creator, ticket buyer,
// and keeper as separate callers and verifies the resulting realm balances.
func TestRaffleCloseMovesTicketPotAndKeeperTip(cur realm, t *testing.T) {
	creator := testutils.TestAddress("raffle-coin-creator")
	buyer := testutils.TestAddress("raffle-coin-buyer")
	keeper := testutils.TestAddress("raffle-coin-keeper")
	raffleAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/lastorders")
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer")

	// The test banker is explicitly credited exactly as the two incoming
	// GNOT messages would fund this realm: the 5,000ugnot creation tip and
	// the 10,000ugnot ticket payment.
	testing.IssueCoins(raffleAddress, chain.NewCoins(chain.NewCoin("ugnot", RAFFLE_TIP)))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", RAFFLE_TIP)))
	testing.SetRealm(testing.NewUserRealm(creator))

	bellID := CreateRaffle(cross(cur), "coin-flow raffle", time.Now().Add(time.Minute))

	testing.IssueCoins(raffleAddress, chain.NewCoins(chain.NewCoin("ugnot", TICKET_PRICE)))
	testing.SetOriginCaller(buyer)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", TICKET_PRICE)))
	testing.SetRealm(testing.NewUserRealm(buyer))
	BuyTicket(cross(cur), bellID)

	// os.Sleep advances the mock block timestamp used by time.Now().
	os.Sleep(2 * time.Minute)

	testing.SetOriginCaller(keeper)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(keeper))
	Close(cross(cur))

	bank := banker.NewReadonlyBanker()
	if got := bank.GetCoin(buyer, "ugnot"); got != TICKET_PRICE {
		t.Fatalf("raffle winner payout: got %d ugnot, want %d", got, TICKET_PRICE)
	}
	if got := bank.GetCoin(keeper, "ugnot"); got != RAFFLE_TIP {
		t.Fatalf("keeper tip payout: got %d ugnot, want %d", got, RAFFLE_TIP)
	}
	if got := bank.GetCoin(raffleAddress, "ugnot"); got != 0 {
		t.Fatalf("raffle realm should pay out its entire balance, remaining %d ugnot", got)
	}
	if got := bank.GetCoin(bellAddress, "ugnot"); got != 0 {
		t.Fatalf("Bellringer should release the rung tip, balance is %d", got)
	}

	raffle := GetRaffle()
	if raffle.Status != "Closed" || raffle.Winner != buyer.String() || raffle.Pot != TICKET_PRICE {
		t.Fatalf("unexpected settled raffle: status=%q winner=%q pot=%d", raffle.Status, raffle.Winner, raffle.Pot)
	}
	bell := bellringer.GetBell(bellID)
	if bell.Status != "Rung" || bell.Ringer != keeper {
		t.Fatalf("unexpected Bellringer settlement: status=%q ringer=%q", bell.Status, bell.Ringer)
	}
}
