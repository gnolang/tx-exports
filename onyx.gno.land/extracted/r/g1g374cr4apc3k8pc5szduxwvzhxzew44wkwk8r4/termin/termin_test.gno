package termin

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

	checklistFoundation = "sha256:checklist-foundation-v1"
	checklistStructure  = "sha256:checklist-structure-v1"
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
	SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v1", "https://example.com/foundation-v1", "cube test", checklistFoundation)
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
	SubmitEvidence(cross(cur), 0, "sha256:evidence-no-agent-01", "https://example.com/e", "", checklistFoundation)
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
	SubmitEvidence(cross(cur), 1, "sha256:structure-evidence-v1", "https://example.com/s1", "", checklistStructure)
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
	if h.EvidenceHash != "sha256:structure-evidence-v1" || !h.ArchitectOK || h.AttestVerdict != VerdictConcern {
		t.Fatalf("frozen snapshot incomplete: %+v", h)
	}
	// Only a new contractor revision moves forward, chained to the frozen hash.
	asUser(cur, contractorAddr)
	rev := SubmitEvidence(cross(cur), 1, "sha256:structure-evidence-v2", "https://example.com/s2", "tiles replaced", checklistStructure)
	if rev != 2 || milestones[1].PrevHash != "sha256:structure-evidence-v1" {
		t.Fatalf("rev2 chain: rev=%d prev=%q", rev, milestones[1].PrevHash)
	}
	if milestones[1].ArchitectOK || milestones[1].AttestVerdict != "" {
		t.Fatalf("new revision must reset sign-offs and attestation")
	}
	// Frozen snapshot is untouched by the new revision.
	if milestones[1].History[0].EvidenceHash != "sha256:structure-evidence-v1" {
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
		SubmitEvidence(cross(cur), tc.id, "sha256:evidence-full-flow-01", "https://example.com/m", "", tc.checklist)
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
		SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v1", "https://example.com/f", "", "sha256:checklist-easier-spec")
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
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "rev1 ok")
	asUser(cur, ownerAddr)
	Reject(cross(cur), 0, "not as specified")
	// Approving the frozen revision must abort.
	asUser(cur, architectAddr)
	mustPanic(cur, t, "approve frozen revision", func(cur realm) { Approve(cross(cur), 0, "replay") })
	// Rev2: the rev1 architect approval must not carry over.
	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v2", "https://example.com/f2", "", checklistFoundation)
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
		SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v9", "https://example.com/f9", "", checklistFoundation)
	})
	if milestones[0].EvidenceHash != "sha256:foundation-evidence-v1" {
		t.Fatalf("evidence was edited in place")
	}
}

func TestAttackAttestAfterHumanApproval(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	submitFoundation(cur)
	asUser(cur, architectAddr)
	Approve(cross(cur), 0, "human first")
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
	SubmitEvidence(cross(cur), 1, "sha256:structure-evidence-v1", "https://example.com/s1", "", checklistStructure)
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
		SubmitEvidence(cross(cur), 0, "sha256:hostile-evidence-001", "https://example.com/x", "", checklistFoundation)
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
		SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-00001", "https://example.com/e", "", checklistFoundation)
	})
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "short evidence hash", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:short", "https://example.com/e", "", checklistFoundation)
	})
	mustPanic(cur, t, "non-http url", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-00001", "ftp://example.com/e", "", checklistFoundation)
	})
	submitFoundation(cur)
	asUser(cur, attesterAddr)
	mustPanic(cur, t, "bad verdict", func(cur realm) {
		Attest(cross(cur), 0, "maybe", "")
	})
}
