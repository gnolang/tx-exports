package standby_source

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

const exchangePath = "gno.land/r/g1fm2wevc76j5wtl05304ylukkhgkkzsp446egg4/standby"
const sourcePath = "gno.land/r/g1fm2wevc76j5wtl05304ylukkhgkkzsp446egg4/standby_source"
const maxAmount int64 = 1000000000000000

type deposit struct {
	id                           string
	depositor                    address
	principal, releaseAt, reward int64
	collected                    bool
}

var deposits []deposit
var rewardPool int64
var liability int64

func positive(n int64) {
	if n <= 0 || n > maxAmount {
		panic("amount out of bounds")
	}
}
func add(a, b int64) int64 {
	if a < 0 || b < 0 || a > 9223372036854775807-b {
		panic("amount overflow")
	}
	return a + b
}
func walletFunding(cur realm, n int64) {
	positive(n)
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != n {
		panic("exact funding required")
	}
}
func FundRewards(cur realm, amount int64) {
	walletFunding(cur, amount)
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < add(liability, add(rewardPool, amount)) {
		panic("unfunded rewards")
	}
	rewardPool = add(rewardPool, amount)
}
func Create(cur realm, id string, principal, releaseAt int64) {
	if cur.Previous().PkgPath() != exchangePath || cur.Previous().Address() != chain.PackageAddress(exchangePath) {
		panic("exchange caller required")
	}
	positive(principal)
	if len(id) == 0 || len(id) > 80 || releaseAt <= time.Now().Unix() {
		panic("invalid deposit")
	}
	for _, d := range deposits {
		if d.id == id {
			panic("duplicate deposit")
		}
	}
	reward := principal / 20
	if rewardPool < reward {
		panic("reward pool insufficient")
	}
	// All existing liabilities remain backed; only a newly received native excess can originate principal.
	expected := add(add(liability, rewardPool), principal)
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < expected {
		panic("fresh principal funding required")
	}
	rewardPool -= reward
	liability = add(liability, add(principal, reward))
	deposits = append(deposits, deposit{id: id, depositor: cur.Previous().Address(), principal: principal, releaseAt: releaseAt, reward: reward})
}
func Collect(cur realm, id string) int64 {
	for i := range deposits {
		d := deposits[i]
		if d.id != id {
			continue
		}
		if cur.Previous().Address() != d.depositor || cur.Previous().PkgPath() != exchangePath {
			panic("depositor only")
		}
		if d.collected {
			panic("source already collected")
		}
		if time.Now().Unix() <= d.releaseAt {
			panic("source not mature")
		}
		total := add(d.principal, d.reward)
		if liability < total {
			panic("source liability mismatch")
		}
		deposits[i].collected = true
		liability -= total
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), d.depositor, chain.Coins{{Denom: "ugnot", Amount: total}})
		return d.reward
	}
	panic("unknown source deposit")
}
func q(s string) string { return strconv.Quote(s) }
func n(v int64) string  { return q(strconv.FormatInt(v, 10)) }
func Render(path string) string {
	s := `{"schemaVersion":1,"sourcePath":` + q(sourcePath) + `,"rewardModel":"prefunded fixture principal/20","bankBalance":` + n(banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(sourcePath), "ugnot")) + `,"rewardPool":` + n(rewardPool) + `,"liability":` + n(liability) + `,"deposits":[`
	for i, d := range deposits {
		if i > 0 {
			s += ","
		}
		s += `{"id":` + q(d.id) + `,"depositor":` + q(d.depositor.String()) + `,"principal":` + n(d.principal) + `,"releaseAt":` + n(d.releaseAt) + `,"reward":` + n(d.reward) + `,"collected":` + strconv.FormatBool(d.collected) + `}`
	}
	return s + "]}"
}
