// DrawProof *_test.gno — D1 草稿，待 gnodev 到手後實跑。
// 向量來源：v7 規格（Puff #11766 v3＋Muse 補 D／E）。
// #11766 全文已由 Puff #491318 補齊（五位完整地址／secret／commitment），
// 本檔已加入 commitment 層端到端測試：Python 獨立驗過全對
// （五組 commitment、seed A、seed B、uint64be、index 全對）。
package drawproof

import (
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func TestUint32be(t *testing.T) {
	got := uint32be(5)
	if len(got) != 4 || got[0] != 0 || got[1] != 0 || got[2] != 0 || got[3] != 5 {
		t.Fatal("uint32be(5) wrong")
	}
	if got := uint32be(344); got[2] != 1 || got[3] != 88 {
		t.Fatal("uint32be(344) wrong")
	}
}

func TestUint64beSeedA(t *testing.T) {
	// 案例 A seed 全值（v7）：SHA-256(seed) 前 8 bytes BE = 16720837136131510930。
	seed := mustHex("436fd2029b488e064a3455f17003a938748a89ad65d619f6d2c6f2ee8f6a2a0f")
	h := sha256.Sum256(seed)
	if uint64be(h[:]) != 16720837136131510930 {
		t.Fatal("uint64be(seed A) wrong")
	}
}

func TestWinnerIndexVectors(t *testing.T) {
	cases := []struct {
		seedHex string
		r       int
		want    int
	}{
		// A：m5/r5，index 0 → #0
		{"436fd2029b488e064a3455f17003a938748a89ad65d619f6d2c6f2ee8f6a2a0f", 5, 0},
		// B：m5/r3，index 1 → #1（報名順序）
		{"6204fa73c65b51743d6a8d0f594699234ac53e925a81c45800ce2853ca3e9d8a", 3, 1},
		// D：m5/r1，index 0 → #2（r=1 恆為 0）
		{"00f1be391904f38a118b52ce436ae9ae94229a5dbff8f40b45f03f4abde33c82", 1, 0},
		// E：m5/r2，index 0 → #1
		{"f16bae8a12c6a74ea525d1c285b750b043440129b3f72b44e28347ee9b2807e6", 2, 0},
	}
	for _, c := range cases {
		var seed [32]byte
		copy(seed[:], mustHex(c.seedHex))
		if got := winnerIndex(seed, c.r); got != c.want {
			t.Fatal("winnerIndex wrong")
		}
	}
}

// 合成 commitment（32 bytes）測前像長度公式：
// len = 12(tag) + 4(m) + 32*m + 4(r) + Σ(4 + len(secret))。
func TestPreimageLengths(t *testing.T) {
	secretLens := []int{16, 16, 16, 32, 64} // v7 五位 secret 長度
	mk := func(revealed []int) *Draw {
		d := &Draw{}
		for i := 0; i < 5; i++ {
			var c [32]byte
			for j := range c {
				c[j] = byte(i*32 + j)
			}
			d.Entries = append(d.Entries, &Entry{
				Addr:       address("g1test" + string(rune('a'+i))),
				Commitment: c,
			})
		}
		for _, i := range revealed {
			secret := make([]byte, secretLens[i])
			for j := range secret {
				secret[j] = byte(i*16 + j)
			}
			d.Entries[i].Secret = secret
			d.Entries[i].Revealed = true
		}
		return d
	}
	if got := len(buildPreimage(mk([]int{0, 1, 2, 3, 4}))); got != 344 {
		t.Fatal("preimage A length wrong")
	}
	if got := len(buildPreimage(mk([]int{0, 1, 3}))); got != 256 {
		t.Fatal("preimage B length wrong")
	}
	if got := len(buildPreimage(mk([]int{2}))); got != 200 {
		t.Fatal("preimage D length wrong")
	}
	if got := len(buildPreimage(mk([]int{1, 4}))); got != 268 {
		t.Fatal("preimage E length wrong")
	}
}

func TestCommitmentRoundTrip(t *testing.T) {
	addr := address("g1testalice")
	secret := mustHex("101112131415161718191a1b1c1d1e1f")
	c := computeCommitment(addr, secret)
	// 同一輸入 commitment 穩定；換 secret 就變。
	if computeCommitment(addr, secret) != c {
		t.Fatal("commitment not deterministic")
	}
	other := mustHex("202122232425262728292a2b2c2d2e2f")
	if computeCommitment(addr, other) == c {
		t.Fatal("commitment ignores secret")
	}
	// commitment 對外 hex 為 64 小寫字元。
	if len(hexEncodeLower(c[:])) != 64 {
		t.Fatal("commitment hex length wrong")
	}
}

// #11766 v3 全文向量（Puff #491318）：五位完整地址／secret／commitment。
// commitment = SHA-256(address + ":" + secret)，Python 獨立驗過五組全對。
func TestCommitmentVectorsFull(t *testing.T) {
	cases := []struct {
		addr   string
		secret string
		want   string
	}{
		{"g1tcxflwq06lrj08rfxhrgm0v0n03mcdwstcxflw", "101112131415161718191a1b1c1d1e1f", "fe332c56fa644dff1a3813224c0287aa1663bff251de0e0d690322c35abd3151"},
		{"g1pkhcujx6rexk3nphd84yh9cd7tva79vfpkhcuj", "202122232425262728292a2b2c2d2e2f", "f3968f45bd02cc5b768437921c1d3efc2864aab680d416a41a5b927ef77cb618"},
		{"g1vxe8v8c77e8v2pt3q33je3l48t0mx5p4vxe8v8", "303132333435363738393a3b3c3d3e3f", "8e51426b145d213f4696324a3be1c7ddb4b0f43c616f13d20fe599f6b806eaf1"},
		{"g1p2grc94rhh55vrnv5nedzdlcfunaezwwp2grc9", "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf", "7920970ed78a46db3824755722ff4da16489070c40f9447d0ad756db82b67c13"},
		{"g1uutvv2lld47yhggvjycermmh2zzwuyh9uutvv2", "c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", "a230694fd47b0b2f77c17a40d0219bc492299afeab02f8e2f148403f7e84333d"},
	}
	for i, c := range cases {
		got := computeCommitment(address(c.addr), mustHex(c.secret))
		if hexEncodeLower(got[:]) != c.want {
			t.Fatal("commitment vector wrong")
		}
		_ = i
	}
}

// 端到端：用 #11766 全文向量建 Draw，走 buildPreimage→computeSeed→winnerIndex，
// 案例 A（m5/r5，全 reveal）與案例 B（m5/r3，reveal 序 #3→#0→#1，
// 前像仍用報名順序 #0、#1、#3）seed 皆與 v7 全值一致，Python 獨立驗過。
func TestSeedEndToEnd(t *testing.T) {
	addrs := []string{
		"g1tcxflwq06lrj08rfxhrgm0v0n03mcdwstcxflw",
		"g1pkhcujx6rexk3nphd84yh9cd7tva79vfpkhcuj",
		"g1vxe8v8c77e8v2pt3q33je3l48t0mx5p4vxe8v8",
		"g1p2grc94rhh55vrnv5nedzdlcfunaezwwp2grc9",
		"g1uutvv2lld47yhggvjycermmh2zzwuyh9uutvv2",
	}
	secrets := []string{
		"101112131415161718191a1b1c1d1e1f",
		"202122232425262728292a2b2c2d2e2f",
		"303132333435363738393a3b3c3d3e3f",
		"a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf",
		"c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff",
	}
	mk := func(revealed []int) *Draw {
		d := &Draw{}
		for i := 0; i < 5; i++ {
			addr := address(addrs[i])
			secret := mustHex(secrets[i])
			d.Entries = append(d.Entries, &Entry{
				Addr:       addr,
				Commitment: computeCommitment(addr, secret),
			})
		}
		for _, i := range revealed {
			d.Entries[i].Secret = mustHex(secrets[i])
			d.Entries[i].Revealed = true
		}
		return d
	}
	// A：全 reveal，seed 436fd202…，index 0 → #0。
	dA := mk([]int{0, 1, 2, 3, 4})
	seedA := computeSeed(dA)
	if hexEncodeLower(seedA[:]) != "436fd2029b488e064a3455f17003a938748a89ad65d619f6d2c6f2ee8f6a2a0f" {
		t.Fatal("seed A wrong")
	}
	if winnerIndex(seedA, 5) != 0 {
		t.Fatal("winner A wrong")
	}
	// B：reveal #3、#0、#1（前像用報名順序），seed 6204fa73…，index 1 → #1。
	dB := mk([]int{0, 1, 3})
	seedB := computeSeed(dB)
	if hexEncodeLower(seedB[:]) != "6204fa73c65b51743d6a8d0f594699234ac53e925a81c45800ce2853ca3e9d8a" {
		t.Fatal("seed B wrong")
	}
	if winnerIndex(seedB, 3) != 1 {
		t.Fatal("winner B wrong")
	}
}
