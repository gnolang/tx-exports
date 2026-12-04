package stampbook

import (
	"strings"
	"testing"
	"time"
)

var (
	merchant = address("g1merchant000000000000000000000000000000")
	customer = address("g1customer000000000000000000000000000000")
	stranger = address("g1stranger000000000000000000000000000000")
)

const baseTime = int64(1700000000) // 2023-11-14T22:13:20Z

func setTime(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

func expectPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	// Crossing-call panics abort the realm; revive() captures them.
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func setupProgram(cur realm, t *testing.T, threshold, dailyCap int64) int64 {
	t.Helper()
	setTime(baseTime)
	testing.SetRealm(testing.NewUserRealm(merchant))
	return CreateProgram(cross(cur), "Siomay AA", "1 free portion", threshold, dailyCap, 365, 30)
}

func registerSecrets(cur realm, t *testing.T, programID int64, secrets ...string) {
	t.Helper()
	hashes := make([]string, len(secrets))
	for i, s := range secrets {
		hashes[i] = HashSecret(programID, s)
	}
	testing.SetRealm(testing.NewUserRealm(merchant))
	if n := RegisterCodes(cross(cur), programID, strings.Join(hashes, ","), 90); n != int64(len(secrets)) {
		t.Fatalf("registered %d, want %d", n, len(secrets))
	}
}

func TestCreateValidation(cur realm, t *testing.T) {
	setTime(baseTime)
	testing.SetRealm(testing.NewUserRealm(merchant))
	expectPanic(t, "empty name", func() { CreateProgram(cross(cur), "", "x", 9, 2, 365, 30) })
	expectPanic(t, "threshold too low", func() { CreateProgram(cross(cur), "x", "y", 1, 1, 365, 30) })
	expectPanic(t, "threshold too high", func() { CreateProgram(cross(cur), "x", "y", 51, 1, 365, 30) })
	expectPanic(t, "dailyCap above threshold", func() { CreateProgram(cross(cur), "x", "y", 9, 10, 365, 30) })
	expectPanic(t, "programDays zero", func() { CreateProgram(cross(cur), "x", "y", 9, 2, 0, 30) })
	id := CreateProgram(cross(cur), "Siomay AA", "1 free portion", 9, 2, 365, 30)
	if !strings.Contains(GetProgram(id), "Siomay AA") {
		t.Fatalf("GetProgram missing name: %s", GetProgram(id))
	}
}

func TestHappyPathVoucherAndRedeem(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 3, 3)
	registerSecrets(cur, t, id, "s1", "s2", "s3")
	testing.SetRealm(testing.NewUserRealm(customer))
	if p, v := ClaimStamp(cross(cur), id, "s1"); p != 1 || v != 0 {
		t.Fatalf("claim1 = (%d,%d)", p, v)
	}
	if p, v := ClaimStamp(cross(cur), id, "s2"); p != 2 || v != 0 {
		t.Fatalf("claim2 = (%d,%d)", p, v)
	}
	p, v := ClaimStamp(cross(cur), id, "s3")
	if p != 0 || v == 0 {
		t.Fatalf("claim3 = (%d,%d), want progress reset and voucher", p, v)
	}
	if got := GetProgress(id, customer); got != 0 {
		t.Fatalf("progress after voucher = %d", got)
	}
	if !strings.Contains(GetVoucher(v), customer.String()) {
		t.Fatalf("voucher owner mismatch: %s", GetVoucher(v))
	}
	testing.SetRealm(testing.NewUserRealm(merchant))
	RedeemVoucher(cross(cur), v)
	if !strings.HasSuffix(GetVoucher(v), "|true") {
		t.Fatalf("voucher not redeemed: %s", GetVoucher(v))
	}
	expectPanic(t, "double redeem", func() { RedeemVoucher(cross(cur), v) })
}

func TestReplayAndWrongSecret(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 9, 9)
	registerSecrets(cur, t, id, "only-code")
	testing.SetRealm(testing.NewUserRealm(customer))
	ClaimStamp(cross(cur), id, "only-code")
	expectPanic(t, "replay", func() { ClaimStamp(cross(cur), id, "only-code") })
	expectPanic(t, "wrong secret", func() { ClaimStamp(cross(cur), id, "nope") })
	if got := GetProgress(id, customer); got != 1 {
		t.Fatalf("progress = %d, want 1", got)
	}
}

func TestUnauthorized(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 2, 2)
	registerSecrets(cur, t, id, "a1", "a2")
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, "pause by stranger", func() { PauseProgram(cross(cur), id) })
	expectPanic(t, "register by stranger", func() {
		RegisterCodes(cross(cur), id, HashSecret(id, "zz"), 90)
	})
	testing.SetRealm(testing.NewUserRealm(customer))
	ClaimStamp(cross(cur), id, "a1")
	_, v := ClaimStamp(cross(cur), id, "a2")
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, "redeem by stranger", func() { RedeemVoucher(cross(cur), v) })
	testing.SetRealm(testing.NewUserRealm(customer))
	expectPanic(t, "redeem by owner not merchant", func() { RedeemVoucher(cross(cur), v) })
}

func TestDuplicateAndMalformedHashes(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 9, 9)
	registerSecrets(cur, t, id, "dup")
	testing.SetRealm(testing.NewUserRealm(merchant))
	expectPanic(t, "duplicate hash", func() {
		RegisterCodes(cross(cur), id, HashSecret(id, "dup"), 90)
	})
	h := HashSecret(id, "fresh")
	expectPanic(t, "duplicate in batch", func() {
		RegisterCodes(cross(cur), id, h+","+h, 90)
	})
	expectPanic(t, "malformed hash", func() {
		RegisterCodes(cross(cur), id, "not-hex", 90)
	})
	expectPanic(t, "uppercase hash", func() {
		RegisterCodes(cross(cur), id, strings.ToUpper(h), 90)
	})
}

func TestPausedAndMerchantSelfClaim(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 9, 9)
	registerSecrets(cur, t, id, "p1")
	testing.SetRealm(testing.NewUserRealm(merchant))
	expectPanic(t, "merchant self-claim", func() { ClaimStamp(cross(cur), id, "p1") })
	PauseProgram(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(customer))
	expectPanic(t, "claim while paused", func() { ClaimStamp(cross(cur), id, "p1") })
	testing.SetRealm(testing.NewUserRealm(merchant))
	expectPanic(t, "register while paused", func() {
		RegisterCodes(cross(cur), id, HashSecret(id, "p2"), 90)
	})
	ResumeProgram(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(customer))
	if p, _ := ClaimStamp(cross(cur), id, "p1"); p != 1 {
		t.Fatalf("claim after resume progress = %d", p)
	}
}

func TestDailyCapDoesNotBurnCode(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 9, 1)
	registerSecrets(cur, t, id, "d1", "d2")
	testing.SetRealm(testing.NewUserRealm(customer))
	ClaimStamp(cross(cur), id, "d1")
	expectPanic(t, "daily cap", func() { ClaimStamp(cross(cur), id, "d2") })
	setTime(baseTime + secondsPerDay)
	if p, _ := ClaimStamp(cross(cur), id, "d2"); p != 2 {
		t.Fatalf("next-day claim progress = %d, want 2 (code not burned)", p)
	}
}

func TestExpiry(cur realm, t *testing.T) {
	setTime(baseTime)
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreateProgram(cross(cur), "Short", "reward", 2, 2, 10, 5)
	registerSecrets(cur, t, id, "e1", "e2")
	testing.SetRealm(testing.NewUserRealm(customer))
	ClaimStamp(cross(cur), id, "e1")
	_, v := ClaimStamp(cross(cur), id, "e2")
	// Voucher expires after 5 days.
	setTime(baseTime + 6*secondsPerDay)
	testing.SetRealm(testing.NewUserRealm(merchant))
	expectPanic(t, "expired voucher", func() { RedeemVoucher(cross(cur), v) })
	// Program expires after 10 days.
	setTime(baseTime + 11*secondsPerDay)
	testing.SetRealm(testing.NewUserRealm(customer))
	expectPanic(t, "expired program claim", func() { ClaimStamp(cross(cur), id, "e1") })
}

func TestCodeExpiry(cur realm, t *testing.T) {
	id := setupProgram(cur, t, 9, 9)
	testing.SetRealm(testing.NewUserRealm(merchant))
	RegisterCodes(cross(cur), id, HashSecret(id, "short-lived"), 1)
	setTime(baseTime + 2*secondsPerDay)
	testing.SetRealm(testing.NewUserRealm(customer))
	expectPanic(t, "expired code", func() { ClaimStamp(cross(cur), id, "short-lived") })
}

func TestRenderEscapesAndShowsProgress(cur realm, t *testing.T) {
	setTime(baseTime)
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreateProgram(cross(cur), "Bad [link](x) | <script>", "free *portion*", 9, 9, 365, 30)
	registerSecrets(cur, t, id, "r1")
	testing.SetRealm(testing.NewUserRealm(customer))
	ClaimStamp(cross(cur), id, "r1")
	index := Render("")
	if strings.Contains(index, "[link](x)") || strings.Contains(index, "<script>") {
		t.Fatalf("index render not escaped:\n%s", index)
	}
	if !strings.Contains(index, "\\[link\\]") {
		t.Fatalf("index render missing escaped name:\n%s", index)
	}
	card := Render("customer/" + customer.String())
	if !strings.Contains(card, "1/9 stamps") {
		t.Fatalf("customer render missing progress:\n%s", card)
	}
	if !strings.Contains(Render("program/999999"), "Unknown program") {
		t.Fatal("unknown program render")
	}
}

func TestHashSecretVector(t *testing.T) {
	// Verified against scripts/generate_codes.py:
	// sha256("stampbook:1:demo-secret-1") hex.
	want := "0211cf22941bcad2ca42bb75da16bdafbcb3c7b638488674d6f28bcddb992ddf"
	if got := HashSecret(1, "demo-secret-1"); got != want {
		t.Fatalf("HashSecret vector = %s, want %s", got, want)
	}
}
