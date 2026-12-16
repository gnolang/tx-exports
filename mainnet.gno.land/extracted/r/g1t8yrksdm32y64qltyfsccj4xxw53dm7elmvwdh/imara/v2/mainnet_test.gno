package imara

import (
	"chain"
	"testing"

	"gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/oracle/v1"
)

func TestMainnet_two_actual_oracle_signers_enable_borrowing_and_expiry_freezes(cur realm, t *testing.T) {
	fixture(cross(cur))
	priceSource = ClarionSource{}
	testing.SetRealm(testing.NewUserRealm("g1nvjgkpzak2kuc732zehp9zs9jczc288q9lprur"))
	oracle.Submit(cross(cur), "GNOT/USD", 100000000)
	if _, ok, _ := OraclePrice(); ok { t.Fatal("one signer enabled borrowing") }
	testing.SetRealm(testing.NewUserRealm("g1wtew5qxgqzt99qspldctzlk4y8mkmzv9dla677"))
	oracle.Submit(cross(cur), "GNOT/USD", 100000000)
	p, ok, _ := OraclePrice()
	if !ok || p != 100000000 || OracleMinAttesters != 2 { t.Fatal("two-signer mainnet adapter failed") }
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(10000000)
	OpenTrove(cross(cur), 3000000)
	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(1001)
	expect(t, ErrOracleUnavailable, func() { Borrow(cross(cur), 1) })
	AddCollAmount := uint64(1000000)
	fundNative(AddCollAmount)
	AddColl(cross(cur))
	testing.SetOriginSend(chain.Coins{})
	DepositSP(cross(cur), 1000000)
	DepositSavings(cross(cur), 1000000)
	assertCore(t)
}
