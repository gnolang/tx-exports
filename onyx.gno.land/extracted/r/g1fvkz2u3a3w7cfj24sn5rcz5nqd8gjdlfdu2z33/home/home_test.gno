package home

import (
	"chain"
	"strings"
	"testing"

	"gno.land/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1"
)

func TestHomeShowsOwnersCard(cur realm, t *testing.T) {
	owner = chain.PackageAddress("signpost-test/home-owner")
	if !strings.Contains(Render(""), "has no Signpost page yet") {
		t.Fatal("home without a page should say so")
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	signpost.Register(cross(cur), "homey", "Homey")
	signpost.AddLink(cross(cur), "Blog", "https://example.com")

	got := Render("")
	for _, want := range []string{
		"data:image/svg+xml",                 // the card is drawn
		"$help&func=Cheer&handle=homey",      // actions are present...
		"/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1$help&func=Tip", // ...and target Signpost, not this realm
		"Open @homey on Signpost",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("home page is missing %q", want)
		}
	}
}
