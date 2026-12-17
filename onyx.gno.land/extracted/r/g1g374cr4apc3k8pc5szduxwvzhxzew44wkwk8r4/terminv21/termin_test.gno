package terminv21

import (
	"strings"
	"testing"
)

const (
	ownerAddr      = address("g1tgrvjgkuxlhp73ca9rre54lweu07k0mn4k2f52")
	architectAddr  = address("g1g374cr4apc3k8pc5szduxwvzhxzew44wkwk8r4")
	contractorAddr = address("g1qjjr434uy6pa76xsmrewdwt3tgjl9lacs8t2kd")
	attesterAddr   = address("g1ewydnmj62u5s06ukpsv49pc7hvt4c79xqjsq3h")
	strangerAddr   = address("g1qglhdzln0adn63e95gga9rntefhd6s6uw9e2zz")

	checklistFoundation = "sha256:9063a230fa3f22f1469fde5a5d9ddcce520d57a34bce277cc2ddd11afe0f7e1d"
	checklistStructure  = "sha256:c21a4749034efb72e3d7668257b7bb881ecb1f442d7e7a1e0a2570959655b49c"
)

func reset() {
	projects = nil
	milestones = nil
}

func asUser(cur realm, a address) {
	testing.SetRealm(testing.NewUserRealm(a))
}

// mustPanic fails unless fn aborts with a termin-prefixed message.
func mustPanic(cur realm, t *testing.T, label string, fn func(realm)) {
	t.Helper()
	r := revive(func() { fn(cross(cur)) })
	if r == nil {
		t.Fatalf("%s: expected abort, call succeeded", label)
	}
	if msg, ok := r.(string); ok && !strings.HasPrefix(msg, "termin: ") {
		t.Fatalf("%s: abort message %q lacks termin prefix", label, msg)
	}
}

// seedProject creates project 0 (with agent attester) and milestones
// 0 foundation 4000bps + 1 structure 6000bps, each with a locked checklist.
func seedProject(cur realm) {
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "Klinik Sehat House", "Semarang, Central Java", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	AddMilestone(cross(cur), 0, "Foundation & footings", "Pile caps, tie beams, membrane", 4000, checklistFoundation)
	AddMilestone(cross(cur), 0, "Structure & roof", "Columns, ring beams, roof tiles", 6000, checklistStructure)
}

func submitFoundation(cur realm) {
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:d10fcdfa73cd67710d1adad610824732f4b6156165990334ea3d87a926121ac1", "https://example.com/foundation-v1", "cube test", checklistFoundation)
}

// --- Functional ---

func TestCreateProjectWithAttester(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	if ProjectCount() != 1 || MilestoneCount() != 2 {
		t.Fatalf("counts: projects=%d milestones=%d", ProjectCount(), MilestoneCount())
	}
	if projects[0].Attester != attesterAddr {
		t.Fatalf("attester not registered")
	}
	if ProgressBps(0) != 0 {
		t.Fatalf("progress should start at 0")
	}
}

func TestCreateProjectWithoutAttester(cur realm, t *testing.T) {
	reset()
	asUser(cur, ownerAddr)
	CreateProject(cross(cur), "No Agent House", "X", ownerAddr, architectAddr, contractorAddr, address(""))
	AddMilestone(cross(cur), 0, "Foundation", "", 10000, checklistFoundation)
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:ccc9a6627f5d0b02b0c0c96701911861db4ebe10d8f4be67dbc01c9b8613b058", "https://example.com/e", "", checklistFoundation)
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attest with no attester registered", func(cur realm) {
		Attest(cross(cur), 0, VerdictPass, "nobody asked me")
	})
	// Humans can still complete the flow without an agent.
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "")
	asUser(cur, ownerAddr)
	if got := Approve(cross(cur), 0, ""); got != StatusApproved {
		t.Fatalf("approve without attester: got %s", got)
	}
}

func TestChecklistHashLockedAndReadable(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	if got := ChecklistHashOf(0); got != checklistFoundation {
		t.Fatalf("locked checklist: got %q", got)
	}
	submitFoundation(cur)
	if milestones[0].SubmittedChecklistHash != checklistFoundation {
		t.Fatalf("submitted checklist must equal locked checklist")
	}
	if MilestoneStatus(0) != StatusSubmitted {
		t.Fatalf("status after submit: %s", MilestoneStatus(0))
	}
}

func TestAttestBeforeHumanApproval(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	if got := Attest(cross(cur), 0, VerdictPass, "evidence bundle matches checklist items 1-9"); got != VerdictPass {
		t.Fatalf("attest verdict: %s", got)
	}
	if AttestationOf(0) != VerdictPass {
		t.Fatalf("attestation not recorded")
	}
	// Attestation alone never approves: humans still decide.
	if MilestoneStatus(0) != StatusSubmitted || ProgressBps(0) != 0 {
		t.Fatalf("attestation must not approve the milestone")
	}
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "drawings match")
	asUser(cur, ownerAddr)
	if got := Approve(cross(cur), 0, "site visit ok"); got != StatusApproved {
		t.Fatalf("two human sign-offs after attestation: got %s", got)
	}
	if ProgressBps(0) != 4000 {
		t.Fatalf("progress: want 4000 got %d", ProgressBps(0))
	}
}

func TestNegativeAttestationDoesNotAutoBlock(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictFail, "cube test sheet missing page 2")
	// Agent attests, humans decide: both humans may still sign off,
	// with the FAIL verdict permanently public on the board.
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "page 2 verified on site")
	asUser(cur, ownerAddr)
	if got := Approve(cross(cur), 0, "accepted with note"); got != StatusApproved {
		t.Fatalf("humans decide after FAIL attestation: got %s", got)
	}
	page := Render("project/0")
	if !strings.Contains(page, "agent attestation: FAIL") {
		t.Fatalf("FAIL attestation must stay public:\n%s", page)
	}
}

func TestFreezeAndNewRevision(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 1, "sha256:a8486575f7066a64918b64e041e7314a11e21c3165c1908d181cb640def01e2b", "https://example.com/s1", "", checklistStructure)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 1, VerdictConcern, "tile batch certificate unclear")
	asUser(cur, architectAddr)
	Approve(cross(cur), 1, "looks fine")
	asUser(cur, ownerAddr)
	if got := Reject(cross(cur), 1, "roof tiles cracked on north slope"); got != StatusFrozen {
		t.Fatalf("reject must freeze: got %s", got)
	}
	if FrozenRevisions(1) != 1 {
		t.Fatalf("frozen history: want 1 got %d", FrozenRevisions(1))
	}
	h := milestones[1].History[0]
	if h.EvidenceHash != "sha256:a8486575f7066a64918b64e041e7314a11e21c3165c1908d181cb640def01e2b" || !h.ArchitectOK || h.AttestVerdict != VerdictConcern ||
		h.EvidenceURL != "https://example.com/s1" {

		t.Fatalf("frozen snapshot incomplete: %+v", h)
	}
	// Only a new contractor revision moves forward, chained to the frozen hash.
	asUser(cur, contractorAddr)
	rev := SubmitEvidence(cross(cur), 1, "sha256:7a412aa4b8d65399356b79da3488c9e4ce7dc860dd5493b612146dfabe1dae6f", "https://example.com/s2", "tiles replaced", checklistStructure)
	if rev != 2 || milestones[1].PrevHash != "sha256:a8486575f7066a64918b64e041e7314a11e21c3165c1908d181cb640def01e2b" {
		t.Fatalf("rev2 chain: rev=%d prev=%q", rev, milestones[1].PrevHash)
	}
	if milestones[1].ArchitectOK || milestones[1].AttestVerdict != "" {
		t.Fatalf("new revision must reset sign-offs and attestation")
	}
	// Frozen snapshot is untouched by the new revision.
	if milestones[1].History[0].EvidenceHash != "sha256:a8486575f7066a64918b64e041e7314a11e21c3165c1908d181cb640def01e2b" {
		t.Fatalf("frozen history was modified")
	}
	// New revision gets a fresh attestation slot.
	asUser(cur, attesterAddr)
	Attest(cross(cur), 1, VerdictPass, "new tiles verified")
	asUser(cur, ownerAddr)
	Approve(cross(cur), 1, "fixed")
	asUser(cur, architectAddr)
	if got := Approve(cross(cur), 1, "certified"); got != StatusApproved {
		t.Fatalf("approve rev2: got %s", got)
	}
	if ProgressBps(0) != 6000 {
		t.Fatalf("progress: want 6000 got %d", ProgressBps(0))
	}
}

func TestRenderTerminBoard(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "ok")
	board := Render("")
	for _, want := range []string{"Termin", "termin tiga tanda tangan", "Klinik Sehat House"} {
		if !strings.Contains(board, want) {
			t.Fatalf("board missing %q:\n%s", want, board)
		}
	}
	page := Render("project/0")
	for _, want := range []string{"Locked spec checklist", "match", "agent attestation: PASS", "Agent attester"} {
		if !strings.Contains(page, want) {
			t.Fatalf("project page missing %q:\n%s", want, page)
		}
	}
	if got := Render("project/99"); !strings.Contains(got, "not found") {
		t.Fatalf("unknown project render: %s", got)
	}
}

func TestRenderShowsFrozenHistory(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, ownerAddr)
	Reject(cross(cur), 0, "membrane lap joints not photographed")
	page := Render("project/0")
	for _, want := range []string{"frozen (dispute)", "Frozen rev 1", "membrane lap joints"} {
		if !strings.Contains(page, want) {
			t.Fatalf("frozen render missing %q:\n%s", want, page)
		}
	}
}

func TestFullCompletion(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	for _, tc := range []struct {
		id        int
		checklist string
	}{{0, checklistFoundation}, {1, checklistStructure}} {
		asUser(cur, contractorAddr)
		SubmitEvidence(cross(cur), tc.id, "sha256:861b403e46c087f67973b2c5b3b0536d77a6a9905d4c64cea510b4a682be09c4", "https://example.com/m", "", tc.checklist)
		asUser(cur, attesterAddr)
		Attest(cross(cur), tc.id, VerdictPass, "")
		asUser(cur, architectAddr)
		Approve(cross(cur), tc.id, "")
		asUser(cur, ownerAddr)
		Approve(cross(cur), tc.id, "")
	}
	if ProgressBps(0) != 10000 {
		t.Fatalf("full progress: want 10000 got %d", ProgressBps(0))
	}
	if !strings.Contains(Render(""), "100.0%") {
		t.Fatalf("board must show 100.0%%")
	}
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "House | <script>", "A|B", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	board := Render("")
	if strings.Contains(board, "<script>") || !strings.Contains(board, "\\|") {
		t.Fatalf("render must escape user text:\n%s", board)
	}
}

// --- Attack tests ---

func TestAttackChecklistMismatch(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "evidence answering a different checklist", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:d10fcdfa73cd67710d1adad610824732f4b6156165990334ea3d87a926121ac1", "https://example.com/f", "", "sha256:714c605c48649dbf31afef24cdbb0da656a834065711e615186e1139814beb31")
	})
	if MilestoneStatus(0) != StatusPlanned || milestones[0].Revision != 0 {
		t.Fatalf("mismatched submission must leave no trace")
	}
}

func TestAttackNonAgentAttest(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	for _, who := range []address{architectAddr, ownerAddr, contractorAddr, strangerAddr} {
		asUser(cur, who)
		mustPanic(cur, t, "non-agent attest", func(cur realm) {
			Attest(cross(cur), 0, VerdictPass, "trust me")
		})
	}
	if AttestationOf(0) != "" {
		t.Fatalf("no attestation may be recorded by non-agents")
	}
}

func TestAttackDoubleApproval(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "ok")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "ok")
	mustPanic(cur, t, "architect approves twice", func(cur realm) { Approve(cross(cur), 0, "again") })
	asUser(cur, ownerAddr)
	Approve(cross(cur), 0, "ok")
	mustPanic(cur, t, "approve after approved", func(cur realm) { Approve(cross(cur), 0, "late") })
}

func TestAttackWrongSigners(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	for _, who := range []address{contractorAddr, strangerAddr, attesterAddr} {
		asUser(cur, who)
		mustPanic(cur, t, "wrong signer approve", func(cur realm) { Approve(cross(cur), 0, "hi") })
		mustPanic(cur, t, "wrong signer reject", func(cur realm) { Reject(cross(cur), 0, "nope nope") })
	}
}

func TestAttackReplayFrozenApproval(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "rev1 attested")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "rev1 ok")
	asUser(cur, ownerAddr)
	Reject(cross(cur), 0, "not as specified")
	// Approving the frozen revision must abort.
	asUser(cur, architectAddr)
	mustPanic(cur, t, "approve frozen revision", func(cur realm) { Approve(cross(cur), 0, "replay") })
	// Rev2: the rev1 architect approval must not carry over.
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:2f5f5e6577c059be6f9b768a3085b797c9840489f2337927ffce2c5f87ec0698", "https://example.com/f2", "", checklistFoundation)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "rev2 attested")
	asUser(cur, ownerAddr)
	if got := Approve(cross(cur), 0, "owner only"); got != StatusSubmitted {
		t.Fatalf("rev1 approval replayed into rev2: status %s", got)
	}
	if ProgressBps(0) != 0 {
		t.Fatalf("progress moved on replayed approval")
	}
}

func TestAttackEditEvidenceAfterLock(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "resubmit while in review", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:adfdf62efcd8486cca568bd82d43e4e553c623e0b20c088a2e183ff2d17b3691", "https://example.com/f9", "", checklistFoundation)
	})
	if milestones[0].EvidenceHash != "sha256:d10fcdfa73cd67710d1adad610824732f4b6156165990334ea3d87a926121ac1" {
		t.Fatalf("evidence was edited in place")
	}
}

func TestAttackAttestAfterHumanApproval(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	// v2.1 enforces the order both ways: with a registered attester a
	// human sign-off before attestation aborts...
	asUser(cur, architectAddr)
	mustPanic(cur, t, "approve before attestation", func(cur realm) {
		Approve(cross(cur), 0, "human first")
	})
	if milestones[0].ArchitectOK {
		t.Fatalf("approval recorded before attestation")
	}
	// ...attestation then succeeds, humans may sign off, and a second
	// attestation after human sign-off still aborts.
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "agent first, as designed")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "now humans decide")
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attest after human sign-off", func(cur realm) {
		Attest(cross(cur), 0, VerdictPass, "too late")
	})
}

func TestAttackDoubleAttestation(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictConcern, "first word")
	mustPanic(cur, t, "second attestation same revision", func(cur realm) {
		Attest(cross(cur), 0, VerdictPass, "changed my mind")
	})
	if AttestationOf(0) != VerdictConcern {
		t.Fatalf("first attestation must stand")
	}
}

func TestAttackAttestApprovedOrFrozen(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "")
	asUser(cur, ownerAddr)
	Approve(cross(cur), 0, "")
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attest approved milestone", func(cur realm) {
		Attest(cross(cur), 0, VerdictPass, "late")
	})
	// Frozen milestone (structure): attestation also aborts.
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 1, "sha256:a8486575f7066a64918b64e041e7314a11e21c3165c1908d181cb640def01e2b", "https://example.com/s1", "", checklistStructure)
	asUser(cur, ownerAddr)
	Reject(cross(cur), 1, "disputed")
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attest frozen milestone", func(cur realm) {
		Attest(cross(cur), 1, VerdictPass, "late")
	})
}

func TestAttackRejectApprovedIsFinal(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "")
	asUser(cur, ownerAddr)
	Approve(cross(cur), 0, "")
	mustPanic(cur, t, "reject approved milestone", func(cur realm) {
		Reject(cross(cur), 0, "retroactive dispute")
	})
	if MilestoneStatus(0) != StatusApproved || FrozenRevisions(0) != 0 {
		t.Fatalf("approved milestone must stay final")
	}
}

func TestAttackHostileRealmCall(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	// A hostile realm calling on behalf of a party is not a direct user
	// call and must be rejected for every mutating entry point.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/hostile"))
	mustPanic(cur, t, "hostile realm approve", func(cur realm) { Approve(cross(cur), 0, "pwned") })
	mustPanic(cur, t, "hostile realm attest", func(cur realm) { Attest(cross(cur), 0, VerdictPass, "pwned") })
	mustPanic(cur, t, "hostile realm reject", func(cur realm) { Reject(cross(cur), 0, "pwned pwned") })
	mustPanic(cur, t, "hostile realm submit", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:467c4466c1889dbbeee460938f2e7e57ec05c3addd5cb4880c1d1add6d0e6604", "https://example.com/x", "", checklistFoundation)
	})
	if milestones[0].ArchitectOK || AttestationOf(0) != "" {
		t.Fatalf("hostile realm changed state")
	}
}

func TestAttackBadPartiesAndAttester(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	mustPanic(cur, t, "duplicate parties", func(cur realm) {
		CreateProject(cross(cur), "Dup House", "X", ownerAddr, ownerAddr, contractorAddr, attesterAddr)
	})
	mustPanic(cur, t, "attester is a party", func(cur realm) {
		CreateProject(cross(cur), "Dup House", "X", ownerAddr, architectAddr, contractorAddr, contractorAddr)
	})
	mustPanic(cur, t, "empty party", func(cur realm) {
		CreateProject(cross(cur), "Empty House", "X", ownerAddr, architectAddr, address(""), attesterAddr)
	})
	asUser(cur, strangerAddr)
	mustPanic(cur, t, "stranger creator", func(cur realm) {
		CreateProject(cross(cur), "Stranger House", "X", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	})
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attester creator", func(cur realm) {
		CreateProject(cross(cur), "Agent House", "X", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	})
}

func TestAttackScopeAndChecklistGuards(cur realm, t *testing.T) {
	reset()
	seedProject(cur) // weights already sum to 10000
	asUser(cur, architectAddr)
	mustPanic(cur, t, "weight overflow", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 1, checklistFoundation)
	})
	mustPanic(cur, t, "checklist hash not sha256", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 1, "md5:whatever-whatever")
	})
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "contractor adds scope", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 100, checklistFoundation)
	})
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "attester adds scope", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 100, checklistFoundation)
	})
}

func TestAttackEvidenceGuards(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	asUser(cur, ownerAddr)
	mustPanic(cur, t, "owner submits evidence", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:67eeec91421efde71c929b9e2dcc649351534f224bfbe5a28f6f36c8a49fbe00", "https://example.com/e", "", checklistFoundation)
	})
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "short evidence hash", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:short", "https://example.com/e", "", checklistFoundation)
	})
	mustPanic(cur, t, "non-http url", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:67eeec91421efde71c929b9e2dcc649351534f224bfbe5a28f6f36c8a49fbe00", "ftp://example.com/e", "", checklistFoundation)
	})
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "bad verdict", func(cur realm) {
		Attest(cross(cur), 0, "maybe", "")
	})
}

// --- v2.1 hardening tests (one per review finding 1-5) ---

// Finding 1: markdown link injection via user text and EvidenceURL.
func TestV21RenderEscapesMarkdownLinkAndEvidenceURL(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "[click here](https://evil.example)", "![img](https://evil.example/x)", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	AddMilestone(cross(cur), 0, "Foundation [pay](https://evil.example)", "note `code` *star*", 10000, checklistFoundation)
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:360878d2ddbf136fce9f95eea827ad29c11363691386284af95b54d93479ef08", "https://example.com/a)[evil](https://evil.example", "[bundle](https://evil.example)", checklistFoundation)
	board := Render("")
	page := Render("project/0")
	for _, out := range []string{board, page} {
		if strings.Contains(out, "[click here](https://evil.example)") ||
			strings.Contains(out, "![img](https://evil.example/x)") ||
			strings.Contains(out, "[pay](https://evil.example)") ||
			strings.Contains(out, "](https://evil.example") {
			t.Fatalf("markdown link injection survived Render:\n%s", out)
		}
	}
	if !strings.Contains(board, "\\[click here\\]") {
		t.Fatalf("escaped project name missing:\n%s", board)
	}
	if !strings.Contains(page, "[bundle](https://example.com/a%29%5Bevil%5D%28https://evil.example)") {
		t.Fatalf("evidence URL not percent-encoded in link target:\n%s", page)
	}
	// Whitespace in a URL is rejected at submit time.
	reset()
	seedProject(cur)
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "evidence URL with whitespace", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:21d531adfe78a9941c2d97b1a7c965e4cadddaea973abfbdf335be46813d0b0d", "https://example.com/a b", "", checklistFoundation)
	})
}

// Finding 2: attestation cannot be skipped when an attester is registered.
func TestV21ApproveRequiresAttestationWhenAttesterRegistered(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	for _, who := range []address{architectAddr, ownerAddr} {
		asUser(cur, who)
		mustPanic(cur, t, "approve before attestation", func(cur realm) {
			Approve(cross(cur), 0, "skip the agent")
		})
	}
	if milestones[0].ArchitectOK || milestones[0].OwnerOK || ProgressBps(0) != 0 {
		t.Fatalf("sign-off recorded without attestation")
	}
	// A FAIL verdict satisfies the gate (humans decide, publicly).
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictFail, "missing sheet")
	asUser(cur, architectAddr)
	if got := Approve(cross(cur), 0, "verified on site"); got != StatusSubmitted {
		t.Fatalf("approve after attestation: got %s", got)
	}
	// New revision after a freeze needs a fresh attestation before approval.
	asUser(cur, ownerAddr)
	Reject(cross(cur), 0, "redo the bundle")
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:13a67766f3d138c59b35f8f6bdaba7bce5db68e722d3f1443cf1aa49981ed5e6", "https://example.com/f2", "", checklistFoundation)
	asUser(cur, ownerAddr)
	mustPanic(cur, t, "approve rev2 before fresh attestation", func(cur realm) {
		Approve(cross(cur), 0, "rev1 attestation was enough")
	})
}

// Finding 3: scope locks after the first approval; CreatedAt is stored.
func TestV21AddMilestoneRejectedAfterFirstApproval(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "Scope Lock House", "X", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	AddMilestone(cross(cur), 0, "Foundation", "", 5000, checklistFoundation)
	if !strings.Contains(Render("project/0"), "scope locked at height") {
		t.Fatalf("milestone creation height not rendered")
	}
	// Adding scope before any approval is still allowed.
	AddMilestone(cross(cur), 0, "Structure", "", 2500, checklistStructure)
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:d742ce422a53d4a2bbf13533063df90824d8ae8460b2f1570ad8c527ceb06001", "https://example.com/f", "", checklistFoundation)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictPass, "")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "first sign-off")
	// 2500 bps of weight headroom remains, but scope is now locked.
	mustPanic(cur, t, "add milestone after first approval", func(cur realm) {
		AddMilestone(cross(cur), 0, "Late extra work", "", 2500, checklistStructure)
	})
	if MilestoneCount() != 2 {
		t.Fatalf("late milestone was added: count=%d", MilestoneCount())
	}
}

// Finding 4: hashes must be exactly sha256: + 64 hex characters.
func TestV21HashMustBe64Hex(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "Hash House", "X", ownerAddr, architectAddr, contractorAddr, attesterAddr)
	bad := []string{
		"sha256:checklist-foundation-v1",          // label, not a digest
		"sha256:" + strings.Repeat("a", 63),       // too short
		"sha256:" + strings.Repeat("a", 65),       // too long
		"sha256:" + strings.Repeat("g", 64),       // non-hex
		"sha256:" + strings.Repeat("a", 63) + "-", // non-hex tail
		strings.Repeat("a", 64),                   // missing prefix
		"SHA256:" + strings.Repeat("a", 64),       // wrong-case prefix
	}
	for _, h := range bad {
		mustPanic(cur, t, "bad checklist hash", func(cur realm) {
			AddMilestone(cross(cur), 0, "Foundation", "", 1000, h)
		})
	}
	if MilestoneCount() != 0 {
		t.Fatalf("milestone added with invalid hash")
	}
	// Lowercase and uppercase hex digests are accepted.
	AddMilestone(cross(cur), 0, "Foundation", "", 5000, checklistFoundation)
	AddMilestone(cross(cur), 0, "Structure", "", 5000, "sha256:"+strings.Repeat("AB", 32))
	// Evidence hashes follow the same rule.
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "label evidence hash", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v1", "https://example.com/f", "", checklistFoundation)
	})
}

// Finding 5: freeze snapshot keeps EvidenceURL/EvidenceNote; history renders them.
func TestV21FreezeSnapshotKeepsEvidenceURLAndNote(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:13e8ade21e1aec947eae2aae4afa7be9f1eadb4242e9a16eeb35e5775b3fe4d3", "https://example.com/foundation-v1", "cube test sheet attached", checklistFoundation)
	asUser(cur, attesterAddr)
	Attest(cross(cur), 0, VerdictConcern, "page 2 blurry")
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "looks complete")
	asUser(cur, ownerAddr)
	Reject(cross(cur), 0, "membrane photos missing")
	h := milestones[0].History[0]
	if h.EvidenceURL != "https://example.com/foundation-v1" || h.EvidenceNote != "cube test sheet attached" {
		t.Fatalf("frozen snapshot lost URL/note: %+v", h)
	}
	// A new revision must not rewrite the frozen record.
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:eb2a6705a3abf0d8dcabc7ecd5554782458789d42ae7052ca9675ad9baff6cba", "https://example.com/foundation-v2", "new photos", checklistFoundation)
	h = milestones[0].History[0]
	if h.EvidenceURL != "https://example.com/foundation-v1" || h.EvidenceNote != "cube test sheet attached" {
		t.Fatalf("frozen snapshot rewritten by rev2: %+v", h)
	}
	page := Render("project/0")
	for _, want := range []string{"[frozen bundle](https://example.com/foundation-v1)",
		"contractor note: cube test sheet attached", "architect had signed off",
		"agent verdict concern"} {
		if !strings.Contains(page, want) {
			t.Fatalf("history render missing %q:\n%s", want, page)
		}
	}
}
