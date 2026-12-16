package sealedballot

import (
	"errors"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
)

const testDomain = "gno.land/r/test/council"

func mustCommitment(t *testing.T, domain, pollID string, voter address, choice int, salt string) string {
	t.Helper()
	h, err := ComputeCommitment(domain, pollID, voter, choice, salt)
	if err != nil {
		t.Fatalf("ComputeCommitment unexpected error: %v", err)
	}
	return h
}

func assertErr(t *testing.T, got, want error) {
	t.Helper()
	if !errors.Is(got, want) {
		t.Fatalf("error = %v, want %v", got, want)
	}
}

func assertPanicsErr(t *testing.T, want error, fn func()) {
	t.Helper()
	var recovered any
	func() {
		defer func() {
			recovered = recover()
		}()
		fn()
	}()
	if recovered == nil {
		t.Fatalf("expected panic %v, got none", want)
	}
	err, ok := recovered.(error)
	if !ok || !errors.Is(err, want) {
		t.Fatalf("panic = %v, want error %v", recovered, want)
	}
}

func defaultPollConfig() PollConfig {
	return PollConfig{
		Title:           "Lunch Vote",
		Description:     "Pick Friday lunch",
		Options:         []string{"Tacos", "Ramen", "Salad"},
		StartHeight:     100,
		CommitEndHeight: 110,
		RevealEndHeight: 120,
		Quorum:          2,
	}
}

func TestComputeCommitmentDeterminismAndBinding(t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	h1 := mustCommitment(t, testDomain, "poll1", alice, 0, "secret-salt-01")
	h2 := mustCommitment(t, testDomain, "poll1", alice, 0, "secret-salt-01")
	if h1 != h2 {
		t.Fatalf("commitment not deterministic: %q != %q", h1, h2)
	}
	if err := ValidateHexHash(h1); err != nil {
		t.Fatalf("computed hash failed ValidateHexHash: %v", err)
	}

	// Changing any single input must produce a distinct commitment.
	variants := []struct {
		name string
		hash string
	}{
		{"domain", mustCommitment(t, "gno.land/r/test/other", "poll1", alice, 0, "secret-salt-01")},
		{"pollID", mustCommitment(t, testDomain, "poll2", alice, 0, "secret-salt-01")},
		{"voter", mustCommitment(t, testDomain, "poll1", bob, 0, "secret-salt-01")},
		{"choice", mustCommitment(t, testDomain, "poll1", alice, 1, "secret-salt-01")},
		{"salt", mustCommitment(t, testDomain, "poll1", alice, 0, "other-salt-002")},
	}
	for _, v := range variants {
		if v.hash == h1 {
			t.Fatalf("changing %s produced identical hash", v.name)
		}
	}

	// Length-prefixing prevents boundary/delimiter collisions (e.g. ':' or '\x00').
	splitA := mustCommitment(t, "dom:a", "b", alice, 1, "salt-1234")
	splitB := mustCommitment(t, "dom", "a:b", alice, 1, "salt-1234")
	if splitA == splitB {
		t.Fatalf("delimiter collision between domain and pollID")
	}

	nulA := mustCommitment(t, "dom\x00a", "b", alice, 1, "salt\x001234")
	nulB := mustCommitment(t, "dom", "a\x00b", alice, 1, "salt1234")
	if nulA == nulB {
		t.Fatalf("NUL-byte collision across length-prefixed fields")
	}

	// Invalid input guards.
	if _, err := ComputeCommitment("poll", "poll1", address("invalid"), 0, "valid-salt"); !errors.Is(err, ErrInvalidVoter) {
		t.Fatalf("invalid voter err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, -1, "valid-salt"); !errors.Is(err, ErrInvalidChoice) {
		t.Fatalf("negative choice err = %v", err)
	}
}

func TestDomainSaltAndEncodingBounds(t *testing.T) {
	alice := testutils.TestAddress("alice")

	// Domain validation in NewEngine and ComputeCommitment must match.
	badDomains := []string{
		"",
		"   \t\n ",
		" " + testDomain,
		testDomain + " ",
		strings.Repeat("d", MaxDomainLen+1),
	}
	for _, d := range badDomains {
		assertPanicsErr(t, ErrInvalidDomain, func() { NewEngine(d) })
		_, err := ComputeCommitment(d, "poll1", alice, 0, "valid-salt")
		assertErr(t, err, ErrInvalidDomain)
	}

	// Exact MaxDomainLen succeeds in both NewEngine and ComputeCommitment.
	maxDom := strings.Repeat("d", MaxDomainLen)
	eng := NewEngine(maxDom)
	if eng.Domain() != maxDom {
		t.Fatalf("Domain() mismatch at MaxDomainLen")
	}
	if _, err := ComputeCommitment(maxDom, "poll1", alice, 0, "valid-salt"); err != nil {
		t.Fatalf("ComputeCommitment at MaxDomainLen failed: %v", err)
	}

	// PollID length boundaries.
	maxPID := strings.Repeat("p", MaxPollIDLen)
	if _, err := ComputeCommitment(testDomain, maxPID, alice, 0, "valid-salt"); err != nil {
		t.Fatalf("ComputeCommitment at MaxPollIDLen failed: %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "", alice, 0, "valid-salt"); !errors.Is(err, ErrInvalidPollID) {
		t.Fatalf("empty pollID err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, strings.Repeat("p", MaxPollIDLen+1), alice, 0, "valid-salt"); !errors.Is(err, ErrInvalidPollID) {
		t.Fatalf("oversized pollID err = %v", err)
	}

	// Salt validation: empty, whitespace-only, short, exact bounds, oversized.
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, ""); !errors.Is(err, ErrEmptySalt) {
		t.Fatalf("empty salt err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, strings.Repeat(" ", MinSaltLen)); !errors.Is(err, ErrEmptySalt) {
		t.Fatalf("whitespace-only salt err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, strings.Repeat("s", MinSaltLen-1)); !errors.Is(err, ErrInvalidSalt) {
		t.Fatalf("short salt err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, strings.Repeat("s", MaxSaltLen+1)); !errors.Is(err, ErrInvalidSalt) {
		t.Fatalf("oversized salt err = %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, strings.Repeat("s", MinSaltLen)); err != nil {
		t.Fatalf("MinSaltLen salt failed: %v", err)
	}
	if _, err := ComputeCommitment(testDomain, "poll1", alice, 0, strings.Repeat("s", MaxSaltLen)); err != nil {
		t.Fatalf("MaxSaltLen salt failed: %v", err)
	}
}

func TestValidateHexHash(t *testing.T) {
	valid := strings.Repeat("a0", 32)
	if err := ValidateHexHash(valid); err != nil {
		t.Fatalf("valid hash rejected: %v", err)
	}

	invalid := []string{
		"",
		strings.Repeat("a", 63),
		strings.Repeat("a", 65),
		strings.Repeat("A", 64),
		strings.Repeat("g", 64),
		strings.Repeat("0", 63) + " ",
		strings.Repeat("0", 63) + "\x00",
		strings.Repeat("é", 32),       // 64 bytes, multi-byte UTF-8
		strings.Repeat("0", 62) + "é", // 64 bytes ending with 2-byte UTF-8
	}
	for _, h := range invalid {
		if err := ValidateHexHash(h); !errors.Is(err, ErrInvalidCommitHash) {
			t.Fatalf("ValidateHexHash(%q) = %v, want %v", h, err, ErrInvalidCommitHash)
		}
	}
}

func TestCreatePollValidationAndBoundaries(t *testing.T) {
	eng := NewEngine(testDomain)
	creator := testutils.TestAddress("creator")

	// Invalid creator & negative currentHeight.
	_, err := eng.CreatePoll(address("bad"), 90, defaultPollConfig())
	assertErr(t, err, ErrInvalidVoter)

	_, err = eng.CreatePoll(creator, -1, defaultPollConfig())
	assertErr(t, err, ErrInvalidHeight)

	// Negative StartHeight rejected even when currentHeight == 0.
	negStart := defaultPollConfig()
	negStart.StartHeight = -1
	_, err = eng.CreatePoll(creator, 0, negStart)
	assertErr(t, err, ErrInvalidPollConfig)

	tooMany := make([]string, MaxOptions+1)
	for i := range tooMany {
		tooMany[i] = "opt-" + strconv.Itoa(i)
	}

	badConfigs := []struct {
		name string
		mod  func(*PollConfig)
	}{
		{"blank title", func(c *PollConfig) { c.Title = "  \t " }},
		{"oversized title", func(c *PollConfig) { c.Title = strings.Repeat("t", MaxTitleLen+1) }},
		{"oversized description", func(c *PollConfig) { c.Description = strings.Repeat("d", MaxDescriptionLen+1) }},
		{"one option", func(c *PollConfig) { c.Options = []string{"Only"} }},
		{"too many options", func(c *PollConfig) { c.Options = tooMany }},
		{"empty option", func(c *PollConfig) { c.Options = []string{"Yes", "   "} }},
		{"oversized option", func(c *PollConfig) { c.Options = []string{"Yes", strings.Repeat("o", MaxOptionLen+1)} }},
		{"duplicate option", func(c *PollConfig) { c.Options = []string{"Yes", " Yes "} }},
		{"start in past", func(c *PollConfig) { c.StartHeight = 89 }},
		{"commit end <= start", func(c *PollConfig) { c.CommitEndHeight = c.StartHeight }},
		{"reveal end <= commit end", func(c *PollConfig) { c.RevealEndHeight = c.CommitEndHeight }},
	}

	for _, tc := range badConfigs {
		cfg := defaultPollConfig()
		tc.mod(&cfg)
		if _, err := eng.CreatePoll(creator, 90, cfg); !errors.Is(err, ErrInvalidPollConfig) {
			t.Fatalf("%s: err = %v, want %v", tc.name, err, ErrInvalidPollConfig)
		}
	}

	if eng.PollCount() != 0 {
		t.Fatalf("PollCount() = %d, want 0", eng.PollCount())
	}

	// Exact max limits succeed.
	maxOpts := make([]string, MaxOptions)
	for i := range maxOpts {
		maxOpts[i] = "opt-" + strconv.Itoa(i)
	}
	maxCfg := PollConfig{
		Title:           strings.Repeat("t", MaxTitleLen),
		Description:     strings.Repeat("d", MaxDescriptionLen),
		Options:         maxOpts,
		StartHeight:     0,
		CommitEndHeight: 10,
		RevealEndHeight: 20,
	}
	maxCfg.Options[0] = strings.Repeat("o", MaxOptionLen)
	if _, err := eng.CreatePoll(creator, 0, maxCfg); err != nil {
		t.Fatalf("CreatePoll at exact max bounds failed: %v", err)
	}

	// Sequence ID overflow returns ErrPollIDOverflow without panicking.
	eng.nextID = ^seqid.ID(0)
	_, err = eng.CreatePoll(creator, 0, maxCfg)
	assertErr(t, err, ErrPollIDOverflow)
}

func TestPhaseBoundariesInvalidHeightsAndUnknownPollIDs(t *testing.T) {
	eng := NewEngine(testDomain)
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	pollID, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatalf("CreatePoll failed: %v", err)
	}

	hAlice := mustCommitment(t, testDomain, pollID, alice, 1, "alice-salt")
	hBob := mustCommitment(t, testDomain, pollID, bob, 2, "bob-salt-1")

	// Negative heights rejected across all height-taking methods.
	_, err = eng.Phase(pollID, -1)
	assertErr(t, err, ErrInvalidHeight)
	assertErr(t, eng.Commit(pollID, alice, -1, hAlice), ErrInvalidHeight)
	assertErr(t, eng.Reveal(pollID, alice, -1, 1, "alice-salt"), ErrInvalidHeight)
	_, err = eng.Finalize(pollID, -1)
	assertErr(t, err, ErrInvalidHeight)

	// Unknown / empty / oversized / non-canonical cford32 poll IDs.
	badIDs := []string{"", "nonexistent", "000000l", strings.Repeat("a", MaxPollIDLen+1)}
	for _, badID := range badIDs {
		_, err := eng.Phase(badID, 100)
		assertErr(t, err, ErrPollNotFound)
		assertErr(t, eng.Commit(badID, alice, 100, hAlice), ErrPollNotFound)
		assertErr(t, eng.Reveal(badID, alice, 110, 1, "alice-salt"), ErrPollNotFound)
		_, err = eng.Finalize(badID, 120)
		assertErr(t, err, ErrPollNotFound)
		if _, ok := eng.GetPoll(badID); ok {
			t.Fatalf("GetPoll(%q) = true, want false", badID)
		}
		if eng.HasCommitted(badID, alice) || eng.HasRevealed(badID, alice) {
			t.Fatalf("HasCommitted/HasRevealed(%q) = true, want false", badID)
		}
	}

	// Pending: height 99 (< StartHeight 100).
	ph, err := eng.Phase(pollID, 99)
	if err != nil || ph != PhasePending {
		t.Fatalf("height 99 phase = (%v, %v), want PhasePending", ph, err)
	}
	assertErr(t, eng.Commit(pollID, alice, 99, hAlice), ErrWrongPhase)
	assertErr(t, eng.Reveal(pollID, alice, 99, 1, "alice-salt"), ErrWrongPhase)
	_, err = eng.Finalize(pollID, 99)
	assertErr(t, err, ErrWrongPhase)

	// Commit start: height 100.
	ph, _ = eng.Phase(pollID, 100)
	if ph != PhaseCommit {
		t.Fatalf("height 100 phase = %v, want PhaseCommit", ph)
	}
	if err := eng.Commit(pollID, alice, 100, hAlice); err != nil {
		t.Fatalf("commit at StartHeight failed: %v", err)
	}

	// Commit last valid block: height 109 (CommitEndHeight - 1).
	ph, _ = eng.Phase(pollID, 109)
	if ph != PhaseCommit {
		t.Fatalf("height 109 phase = %v, want PhaseCommit", ph)
	}
	assertErr(t, eng.Reveal(pollID, alice, 109, 1, "alice-salt"), ErrWrongPhase)
	if err := eng.Commit(pollID, bob, 109, hBob); err != nil {
		t.Fatalf("commit at CommitEndHeight-1 failed: %v", err)
	}

	// Reveal start: height 110 (CommitEndHeight).
	ph, _ = eng.Phase(pollID, 110)
	if ph != PhaseReveal {
		t.Fatalf("height 110 phase = %v, want PhaseReveal", ph)
	}
	carol := testutils.TestAddress("carol")
	hCarol := mustCommitment(t, testDomain, pollID, carol, 0, "carol-salt")
	assertErr(t, eng.Commit(pollID, carol, 110, hCarol), ErrWrongPhase)
	if err := eng.Reveal(pollID, alice, 110, 1, "alice-salt"); err != nil {
		t.Fatalf("reveal at CommitEndHeight failed: %v", err)
	}

	// Reveal last valid block: height 119 (RevealEndHeight - 1).
	ph, _ = eng.Phase(pollID, 119)
	if ph != PhaseReveal {
		t.Fatalf("height 119 phase = %v, want PhaseReveal", ph)
	}
	_, err = eng.Finalize(pollID, 119)
	assertErr(t, err, ErrWrongPhase)
	if err := eng.Reveal(pollID, bob, 119, 2, "bob-salt-1"); err != nil {
		t.Fatalf("reveal at RevealEndHeight-1 failed: %v", err)
	}

	// Ended: height 120 (RevealEndHeight).
	ph, _ = eng.Phase(pollID, 120)
	if ph != PhaseEnded {
		t.Fatalf("height 120 phase = %v, want PhaseEnded", ph)
	}
	assertErr(t, eng.Commit(pollID, carol, 120, hCarol), ErrWrongPhase)
	assertErr(t, eng.Reveal(pollID, bob, 120, 2, "bob-salt-1"), ErrWrongPhase)

	summary, err := eng.Finalize(pollID, 120)
	if err != nil {
		t.Fatalf("Finalize at RevealEndHeight failed: %v", err)
	}
	if !summary.Finalized || summary.TalliedAtHeight != 120 {
		t.Fatalf("unexpected finalized metadata: %+v", summary)
	}

	ph, _ = eng.Phase(pollID, 120)
	if ph != PhaseFinalized {
		t.Fatalf("phase after Finalize = %v, want PhaseFinalized", ph)
	}

	// Double finalization must fail.
	_, err = eng.Finalize(pollID, 121)
	assertErr(t, err, ErrAlreadyFinalized)
}

func TestCommitAndRevealGuards(t *testing.T) {
	eng := NewEngine(testDomain)
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	pollID, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatalf("CreatePoll failed: %v", err)
	}
	otherPollID, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatalf("CreatePoll 2 failed: %v", err)
	}

	hAlice := mustCommitment(t, testDomain, pollID, alice, 0, "alice-secret")

	// Invalid commit hash & voter.
	assertErr(t, eng.Commit(pollID, alice, 100, "not-a-hash"), ErrInvalidCommitHash)
	assertErr(t, eng.Commit(pollID, address("bad"), 100, hAlice), ErrInvalidVoter)
	if eng.HasCommitted(pollID, address("bad")) || eng.HasRevealed(pollID, address("bad")) {
		t.Fatalf("expected false for invalid voter address")
	}

	// Valid commit.
	if err := eng.Commit(pollID, alice, 101, hAlice); err != nil {
		t.Fatalf("Commit failed: %v", err)
	}
	if !eng.HasCommitted(pollID, alice) {
		t.Fatalf("HasCommitted(alice) = false, want true")
	}
	if eng.HasRevealed(pollID, alice) {
		t.Fatalf("HasRevealed(alice) = true before reveal")
	}

	// Double commit rejected.
	hAlice2 := mustCommitment(t, testDomain, pollID, alice, 1, "alice-secret-2")
	assertErr(t, eng.Commit(pollID, alice, 102, hAlice2), ErrAlreadyCommitted)

	// Cross-poll replay check: commit alice's poll1 hash into poll2.
	if err := eng.Commit(otherPollID, alice, 102, hAlice); err != nil {
		t.Fatalf("Commit into poll2 failed: %v", err)
	}

	// Cross-domain commitment check: commit hash generated for another realm domain.
	wrongDomainHash := mustCommitment(t, "gno.land/r/evil/realm", pollID, bob, 0, "bob-secret")
	if err := eng.Commit(pollID, bob, 103, wrongDomainHash); err != nil {
		t.Fatalf("Commit bob failed: %v", err)
	}

	// Advance to Reveal phase (110).
	carol := testutils.TestAddress("carol")
	// Reveal invalid voter, without commitment, and salt bounds.
	assertErr(t, eng.Reveal(pollID, address("bad"), 110, 0, "valid-salt"), ErrInvalidVoter)
	assertErr(t, eng.Reveal(pollID, carol, 110, 0, "carol-secret"), ErrNoCommitment)
	assertErr(t, eng.Reveal(pollID, alice, 110, 0, ""), ErrEmptySalt)
	assertErr(t, eng.Reveal(pollID, alice, 110, 0, strings.Repeat(" ", MinSaltLen)), ErrEmptySalt)
	assertErr(t, eng.Reveal(pollID, alice, 110, 0, "short"), ErrInvalidSalt)
	assertErr(t, eng.Reveal(pollID, alice, 110, 0, strings.Repeat("s", MaxSaltLen+1)), ErrInvalidSalt)
	// Out-of-bounds choice.
	assertErr(t, eng.Reveal(pollID, alice, 110, -1, "alice-secret"), ErrInvalidChoice)
	assertErr(t, eng.Reveal(pollID, alice, 110, 3, "alice-secret"), ErrInvalidChoice)
	// Incorrect salt.
	assertErr(t, eng.Reveal(pollID, alice, 110, 0, "wrong-salt-99"), ErrCommitmentMismatch)
	// Incorrect choice.
	assertErr(t, eng.Reveal(pollID, alice, 110, 1, "alice-secret"), ErrCommitmentMismatch)
	// Cross-poll replay fails reveal in poll2.
	assertErr(t, eng.Reveal(otherPollID, alice, 110, 0, "alice-secret"), ErrCommitmentMismatch)
	// Cross-domain commitment fails reveal under eng.Domain().
	assertErr(t, eng.Reveal(pollID, bob, 110, 0, "bob-secret"), ErrCommitmentMismatch)

	// Correct reveal succeeds.
	if err := eng.Reveal(pollID, alice, 111, 0, "alice-secret"); err != nil {
		t.Fatalf("Reveal failed: %v", err)
	}
	if !eng.HasRevealed(pollID, alice) {
		t.Fatalf("HasRevealed(alice) = false after reveal")
	}

	// Double reveal rejected.
	assertErr(t, eng.Reveal(pollID, alice, 112, 0, "alice-secret"), ErrAlreadyRevealed)
}

func TestQuorumTiesAndUnrevealedCommitments(t *testing.T) {
	eng := NewEngine(testDomain)
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")

	// Poll 1: Quorum=2 exact, 4 committed, only 2 revealed (tie 1 vs 1, 2 unrevealed ignored).
	p1, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatalf("CreatePoll failed: %v", err)
	}

	if err := eng.Commit(p1, alice, 100, mustCommitment(t, testDomain, p1, alice, 0, "salt-voter-1")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p1, bob, 100, mustCommitment(t, testDomain, p1, bob, 1, "salt-voter-2")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p1, carol, 100, mustCommitment(t, testDomain, p1, carol, 2, "salt-voter-3")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p1, dave, 100, mustCommitment(t, testDomain, p1, dave, 2, "salt-voter-4")); err != nil {
		t.Fatal(err)
	}

	if err := eng.Reveal(p1, alice, 110, 0, "salt-voter-1"); err != nil {
		t.Fatal(err)
	}
	if err := eng.Reveal(p1, bob, 111, 1, "salt-voter-2"); err != nil {
		t.Fatal(err)
	}

	// Before Finalize, QuorumMet must be false and WinningIndices empty even though RevealCount >= Quorum.
	pre, ok := eng.GetPoll(p1)
	if !ok {
		t.Fatalf("GetPoll returned false")
	}
	if pre.Finalized || pre.QuorumMet || len(pre.WinningIndices) != 0 {
		t.Fatalf("unexpected pre-finalize summary: %+v", pre)
	}

	sum, err := eng.Finalize(p1, 120)
	if err != nil {
		t.Fatalf("Finalize failed: %v", err)
	}
	if sum.CommitCount != 4 || sum.RevealCount != 2 {
		t.Fatalf("counts mismatch: CommitCount=%d RevealCount=%d", sum.CommitCount, sum.RevealCount)
	}
	if sum.Counts[0] != 1 || sum.Counts[1] != 1 || sum.Counts[2] != 0 {
		t.Fatalf("unexpected tallies (unrevealed counted?): %v", sum.Counts)
	}
	if !sum.QuorumMet {
		t.Fatalf("expected QuorumMet=true at exact quorum")
	}
	if len(sum.WinningIndices) != 2 || sum.WinningIndices[0] != 0 || sum.WinningIndices[1] != 1 {
		t.Fatalf("WinningIndices = %v, want [0 1]", sum.WinningIndices)
	}

	// Poll 2: Quorum=3, only 2 revealed (Quorum-1) -> QuorumMet=false, no winners.
	cfg2 := defaultPollConfig()
	cfg2.Quorum = 3
	p2, err := eng.CreatePoll(creator, 100, cfg2)
	if err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p2, alice, 100, mustCommitment(t, testDomain, p2, alice, 2, "salt-voter-1")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p2, bob, 100, mustCommitment(t, testDomain, p2, bob, 2, "salt-voter-2")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Reveal(p2, alice, 110, 2, "salt-voter-1"); err != nil {
		t.Fatal(err)
	}
	if err := eng.Reveal(p2, bob, 110, 2, "salt-voter-2"); err != nil {
		t.Fatal(err)
	}
	sum2, err := eng.Finalize(p2, 120)
	if err != nil {
		t.Fatal(err)
	}
	if sum2.QuorumMet || len(sum2.WinningIndices) != 0 {
		t.Fatalf("expected QuorumMet=false and no winners at Quorum-1, got %+v", sum2)
	}

	// Poll 3: Quorum=0 with 0 reveals (1 unrevealed commitment) -> QuorumMet=false, no winners.
	cfg3 := defaultPollConfig()
	cfg3.Quorum = 0
	p3, err := eng.CreatePoll(creator, 100, cfg3)
	if err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p3, alice, 100, mustCommitment(t, testDomain, p3, alice, 0, "salt-voter-1")); err != nil {
		t.Fatal(err)
	}
	// Pre-finalize with Quorum=0 must also have QuorumMet=false.
	pre3, _ := eng.GetPoll(p3)
	if pre3.QuorumMet {
		t.Fatalf("pre-finalize Quorum=0 must report QuorumMet=false")
	}
	sum3, err := eng.Finalize(p3, 120)
	if err != nil {
		t.Fatal(err)
	}
	if sum3.QuorumMet || len(sum3.WinningIndices) != 0 {
		t.Fatalf("zero reveals with Quorum=0 must not satisfy quorum or win: %+v", sum3)
	}

	// Poll 4: Quorum=0 with 1 reveal -> QuorumMet=true and single winner.
	p4, err := eng.CreatePoll(creator, 100, cfg3)
	if err != nil {
		t.Fatal(err)
	}
	if err := eng.Commit(p4, alice, 100, mustCommitment(t, testDomain, p4, alice, 1, "salt-voter-1")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Reveal(p4, alice, 110, 1, "salt-voter-1"); err != nil {
		t.Fatal(err)
	}
	sum4, err := eng.Finalize(p4, 120)
	if err != nil {
		t.Fatal(err)
	}
	if !sum4.QuorumMet || len(sum4.WinningIndices) != 1 || sum4.WinningIndices[0] != 1 {
		t.Fatalf("Quorum=0 with 1 reveal failed: %+v", sum4)
	}
}

func TestDefensiveCopiesAndIteration(t *testing.T) {
	eng := NewEngine(testDomain)
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")

	cfg := defaultPollConfig()
	cfg.Quorum = 1
	p1, err := eng.CreatePoll(creator, 100, cfg)
	if err != nil {
		t.Fatal(err)
	}
	// Mutating caller slice must not mutate stored options.
	cfg.Options[0] = "MUTATED"

	if err := eng.Commit(p1, alice, 100, mustCommitment(t, testDomain, p1, alice, 0, "salt-voter-1")); err != nil {
		t.Fatal(err)
	}
	if err := eng.Reveal(p1, alice, 110, 0, "salt-voter-1"); err != nil {
		t.Fatal(err)
	}
	fin, err := eng.Finalize(p1, 120)
	if err != nil {
		t.Fatal(err)
	}

	// Mutating finalized snapshot slices (including WinningIndices) must not leak.
	fin.Options[0] = "HACKED"
	fin.Counts[0] = 999
	fin.WinningIndices[0] = 2

	snap, ok := eng.GetPoll(p1)
	if !ok {
		t.Fatal("GetPoll failed")
	}
	if snap.Options[0] != "Tacos" || snap.Counts[0] != 1 || len(snap.WinningIndices) != 1 || snap.WinningIndices[0] != 0 {
		t.Fatalf("snapshot mutation leaked into Engine: %+v", snap)
	}

	// Additional polls for pagination and early termination checks.
	p2, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatal(err)
	}
	p3, err := eng.CreatePoll(creator, 100, defaultPollConfig())
	if err != nil {
		t.Fatal(err)
	}
	if eng.PollCount() != 3 {
		t.Fatalf("PollCount() = %d, want 3", eng.PollCount())
	}

	// Negative offset, zero count, and nil callback must be safe no-ops.
	called := false
	eng.IteratePolls(-1, 2, func(PollSummary) bool { called = true; return false })
	eng.IteratePolls(0, 0, func(PollSummary) bool { called = true; return false })
	eng.IteratePolls(0, -2, func(PollSummary) bool { called = true; return false })
	eng.IteratePolls(0, 2, nil)
	if called {
		t.Fatalf("IteratePolls invoked callback on invalid offset/count")
	}

	// Full order.
	var all []string
	eng.IteratePolls(0, 10, func(s PollSummary) bool {
		all = append(all, s.ID)
		return false
	})
	if len(all) != 3 || all[0] != p1 || all[1] != p2 || all[2] != p3 {
		t.Fatalf("IteratePolls full = %v, want [%s %s %s]", all, p1, p2, p3)
	}

	// Offset pagination: offset=1, count=1 -> [p2].
	var page []string
	eng.IteratePolls(1, 1, func(s PollSummary) bool {
		page = append(page, s.ID)
		return false
	})
	if len(page) != 1 || page[0] != p2 {
		t.Fatalf("IteratePolls(1,1) = %v, want [%s]", page, p2)
	}

	// Early termination when callback returns true.
	var stopped []string
	eng.IteratePolls(0, 10, func(s PollSummary) bool {
		stopped = append(stopped, s.ID)
		return true
	})
	if len(stopped) != 1 || stopped[0] != p1 {
		t.Fatalf("IteratePolls early stop = %v, want [%s]", stopped, p1)
	}

	// Phase.String sanity.
	if PhasePending.String() != "PENDING" || PhaseCommit.String() != "COMMIT" ||
		PhaseReveal.String() != "REVEAL" || PhaseEnded.String() != "ENDED" ||
		PhaseFinalized.String() != "FINALIZED" || Phase(99).String() != "UNKNOWN" {
		t.Fatalf("unexpected Phase.String() output")
	}
}
