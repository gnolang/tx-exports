package imara

import "testing"

func TestWeb_redemption_plan_matches_TypeScript_cases(cur realm, t *testing.T) {
	cases := [][5]uint64{
		// requested, price, actual, gross, fee
		{20000000, 100000000, 20000000, 20000000, 100000},
		{49000000, 100000000, 0, 0, 0},
		{50250000, 100000000, 50250000, 50250000, 251250},
		{1000000, 50000000, 1000000, 2000000, 10000},
	}
	for _, c := range cases {
		fixture(cross(cur))
		testing.SetRealm(testing.NewUserRealm(alice))
		fundNative(1000000000)
		OpenTrove(cross(cur), 300000000)
		testing.SetRealm(testing.NewUserRealm(bob))
		fundNative(100000000)
		OpenTrove(cross(cur), 50000000)
		steps, count, actual, gross := redemptionPlan(c[0], c[1])
		if actual != c[2] || gross != c[3] || mulDivUp(gross, RedemptionFeeBps, 10000) != c[4] {
			t.Fatal("redemption preview differs from shared TypeScript case")
		}
		if count > 0 && ((c[1] == 50000000 && steps[0].Owner != alice) || (c[1] == 100000000 && steps[0].Owner != bob)) {
			t.Fatal("redemption preview touched wrong trove")
		}
	}
}
