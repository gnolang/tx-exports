package evidence

import (
	"strconv"
	"strings"
	"testing"
)

func sampleEnvelope() Envelope {
	return Envelope{
		Version:       EnvelopeVersion,
		CaseSlug:      "valencia-marathon-2026",
		ProtocolSlug:  "veda",
		Claim:         "Defending champion John Korir ran 2:02:24 in 2025 with clear 17C race-day forecast for Dec 6, 2026.",
		Verdict:       VerdictConfirmed,
		ConfidenceBps: 8500,
		Sources: []Source{
			{Title: "timeanddate Valencia forecast", URL: "https://www.timeanddate.com/weather/spain/valencia/ext"},
			{Title: "Valencia Marathon elite entry list", URL: "https://runninglookout.com/news/valencia-marathon-2026-final-entry-list"},
		},
		IssuedAt: "2026-11-30T04:00:00Z",
	}
}

func TestSealDeterminismFixedVectorAndTamperRejection(t *testing.T) {
	env := sampleEnvelope()
	// Cross-verified fixed SHA-256 vector (553 canonical bytes).
	const expectedFixedSeal = "f25805645e054b32816386c8722a0a3da7654bf9de9bb8d7f5420e33754c70fe"

	seal1, err := SealEnvelope(env)
	if err != nil {
		t.Fatalf("SealEnvelope failed: %v", err)
	}
	if seal1 != expectedFixedSeal {
		t.Fatalf("fixed vector mismatch: want %s got %s", expectedFixedSeal, seal1)
	}

	ok, got, err := VerifySeal(env, seal1)
	if err != nil || !ok || got != seal1 {
		t.Fatalf("VerifySeal should match: ok=%v got=%q err=%v", ok, got, err)
	}

	// Single-byte tamper in claim MUST fail verification.
	tampered := env
	tampered.Claim = env.Claim[:len(env.Claim)-1] + "!"
	ok, gotTampered, err := VerifySeal(tampered, seal1)
	if err != nil {
		t.Fatalf("unexpected error on tampered verify: %v", err)
	}
	if ok || gotTampered == seal1 {
		t.Fatalf("tampered claim must not match original seal")
	}

	// Single-bp tamper in confidence MUST fail verification.
	tamperedConf := env
	tamperedConf.ConfidenceBps = 8501
	ok, _, err = VerifySeal(tamperedConf, seal1)
	if err != nil || ok {
		t.Fatalf("tampered confidence must not match seal")
	}

	if _, _, err := VerifySeal(env, "not-a-hex-seal"); err != ErrInvalidSealFormat {
		t.Fatalf("expected ErrInvalidSealFormat, got %v", err)
	}
}

func TestNormalizationContractAndUTF8Validation(t *testing.T) {
	// Unnormalized outer whitespace must be rejected by ValidateEnvelope until normalized.
	untrimmed := sampleEnvelope()
	untrimmed.Claim = "  " + untrimmed.Claim + "  "
	if err := ValidateEnvelope(untrimmed); err != ErrUnnormalizedText {
		t.Fatalf("expected ErrUnnormalizedText, got %v", err)
	}
	norm := NormalizeEnvelope(untrimmed)
	if err := ValidateEnvelope(norm); err != nil {
		t.Fatalf("normalized envelope should pass, got %v", err)
	}

	// Valid multi-byte UTF-8 (CJK + emoji) must pass; malformed UTF-8 must fail.
	validCJK := sampleEnvelope()
	validCJK.Claim = "Veda 多链金库审计完成 ✅"
	if _, err := SealEnvelope(validCJK); err != nil {
		t.Fatalf("valid UTF-8 CJK claim should seal, got %v", err)
	}

	badUTF8Samples := []string{
		string([]byte{0xff, 0xfe}),                   // invalid lead bytes
		string([]byte{0xc0, 0xaf}),                   // overlong '/'
		string([]byte{0xed, 0xa0, 0x80}),             // UTF-16 high surrogate U+D800
		string([]byte{0xf4, 0x90, 0x80, 0x80}),       // > U+10FFFF
		string([]byte{'o', 'k', 0xe2, 0x82}),         // truncated 3-byte sequence
	}
	for i, bad := range badUTF8Samples {
		if IsValidUTF8(bad) {
			t.Fatalf("sample %d unexpectedly accepted as valid UTF-8", i)
		}
		env := sampleEnvelope()
		env.Claim = bad
		if _, err := SealEnvelope(env); err != ErrInvalidUTF8 {
			t.Fatalf("sample %d: expected ErrInvalidUTF8, got %v", i, err)
		}
	}
}

func TestParseSourcesSpecSupportsUpToEightAndLosslessFraming(t *testing.T) {
	// 1. Plain Title\tURL format up to 8 sources.
	var lines []string
	var srcList []Source
	for i := 1; i <= MaxSources; i++ {
		title := "Source " + strconv.Itoa(i)
		u := "https://example.org/doc/" + strconv.Itoa(i)
		lines = append(lines, title+"\t"+u)
		srcList = append(srcList, Source{Title: title, URL: u})
	}
	parsed, err := ParseSourcesSpec(strings.Join(lines, "\n"))
	if err != nil || len(parsed) != MaxSources {
		t.Fatalf("expected 8 parsed sources, got len=%d err=%v", len(parsed), err)
	}
	lines = append(lines, "Source 9\thttps://example.org/doc/9")
	if _, err := ParseSourcesSpec(strings.Join(lines, "\n")); err != ErrInvalidSources {
		t.Fatalf("expected ErrInvalidSources for 9 sources, got %v", err)
	}

	// 2. Lossless length-prefixed framing preserves embedded tabs & newlines across 1, 2, 3, 8 sources (M7).
	tricky3 := []Source{
		{Title: "Line 1\nLine 2\tTab-delimited", URL: "https://example.org/tricky/1"},
		{Title: "aegis-sources-v1|99:fake\tprefix", URL: "https://example.org/tricky/2"},
		{Title: "中文标题\n多行说明", URL: "https://example.org/tricky/3"},
	}
	encoded, err := EncodeSourcesSpec(tricky3)
	if err != nil {
		t.Fatalf("EncodeSourcesSpec failed: %v", err)
	}
	decoded, err := ParseSourcesSpec(encoded)
	if err != nil || len(decoded) != 3 {
		t.Fatalf("ParseSourcesSpec framed failed: len=%d err=%v", len(decoded), err)
	}
	for i := range tricky3 {
		if decoded[i].Title != tricky3[i].Title || decoded[i].URL != tricky3[i].URL {
			t.Fatalf("framed mismatch at %d: want %+v got %+v", i, tricky3[i], decoded[i])
		}
	}
	// Trailing garbage must be rejected.
	if _, err := ParseSourcesSpec(encoded + "extra"); err != ErrInvalidSourcesInput {
		t.Fatalf("expected ErrInvalidSourcesInput on trailing garbage, got %v", err)
	}
	// 1, 2, and 8 sources framed round-trip.
	for _, n := range []int{1, 2, 8} {
		encN, err := EncodeSourcesSpec(srcList[:n])
		if err != nil {
			t.Fatalf("EncodeSourcesSpec(%d) failed: %v", n, err)
		}
		decN, err := ParseSourcesSpec(encN)
		if err != nil || len(decN) != n {
			t.Fatalf("ParseSourcesSpec(%d) failed: len=%d err=%v", n, len(decN), err)
		}
	}
}

func TestLengthPrefixPreventsDelimiterAmbiguity(t *testing.T) {
	e1 := sampleEnvelope()
	e1.Sources = []Source{{Title: "a\nsrc_url_0=https://evil.example", URL: "https://good.example/1"}}

	e2 := sampleEnvelope()
	e2.Sources = []Source{{Title: "a", URL: "https://good.example/1"}}

	s1, err := SealEnvelope(e1)
	if err != nil {
		t.Fatalf("e1 seal failed: %v", err)
	}
	s2, err := SealEnvelope(e2)
	if err != nil {
		t.Fatalf("e2 seal failed: %v", err)
	}
	if s1 == s2 {
		t.Fatal("distinct structured fields must never produce identical seals")
	}
}

func TestRFC6962MerkleFrontierMatchesReferenceAcrossAllSizes(t *testing.T) {
	// Empty root MUST equal SHA256("") per RFC 6962 §2.1.
	emptyRef, err := CommitmentRoot(nil)
	if err != nil || emptyRef != emptyRFC6962Root {
		t.Fatalf("empty root mismatch: got %q err=%v", emptyRef, err)
	}

	frontier := NewMerkleFrontier()
	if frontier.Root() != emptyRFC6962Root || frontier.Count() != 0 {
		t.Fatalf("empty frontier mismatch: root=%s count=%d", frontier.Root(), frontier.Count())
	}
	if frontier.VersionedCommitment() != "rfc6962-v1:0:"+emptyRFC6962Root {
		t.Fatalf("unexpected empty versioned commitment: %s", frontier.VersionedCommitment())
	}

	// Verify exact equality between O(log N) MerkleFrontier and full recursive CommitmentRoot
	// for EVERY size from 1 through 33 (covering odd/even and power-of-two carries 1,2,4,8,16,32).
	seals := make([]string, 0, 33)
	for i := 1; i <= 33; i++ {
		env := sampleEnvelope()
		env.CaseSlug = "case-" + strconv.Itoa(i)
		seal, err := SealEnvelope(env)
		if err != nil {
			t.Fatalf("seal %d failed: %v", i, err)
		}
		seals = append(seals, seal)

		incRoot, err := frontier.Append(seal)
		if err != nil {
			t.Fatalf("frontier append %d failed: %v", i, err)
		}
		refRoot, err := CommitmentRoot(seals)
		if err != nil {
			t.Fatalf("reference root %d failed: %v", i, err)
		}
		if incRoot != refRoot {
			t.Fatalf("size %d root mismatch: frontier=%s reference=%s", i, incRoot, refRoot)
		}
		if frontier.Count() != uint64(i) {
			t.Fatalf("size %d count mismatch: %d", i, frontier.Count())
		}
	}

	// Verify RFC 6962 prevents duplicate-tail collision: [s1, s2, s3] != [s1, s2, s3, s3].
	r3, _ := CommitmentRoot(seals[:3])
	r4dup, _ := CommitmentRoot([]string{seals[0], seals[1], seals[2], seals[2]})
	if r3 == r4dup {
		t.Fatal("RFC 6962 root must distinguish [a,b,c] from [a,b,c,c]")
	}

	// Order sensitivity.
	r3Swap, _ := CommitmentRoot([]string{seals[1], seals[0], seals[2]})
	if r3 == r3Swap {
		t.Fatal("swapping leaf order must change merkle root")
	}

	if _, err := frontier.Append("bad"); err != ErrInvalidSealFormat {
		t.Fatalf("expected ErrInvalidSealFormat, got %v", err)
	}
}

func TestValuationWeightsAndVedaBenchmark(t *testing.T) {
	sumWeights := WeightTVLBps + WeightRevenueBps + WeightGrowthBps + WeightUsersBps +
		WeightRetentionBps + WeightAuditSecurityBps + WeightTokenomicsBps + WeightEcosystemBps
	if sumWeights != BpsScale {
		t.Fatalf("factor weights must sum to 10000, got %d", sumWeights)
	}

	vedaFactors := ValuationFactors{
		TVLBps:           9200,
		RevenueBps:       8600,
		GrowthBps:        8800,
		UsersBps:         8000,
		RetentionBps:     8400,
		AuditSecurityBps: 9000,
		TokenomicsBps:    7800,
		EcosystemBps:     8500,
	}
	baseFDV := int64(276317883)

	initial, err := ScoreProtocol(baseFDV, vedaFactors, 8500)
	if err != nil {
		t.Fatalf("ScoreProtocol failed: %v", err)
	}
	if initial.CompositeBps != 8624 || initial.ImpliedFDVUSD != 277428680 {
		t.Fatalf("unexpected Veda initial: comp=%d fdv=%d", initial.CompositeBps, initial.ImpliedFDVUSD)
	}

	replayed, err := ReplayValuation(baseFDV, vedaFactors, 8500, 8500, []EvidenceSignal{
		{Verdict: VerdictConfirmed, ConfidenceBps: 8500, SignalWeightBps: 10000},
	})
	if err != nil {
		t.Fatalf("ReplayValuation failed: %v", err)
	}
	if replayed.TGEProbBps != 9000 || replayed.DeltaTGEProbBps != 500 || replayed.ImpliedFDVUSD != 293748014 {
		t.Fatalf("unexpected Veda replayed: tge=%d delta=%d fdv=%d", replayed.TGEProbBps, replayed.DeltaTGEProbBps, replayed.ImpliedFDVUSD)
	}

	// Clamping and exact rollback check.
	clamped, err := ReplayValuation(baseFDV, vedaFactors, 9600, 9600, []EvidenceSignal{
		{Verdict: VerdictConfirmed, ConfidenceBps: 10000, SignalWeightBps: 10000},
	})
	if err != nil || clamped.TGEProbBps != MaxTGEProbBps {
		t.Fatalf("expected clamp to %d, got %d (err=%v)", MaxTGEProbBps, clamped.TGEProbBps, err)
	}
	restored, err := ReplayValuation(baseFDV, vedaFactors, 9600, 9600, nil)
	if err != nil || restored.TGEProbBps != 9600 {
		t.Fatalf("replay without disputed signal must restore exact 9600, got %d", restored.TGEProbBps)
	}
}

func TestSignedMathFloorAndMinInt64Formatters(t *testing.T) {
	// Near $1T USD without int64 overflow.
	if got := MulDivBps(MaxBaseFDVUSD, 12500); got != 1250000000000 {
		t.Fatalf("MulDivBps error: got %d", got)
	}
	// Exact mathematical floor for negative non-exact fractions: floor(-1 * 5000 / 10000) == -1.
	if got := MulDivBps(-1, 5000); got != -1 {
		t.Fatalf("expected floor(-0.5) == -1, got %d", got)
	}
	if got := MulDivBps(-10000, 5000); got != -5000 {
		t.Fatalf("expected floor(-5000.0) == -5000, got %d", got)
	}
	if got := MulDivBps(10001, -5000); got != -5001 {
		t.Fatalf("expected floor(-5000.5) == -5001, got %d", got)
	}

	// MinInt64 formatting must not overflow or lose the minus sign.
	const minInt64 int64 = -1 << 63
	if got := FormatUSD(minInt64); got != "-$9,223,372,036,854,775,808" {
		t.Fatalf("FormatUSD(MinInt64) mismatch: %s", got)
	}
	if got := FormatBpsPct(minInt64); got != "-92233720368547758.08%" {
		t.Fatalf("FormatBpsPct(MinInt64) mismatch: %s", got)
	}
	if FormatUSD(293748014) != "$293,748,014" {
		t.Fatalf("FormatUSD mismatch: %s", FormatUSD(293748014))
	}
	if FormatSignedUSD(-1200) != "-$1,200" || FormatSignedUSD(1200) != "+$1,200" {
		t.Fatalf("FormatSignedUSD mismatch: %s / %s", FormatSignedUSD(-1200), FormatSignedUSD(1200))
	}
	if FormatBpsPct(8505) != "85.05%" || FormatSignedBpsPct(500) != "+5.00%" {
		t.Fatalf("FormatBpsPct mismatch: %s / %s", FormatBpsPct(8505), FormatSignedBpsPct(500))
	}
	if EscapeJSON("a\"b\\c\nd") != `"a\"b\\c\nd"` {
		t.Fatalf("EscapeJSON mismatch: %s", EscapeJSON("a\"b\\c\nd"))
	}
}
