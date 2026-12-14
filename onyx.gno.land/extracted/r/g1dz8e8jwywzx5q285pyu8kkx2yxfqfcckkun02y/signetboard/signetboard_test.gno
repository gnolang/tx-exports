package signetboard

import (
	"chain"
	"strings"
	"testing"

	"gno.land/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet"
)

const (
	sbRPIDHash = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df79"
	sbOrigin   = "https://signet.gno.land"

	sbK1PubX = "658c02311cba0ce4f5e0d89306cca67dbf21b6f69aa9ef511f2529eca19f4acd"
	sbK1PubY = "030f0014a3fe18c017b5b61320070a6fc06be3bbaba3749545d44f6117c3a384"
	sbK1Cred = "74650048f94ca81a185a47f91c1ee5ff763ddd2da4f3184ea6e5d5a2bc265e60"

	sbK2PubX = "1c82d9198434674bf39b5e819d8df2dcb337d435fceaabec699b60286460218e"
	sbK2PubY = "5438be798d7533f8e085e19e8f7022b17bf1ddadbf96fa3c91d08ce9fffde888"
	sbK2Cred = "8c7a3d63025e18bbed33a2d7061c7556ca5ccb81e887f8909c535ba8708f99a9"

	sbPost0AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001"
	sbPost0CD  = `{"type":"webauthn.get","challenge":"_Es1RAj2ZKqagIJqpsIN44zP12FU1Qq-M0CmW5ahjWE","origin":"https://signet.gno.land","crossOrigin":false}`
	sbPost0Sig = "3044022064dca8bcc19852523d1d06419dd640256ef8bd5b9faa500d1d7d903031d6e5560220775dbc04107f593752701cb7597d8a03f677682f39f2cb70084e058e3fd2f6a3"

	sbTip0AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001"
	sbTip0CD  = `{"type":"webauthn.get","challenge":"s_BCPrRJIJOmjL4SEZ8IcCqAu3G47b_1qeuvYt8En0U","origin":"https://signet.gno.land","crossOrigin":false}`
	sbTip0Sig = "304402202ab27bfd1602cedf19cd4ca4bf13ca48cdbaff8f96a55bc94da68aeaf6d8c02a02207c2c8a1edd393839d5ba25f9591beedb374121c7573b892d39ee7f891db0e489"
)

func TestSignetBoardCrossRealmPostAndTip(cur realm, t *testing.T) {
	ctx := testing.GetContext()
	ctx.ChainID = "gnoland-1"
	ctx.Height = 200
	testing.SetContext(ctx)

	// 1. Register signetboard as a composable ActionTarget on r/signet
	RegisterWithSignet(cur)

	// 2. Create two Passkey Smart Accounts ("guild1" and "guild2")
	g1AddrStr := signet.CreateAccount(cross(cur), "guild1", sbK1Cred, sbK1PubX, sbK1PubY, sbRPIDHash, sbOrigin, "Guild1 Phone", true, 0, 0, false)
	g2AddrStr := signet.CreateAccount(cross(cur), "guild2", sbK2Cred, sbK2PubX, sbK2PubY, sbRPIDHash, sbOrigin, "Guild2 Laptop", true, 0, 0, false)
	g1Addr := signet.AccountAddress("guild1")
	g2Addr := signet.AccountAddress("guild2")
	if g1AddrStr == g2AddrStr {
		t.Fatalf("duplicate sub-addresses")
	}

	// Fund guild2 with 1 GNOT
	testing.IssueCoins(g2Addr, chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))

	// 3. guild1 posts a hardware-attested note via signet.ExecuteAction (cross(cur.Sub("guild1")))
	res1 := signet.ExecuteAction(
		cross(cur), "guild1", "k1", "signetboard", "POST",
		"Hello from TouchID on Gno.land!", 0,
		sbPost0AD, sbPost0CD, sbPost0Sig, 0, 0, 5000,
	)
	if res1 != "posted:1" {
		t.Fatalf("expected posted:1, got %s", res1)
	}
	if NoteCount() != 1 {
		t.Fatalf("expected 1 note, got %d", NoteCount())
	}
	if notes[0].AuthorAddr != g1Addr || notes[0].SignetAccountID != "guild1" || !notes[0].HardwareAttested {
		t.Fatalf("unexpected note metadata: %+v", notes[0])
	}

	// 4. guild2 tips note #1 with 100_000 ugnot (0.1 GNOT) via 1-tap TouchID ExecuteAction!
	res2 := signet.ExecuteAction(
		cross(cur), "guild2", "k1", "signetboard", "TIP",
		"1|100000", 100_000,
		sbTip0AD, sbTip0CD, sbTip0Sig, 0, 0, 5000,
	)
	if res2 != "tipped:1:100000" {
		t.Fatalf("expected tipped:1:100000, got %s", res2)
	}
	if got := signet.AccountBalance("guild1"); got != 100_000 {
		t.Fatalf("guild1 expected 100000 ugnot tip in its isolated cur.Sub() vault, got %d", got)
	}
	if got := signet.AccountBalance("guild2"); got != 900_000 {
		t.Fatalf("guild2 expected 900000 remaining, got %d", got)
	}
	if notes[0].TipsUgnot != 100_000 || notes[0].TipCount != 1 {
		t.Fatalf("note tip counters mismatch: %+v", notes[0])
	}

	// 5. Verify native gnoweb Render() & GetNotesJSON()
	md := Render("")
	if !strings.Contains(md, "PASSKEY HARDWARE-ATTESTED") || !strings.Contains(md, "Hello from TouchID on Gno.land!") {
		t.Fatalf("Render('') missing attested post")
	}
	if j := GetNotesJSON(); !strings.Contains(j, `"totalTipsUgnot":100000`) {
		t.Fatalf("GetNotesJSON unexpected output: %s", j)
	}
}
