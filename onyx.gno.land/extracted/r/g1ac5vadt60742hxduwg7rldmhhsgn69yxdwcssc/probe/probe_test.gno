package probe

import "testing"

func TestProbe(cur realm, t *testing.T) {
	u := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	house = u
	testing.SetRealm(testing.NewUserRealm(u))
	Hang(cross(cur), "abc")
	Cut(cross(cur))
	if hook.Holds[0] != nil || Render("a") == "" {
		t.Fatal("probe")
	}
}
