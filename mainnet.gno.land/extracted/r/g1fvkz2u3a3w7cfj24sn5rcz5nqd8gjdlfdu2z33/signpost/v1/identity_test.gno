package signpost

import (
	"chain"
	"strings"
	"testing"

	"gno.land/r/sys/users"
)

func TestIdentityRegistry(cur realm, t *testing.T) {
	reset()
	leon := chain.PackageAddress("signpost-test/leon")
	mallory := chain.PackageAddress("signpost-test/mallory")
	// Act as the registry's trusted name service, as r/sys/namereg does.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/sys/users/init"))
	if err := users.RegisterUser(cross(cur), "leonardo", leon); err != nil {
		t.Fatalf("registering a test username failed: %v", err)
	}

	// Someone else cannot take the handle, or a look-alike of it.
	testing.SetRealm(testing.NewUserRealm(mallory))
	for _, h := range []string{"leonardo", "leonard0", "ieonardo", "leon-ardo"} {
		r := revive(func() { Register(cross(cur), h, "") })
		if r == nil || !strings.Contains(r.(string), "belongs to someone else") {
			t.Errorf("mallory registering %q: want refusal, got %v", h, r)
		}
	}

	// The owner of the username can, and the page shows it as verified.
	testing.SetRealm(testing.NewUserRealm(leon))
	Register(cross(cur), "leonardo", "Leonardo")
	p, _ := ProfileOf("leonardo")
	if p.Username != "leonardo" {
		t.Errorf("Username = %q, want leonardo", p.Username)
	}
	if !strings.Contains(Render("leonardo"), "[@leonardo](/u/leonardo) ✓") {
		t.Error("page does not show the verified gno.land username")
	}

	// The page cannot be handed to someone who does not own the username.
	r := revive(func() { Transfer(cross(cur), mallory) })
	if r == nil {
		t.Error("transfer of a username-matched handle to another address should fail")
	}
}
