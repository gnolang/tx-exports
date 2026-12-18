package vinalize_host

import (
	"strings"
	"testing"

	"chain"

	vinalize "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

const (
	testUserString    = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	otherUserString   = "g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh"
	testQuestion      = "Will the linked host realm resolve this market?"
	testHeight        = int64(100)
	testUserRealmPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize_host"
)

func TestHostOpensMarketForAnotherRealm(cur realm, t *testing.T) {
	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(address(testUserString)))

	id := OpenMarket(cross(cur), testQuestion, testHeight+1, "balance", otherUserString, 1_000_000)
	if id == 0 {
		t.Fatal("host realm opened no market")
	}

	board := Markets()
	if !strings.Contains(board, testQuestion) {
		t.Fatalf("market board %s does not contain the hosted question", board)
	}
	if strings.Count(board, `"creator":`) == 0 {
		t.Fatalf("market board %s has no creator field", board)
	}
}

func TestHostSettlesMarketAfterClose(cur realm, t *testing.T) {
	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(address(testUserString)))
	testing.IssueCoins(address(testUserString), chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	id := OpenMarket(cross(cur), testQuestion, testHeight+1, "balance", testUserString, 1_000_000)

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5)))
	vinalize.Bet(cross(cur), id, true)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3)))
	vinalize.Bet(cross(cur), id, false)

	testing.SetHeight(testHeight + 1)
	SettleMarket(cross(cur), id)

	detail := Market(id)
	if !strings.Contains(detail, `"status":"resolved"`) {
		t.Fatalf("market detail %s is not resolved", detail)
	}
	if !strings.Contains(detail, `"outcome":"no"`) {
		t.Fatalf("market detail %s did not resolve below threshold", detail)
	}
	if !strings.Contains(detail, `"noPoolUgnot":"3"`) {
		t.Fatalf("market detail %s lost the losing pool", detail)
	}
}

func TestHostReadsFeedViews(cur realm, t *testing.T) {
	if _, _, _, ok := Price("BTC"); ok {
		t.Fatal("quiet feed reported a price")
	}
	if _, _, ok := Result("epl-2026-12-06-ars-che:home"); ok {
		t.Fatal("missing match reported as stored")
	}
}
