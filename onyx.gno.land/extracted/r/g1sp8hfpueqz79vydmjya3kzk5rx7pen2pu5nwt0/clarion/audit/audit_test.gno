package audit

import (
	"strings"
	"testing"
)

func TestRealFairdropDrawsPass(t *testing.T) {
	for _, p := range []string{fixtureFairdrop1, fixtureFairdrop3} {
		ok, why := CheckFairdropProof(p)
		if !ok {
			t.Fatalf("a real FairDrop draw should pass: %s", why)
		}
	}
}

func TestTamperedFairdropFails(t *testing.T) {
	// swap the first two recorded winners
	p := strings.Replace(fixtureFairdrop1, `"rank":1`, `"rank":X`, 1)
	p = strings.Replace(p, `"rank":2`, `"rank":1`, 1)
	p = strings.Replace(p, `"rank":X`, `"rank":2`, 1)
	if ok, _ := CheckFairdropProof(p); ok {
		t.Fatal("reordered winners must fail")
	}
	// change one revealed secret
	i := strings.Index(fixtureFairdrop1, `"secret":"`) + len(`"secret":"`)
	b := []byte(fixtureFairdrop1)
	if b[i] == 'a' {
		b[i] = 'b'
	} else {
		b[i] = 'a'
	}
	if ok, why := CheckFairdropProof(string(b)); ok || !strings.Contains(why, "seal") {
		t.Fatalf("a changed secret must fail on its seal, got %v %s", ok, why)
	}
	// change the stored seed
	q := strings.Replace(fixtureFairdrop1, `"seed":"6`, `"seed":"7`, 1)
	if ok, why := CheckFairdropProof(q); ok || !strings.Contains(why, "seed") {
		t.Fatalf("a changed seed must fail, got %s", why)
	}
}

func TestRealTavernRoundPasses(t *testing.T) {
	if ok, why := CheckTavern21Round(fixtureTavern5); !ok {
		t.Fatalf("a real Tavern21 round should pass: %s", why)
	}
}

func TestTamperedTavernFails(t *testing.T) {
	p := strings.Replace(fixtureTavern5, `"result":32`, `"result":17`, 1)
	if ok, why := CheckTavern21Round(p); ok || !strings.Contains(why, "landed on 32") {
		t.Fatalf("a changed spin must fail, got %v %s", ok, why)
	}
	q := strings.Replace(fixtureTavern5, `"commit":"c`, `"commit":"d`, 1)
	if ok, why := CheckTavern21Round(q); ok || !strings.Contains(why, "commitment") {
		t.Fatalf("a wrong commitment must fail, got %s", why)
	}
}

func TestGarbageIsAFailureNotAPass(t *testing.T) {
	for _, s := range []string{"", "{", `{"seed":"x"}`, `[1,2]`, `{"domain":1}`} {
		if ok, _ := CheckFairdropProof(s); ok {
			t.Fatalf("garbage passed: %q", s)
		}
		if ok, _ := CheckTavern21Round(s); ok {
			t.Fatalf("garbage passed: %q", s)
		}
	}
}

func TestUnrevealedRoundIsNotAudited(t *testing.T) {
	p := strings.Replace(fixtureTavern5, `"seed":"b6e12faee32b70ba46bdfa539870a822aa012de7dbd05c21de163201ee052e70"`, `"seed":null`, 1)
	defer func() {
		if r := recover(); r == nil || !strings.Contains(r.(string), "not revealed yet") {
			t.Fatalf("expected a not-revealed panic, got %v", r)
		}
	}()
	CheckTavern21Round(p)
}

func TestCertificationTracksLatestVerdictPerRound(t *testing.T) {
	tg := targets.Get(TargetTavern21).(*target)
	record(tg, "5", true, "ok", "g1x")
	record(tg, "5", true, "ok", "g1y") // re-audit same round
	if tg.Passed != 1 || tg.Audits != 2 || !Certified(TargetTavern21) {
		t.Fatal("re-auditing a round must not double count it")
	}
	record(tg, "6", false, "bad", "g1z")
	if Certified(TargetTavern21) {
		t.Fatal("one failed round removes certification")
	}
	rec, _ := GetTarget(TargetTavern21)
	if !strings.HasSuffix(rec, "|1|1|"+strings.Split(rec, "|")[6]+"|false") {
		t.Fatalf("bad record %s", rec)
	}
	page := Render("")
	if !strings.Contains(page, "failed an audit") || !strings.Contains(page, "Tavern21 team") {
		t.Fatalf("board should show the failure:\n%s", page)
	}
}

func TestJSONParser(t *testing.T) {
	v, err := parseJSON(`{"a":"x\"y\u0041","b":[1,-2,{"c":null}],"d":true}`)
	if err != nil {
		t.Fatal(err)
	}
	if s, _ := v.getStr("a"); s != `x"yA` {
		t.Fatalf("got %q", s)
	}
	arr, _ := v.getArr("b")
	if len(arr) != 3 || arr[1].s != "-2" {
		t.Fatal("array parse")
	}
	if _, err := parseJSON(`{"a":1} x`); err == nil {
		t.Fatal("trailing data must be rejected")
	}
}
