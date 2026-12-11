package nftplatform

import (
	"crypto/sha256"
	"testing"
)

func TestRenderDashboard(cur realm, t *testing.T) {
	resetContract(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mintAs(cur, t)
	testing.SetRealm(testing.NewUserRealm(testBob))
	mintAs(cur, t)

	testing.SetRealm(testing.NewUserRealm(testDeployer))
	CloseMinting(cross(cur))
	hash := sha256.Sum256([]byte("render-seed"))
	CommitSeed(cross(cur), hexEncode(hash[:]))
	RevealSeed(cross(cur), hexEncode([]byte("render-seed")))

	md := Render("")
	if !containsSubstring(md, "# Gno.land NFT Gambling") {
		t.Fatalf("render missing title")
	}
	if !containsSubstring(md, "Max supply: 10000") {
		t.Fatalf("render missing max supply")
	}
	if !containsSubstring(md, "Minted: 2") {
		t.Fatalf("render missing minted count")
	}
	if !containsSubstring(md, "Phase: RaffleDrawn") {
		t.Fatalf("render missing reveal phase")
	}
	if !containsSubstring(md, "Winning token IDs:") {
		t.Fatalf("render missing winning ids")
	}

	tokenMD := Render("1")
	if !containsSubstring(tokenMD, "Token #1") {
		t.Fatalf("render missing token detail header")
	}
}
