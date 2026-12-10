package escrow

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	funder   = testutils.TestAddress("funder")
	builder  = testutils.TestAddress("builder")
	stranger = testutils.TestAddress("stranger")
	rev1     = testutils.TestAddress("rev1")
	rev2     = testutils.TestAddress("rev2")
	rev3     = testutils.TestAddress("rev3")
	t0       = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
)

func specs3() []Spec {
	return []Spec{{"Design", 1_000_000}, {"Build", 3_000_000}, {"Launch", 1_000_000}}
}

func newVault(t *testing.T, b address, quorum int, reviewers ...address) *Vault {
	t.Helper()
	if len(reviewers) == 0 {
		reviewers = []address{rev1, rev2, rev3}
	}
	v, err := NewVault(Params{
		ID: 1, Title: "Grant", Funder: funder, Builder: b, Reviewers: reviewers,
		Quorum: quorum, Milestones: specs3(), Now: t0, Duration: 7 * 24 * time.Hour,
	})
	urequire.NoError(t, err)
	return v
}

func check(t *testing.T, v *Vault) {
	t.Helper()
	urequire.NoError(t, v.CheckInvariants())
	uassert.Equal(t, v.Total, v.Released+v.Refunded+v.Escrowed())
}

func TestParseMilestones(t *testing.T) {
	got, err := ParseMilestones(" Spec = 100 | a=b=2|Ship=3")
	urequire.NoError(t, err)
	uassert.Equal(t, 3, len(got))
	uassert.Equal(t, "Spec", strings.TrimSpace(got[0].Title))
	uassert.Equal(t, int64(100), got[0].Amount)
	uassert.Equal(t, "a=b", got[1].Title)

	bad := map[string]error{
		"":                                    ErrMilestoneCount,
		"NoAmount":                            ErrInvalidMilestone,
		"A=0":                                 ErrInvalidAmount,
		"A=-5":                                ErrInvalidAmount,
		"A=+5":                                ErrInvalidAmount,
		"A=1.5":                               ErrInvalidAmount,
		"A=":                                  ErrInvalidAmount,
		"A=99999999999999999999":              ErrInvalidAmount,
		"A=1|B=1|C=1|D=1|E=1|F=1|G=1|H=1|I=1": ErrMilestoneCount,
	}
	for in, want := range bad {
		_, err := ParseMilestones(in)
		uassert.ErrorIs(t, err, want, in)
	}
}

func TestParseReviewers(t *testing.T) {
	rs, err := ParseReviewers(rev1.String() + " , " + rev2.String())
	urequire.NoError(t, err)
	uassert.Equal(t, 2, len(rs))
	uassert.Equal(t, rev2, rs[1])

	for _, in := range []string{
		"",
		"not-an-address",
		rev1.String() + "," + rev1.String(),
		strings.Repeat(rev1.String()+",", 7) + rev2.String(),
	} {
		_, err := ParseReviewers(in)
		uassert.ErrorIs(t, err, ErrInvalidReviewers, in)
	}
}

func TestSumSpecsOverflow(t *testing.T) {
	_, err := SumSpecs([]Spec{{"a", maxInt64}, {"b", 1}})
	uassert.ErrorIs(t, err, ErrOverflow)
	total, err := SumSpecs([]Spec{{"a", maxInt64 - 1}, {"b", 1}})
	urequire.NoError(t, err)
	uassert.Equal(t, maxInt64, total)
	_, err = SumSpecs([]Spec{{"a", 0}})
	uassert.ErrorIs(t, err, ErrInvalidAmount)
}

func TestNewVaultValidation(t *testing.T) {
	base := func() Params {
		return Params{
			ID: 1, Title: "Grant", Funder: funder, Reviewers: []address{rev1, rev2},
			Quorum: 2, Milestones: specs3(), Now: t0, Duration: 24 * time.Hour,
		}
	}
	cases := []struct {
		name string
		mut  func(p *Params)
		want error
	}{
		{"empty title", func(p *Params) { p.Title = "  " }, ErrInvalidTitle},
		{"long title", func(p *Params) { p.Title = strings.Repeat("x", 65) }, ErrInvalidTitle},
		{"newline title", func(p *Params) { p.Title = "a\nb" }, ErrInvalidTitle},
		{"no milestones", func(p *Params) { p.Milestones = nil }, ErrMilestoneCount},
		{"zero quorum", func(p *Params) { p.Quorum = 0 }, ErrInvalidQuorum},
		{"quorum above N", func(p *Params) { p.Quorum = 3 }, ErrInvalidQuorum},
		{"no reviewers", func(p *Params) { p.Reviewers = nil }, ErrInvalidReviewers},
		{"dup reviewers", func(p *Params) { p.Reviewers = []address{rev1, rev1} }, ErrInvalidReviewers},
		{"short deadline", func(p *Params) { p.Duration = time.Minute }, ErrInvalidDuration},
		{"long deadline", func(p *Params) { p.Duration = 400 * 24 * time.Hour }, ErrInvalidDuration},
		{"builder is funder", func(p *Params) { p.Builder = funder }, ErrInvalidBuilder},
		{"builder is reviewer", func(p *Params) { p.Builder = rev1 }, ErrInvalidBuilder},
		{"builder invalid", func(p *Params) { p.Builder = address("g1nope") }, ErrInvalidBuilder},
		{"zero amount", func(p *Params) { p.Milestones = []Spec{{"a", 0}} }, ErrInvalidAmount},
		{"overflow", func(p *Params) { p.Milestones = []Spec{{"a", maxInt64}, {"b", 1}} }, ErrOverflow},
		{"empty milestone title", func(p *Params) { p.Milestones = []Spec{{" ", 1}} }, ErrInvalidMilestone},
	}
	for _, c := range cases {
		p := base()
		c.mut(&p)
		_, err := NewVault(p)
		uassert.ErrorIs(t, err, c.want, c.name)
	}

	v, err := NewVault(base())
	urequire.NoError(t, err)
	uassert.Equal(t, int64(5_000_000), v.Total)
	uassert.Equal(t, VaultOpen.String(), v.Status.String())
	uassert.True(t, v.Deadline.Equal(t0.Add(24*time.Hour)))
	check(t, v)
}

func TestHappyPathQuorum(t *testing.T) {
	v := newVault(t, "", 2)
	now := t0.Add(time.Hour)

	urequire.NoError(t, v.Claim(builder, now))
	uassert.Equal(t, VaultActive.String(), v.Status.String())
	uassert.Equal(t, builder, v.Builder)
	uassert.ErrorIs(t, v.Claim(stranger, now), ErrNotOpen)

	var paid int64
	for i, m := range v.Milestones {
		urequire.NoError(t, v.Submit(builder, i, "https://github.com/org/repo/pull/1", now))
		uassert.Equal(t, MilestoneSubmitted.String(), m.Status.String())
		check(t, v)

		p, err := v.Approve(rev1, i, now)
		urequire.NoError(t, err)
		uassert.Equal(t, int64(0), p, "one vote is below quorum")
		_, err = v.Approve(rev1, i, now)
		uassert.ErrorIs(t, err, ErrAlreadyApproved)
		check(t, v)

		p, err = v.Approve(rev3, i, now)
		urequire.NoError(t, err)
		uassert.Equal(t, m.Amount, p)
		paid += p
		uassert.Equal(t, MilestoneReleased.String(), m.Status.String())
		check(t, v)

		_, err = v.Approve(rev2, i, now)
		if i < len(v.Milestones)-1 {
			uassert.ErrorIs(t, err, ErrNotSubmitted, "double release blocked")
		} else {
			uassert.ErrorIs(t, err, ErrNotActive, "vault closed after last release")
		}
	}
	uassert.Equal(t, v.Total, paid)
	uassert.Equal(t, v.Total, v.Released)
	uassert.Equal(t, int64(0), v.Escrowed())
	uassert.Equal(t, VaultCompleted.String(), v.Status.String())
	uassert.Equal(t, -1, v.CurrentIndex())
	_, err := v.Clawback(funder, t0.Add(30*24*time.Hour))
	uassert.ErrorIs(t, err, ErrClosed)
	check(t, v)
}

func TestOrderAndSubmitRules(t *testing.T) {
	v := newVault(t, "", 1)
	now := t0.Add(time.Minute)
	uassert.ErrorIs(t, v.Submit(builder, 0, "x", now), ErrNotActive, "before claim")
	urequire.NoError(t, v.Claim(builder, now))
	uassert.ErrorIs(t, v.Submit(builder, 1, "x", now), ErrOutOfOrder)
	uassert.ErrorIs(t, v.Submit(builder, 9, "x", now), ErrBadIndex)
	uassert.ErrorIs(t, v.Submit(builder, -1, "x", now), ErrBadIndex)
	uassert.ErrorIs(t, v.Submit(builder, 0, "", now), ErrInvalidProof)
	uassert.ErrorIs(t, v.Submit(builder, 0, strings.Repeat("p", 257), now), ErrInvalidProof)
	uassert.ErrorIs(t, v.Submit(builder, 0, "a\nb", now), ErrInvalidProof)
	urequire.NoError(t, v.Submit(builder, 0, "proof", now))
	uassert.ErrorIs(t, v.Submit(builder, 0, "again", now), ErrNotSubmittable)
	_, err := v.Approve(rev1, 1, now)
	uassert.ErrorIs(t, err, ErrNotSubmitted)
	check(t, v)
}

func TestRevisionResetsTally(t *testing.T) {
	v := newVault(t, "", 2)
	now := t0.Add(time.Minute)
	urequire.NoError(t, v.Claim(builder, now))
	urequire.NoError(t, v.Submit(builder, 0, "v1", now))
	_, err := v.Approve(rev1, 0, now)
	urequire.NoError(t, err)

	uassert.ErrorIs(t, v.RequestRevision(rev2, 0, "", now), ErrInvalidNote)
	uassert.ErrorIs(t, v.RequestRevision(builder, 0, "nope", now), ErrNotReviewer)
	urequire.NoError(t, v.RequestRevision(rev2, 0, "Add tests please", now))
	m := v.Milestones[0]
	uassert.Equal(t, MilestoneDisputed.String(), m.Status.String())
	uassert.Equal(t, 0, len(m.Approvals))
	uassert.Equal(t, "Add tests please", m.Note)
	_, err = v.Approve(rev3, 0, now)
	uassert.ErrorIs(t, err, ErrNotSubmitted)
	uassert.ErrorIs(t, v.RequestRevision(rev2, 0, "again", now), ErrNotSubmitted)
	check(t, v)

	urequire.NoError(t, v.Submit(builder, 0, "v2", now))
	uassert.Equal(t, 2, m.Round)
	p, _ := v.Approve(rev1, 0, now)
	uassert.Equal(t, int64(0), p, "old vote does not carry over")
	p, _ = v.Approve(rev2, 0, now)
	uassert.Equal(t, int64(1_000_000), p)
	check(t, v)
}

func TestAuthorization(t *testing.T) {
	v := newVault(t, "", 1)
	now := t0.Add(time.Minute)
	uassert.ErrorIs(t, v.Claim(funder, now), ErrInvalidBuilder)
	uassert.ErrorIs(t, v.Claim(rev2, now), ErrInvalidBuilder)
	urequire.NoError(t, v.Claim(builder, now))
	uassert.ErrorIs(t, v.Submit(stranger, 0, "x", now), ErrNotBuilder)
	uassert.ErrorIs(t, v.Submit(funder, 0, "x", now), ErrNotBuilder)
	urequire.NoError(t, v.Submit(builder, 0, "x", now))
	for _, who := range []address{builder, funder, stranger} {
		_, err := v.Approve(who, 0, now)
		uassert.ErrorIs(t, err, ErrNotReviewer)
	}
	_, err := v.Clawback(stranger, t0.Add(60*24*time.Hour))
	uassert.ErrorIs(t, err, ErrNotFunder)
	_, err = v.Cancel(builder, now)
	uassert.ErrorIs(t, err, ErrNotFunder)

	assigned := newVault(t, builder, 1)
	uassert.ErrorIs(t, assigned.Claim(stranger, now), ErrNotBuilder)
	urequire.NoError(t, assigned.Claim(builder, now))
	check(t, v)
	check(t, assigned)
}

func TestFunderCanReview(t *testing.T) {
	v := newVault(t, "", 1, funder)
	now := t0.Add(time.Minute)
	urequire.NoError(t, v.Claim(builder, now))
	urequire.NoError(t, v.Submit(builder, 0, "x", now))
	p, err := v.Approve(funder, 0, now)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(1_000_000), p)
}

func TestUnanimousQuorum(t *testing.T) {
	v := newVault(t, "", 3)
	now := t0.Add(time.Minute)
	urequire.NoError(t, v.Claim(builder, now))
	urequire.NoError(t, v.Submit(builder, 0, "x", now))
	p1, _ := v.Approve(rev1, 0, now)
	p2, _ := v.Approve(rev2, 0, now)
	p3, _ := v.Approve(rev3, 0, now)
	uassert.Equal(t, int64(0), p1+p2)
	uassert.Equal(t, int64(1_000_000), p3)
	check(t, v)
}

func TestDeadlineRules(t *testing.T) {
	v := newVault(t, "", 1)
	late := v.Deadline.Add(time.Second)
	uassert.ErrorIs(t, v.Claim(builder, late), ErrExpired)

	v = newVault(t, "", 1)
	urequire.NoError(t, v.Claim(builder, t0))
	uassert.ErrorIs(t, v.Submit(builder, 0, "x", late), ErrExpired)
	_, err := v.Clawback(funder, v.Deadline)
	uassert.ErrorIs(t, err, ErrNotExpired, "deadline itself is still inside the window")
	uassert.False(t, v.CanClawback(v.Deadline))
	uassert.True(t, v.CanClawback(late))
}

func TestClawbackAfterPartialDelivery(t *testing.T) {
	v := newVault(t, "", 1)
	urequire.NoError(t, v.Claim(builder, t0))
	urequire.NoError(t, v.Submit(builder, 0, "x", t0))
	p, _ := v.Approve(rev1, 0, t0)
	uassert.Equal(t, int64(1_000_000), p)

	late := v.Deadline.Add(time.Hour)
	refund, err := v.Clawback(funder, late)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(4_000_000), refund)
	uassert.Equal(t, VaultClawedBack.String(), v.Status.String())
	uassert.Equal(t, MilestoneReleased.String(), v.Milestones[0].Status.String())
	uassert.Equal(t, MilestoneRefunded.String(), v.Milestones[1].Status.String())
	uassert.Equal(t, MilestoneRefunded.String(), v.Milestones[2].Status.String())
	_, err = v.Clawback(funder, late)
	uassert.ErrorIs(t, err, ErrClosed, "no double refund")
	_, err = v.Approve(rev1, 1, late)
	uassert.ErrorIs(t, err, ErrNotActive)
	check(t, v)
}

func TestClawbackRespectsReviewGrace(t *testing.T) {
	v := newVault(t, "", 2)
	urequire.NoError(t, v.Claim(builder, t0))
	onTime := v.Deadline.Add(-time.Minute)
	urequire.NoError(t, v.Submit(builder, 0, "x", onTime))

	inGrace := v.Deadline.Add(ReviewGrace)
	_, err := v.Clawback(funder, inGrace)
	uassert.ErrorIs(t, err, ErrInGrace)

	// Reviewers still settle delivered work inside the grace window.
	v.Approve(rev1, 0, inGrace)
	p, err := v.Approve(rev2, 0, inGrace)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(1_000_000), p)

	// The next milestone was never submitted, so clawback is open now.
	refund, err := v.Clawback(funder, inGrace)
	urequire.NoError(t, err)
	uassert.Equal(t, int64(4_000_000), refund)
	check(t, v)

	// Without reviewer action the grace window ends and the funder recovers all.
	w := newVault(t, "", 2)
	urequire.NoError(t, w.Claim(builder, t0))
	urequire.NoError(t, w.Submit(builder, 0, "x", t0))
	refund, err = w.Clawback(funder, w.Deadline.Add(ReviewGrace+time.Second))
	urequire.NoError(t, err)
	uassert.Equal(t, w.Total, refund)
	check(t, w)
}

func TestCancel(t *testing.T) {
	v := newVault(t, "", 1)
	refund, err := v.Cancel(funder, t0)
	urequire.NoError(t, err)
	uassert.Equal(t, v.Total, refund)
	uassert.Equal(t, VaultCancelled.String(), v.Status.String())
	_, err = v.Cancel(funder, t0)
	uassert.ErrorIs(t, err, ErrNotOpen)
	uassert.ErrorIs(t, v.Claim(builder, t0), ErrNotOpen)
	check(t, v)

	w := newVault(t, "", 1)
	urequire.NoError(t, w.Claim(builder, t0))
	_, err = w.Cancel(funder, t0)
	uassert.ErrorIs(t, err, ErrNotOpen, "claimed vaults cannot be cancelled")

	// An unclaimed vault that expires can be clawed back too.
	x := newVault(t, "", 1)
	refund, err = x.Clawback(funder, x.Deadline.Add(time.Second))
	urequire.NoError(t, err)
	uassert.Equal(t, x.Total, refund)
	check(t, x)
}

// TestConservationRandomized drives many vaults through a deterministic
// pseudo-random sequence of calls from random actors and checks after every
// step that no coin is created or lost.
func TestConservationRandomized(t *testing.T) {
	actors := []address{funder, builder, stranger, rev1, rev2, rev3}
	seed := uint64(42)
	next := func(n int) int {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int((seed >> 33) % uint64(n))
	}
	for round := 0; round < 25; round++ {
		v := newVault(t, "", 1+next(3))
		now := t0
		var moved int64
		for step := 0; step < 40; step++ {
			now = now.Add(time.Duration(next(12)) * time.Hour)
			who := actors[next(len(actors))]
			idx := next(4) - 0
			switch next(6) {
			case 0:
				v.Claim(who, now)
			case 1:
				v.Submit(who, idx, "proof", now)
			case 2:
				p, err := v.Approve(who, idx, now)
				if err == nil {
					moved += p
				}
			case 3:
				v.RequestRevision(who, idx, "fix", now)
			case 4:
				r, err := v.Clawback(who, now)
				if err == nil {
					moved += r
				}
			case 5:
				r, err := v.Cancel(who, now)
				if err == nil {
					moved += r
				}
			}
			check(t, v)
			uassert.Equal(t, v.Released+v.Refunded, moved)
		}
	}
}

func TestRenderHelpers(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "1,234,567.89 GNOT", FormatGNOT(1_234_567_890_000))
	uassert.Equal(t, "-2 GNOT", FormatGNOT(-2_000_000))

	uassert.Equal(t, 0, Percent(0, 10))
	uassert.Equal(t, 50, Percent(5, 10))
	uassert.Equal(t, 99, Percent(999, 1000))
	uassert.Equal(t, 100, Percent(10, 10))
	uassert.Equal(t, 50, Percent(maxInt64/2, maxInt64), "no overflow near int64 max")
	uassert.Equal(t, 0, Percent(5, 0))

	uassert.Equal(t, "█████░░░░░ 50%", ProgressBar(1, 2, 10))
	uassert.Equal(t, "░░░░░░░░░░ 0%", ProgressBar(0, 2, 10))
	uassert.Equal(t, "▰▰▱ 2/3", QuorumMeter(2, 3))
	uassert.Equal(t, "▰ 1/1", QuorumMeter(5, 1))

	v := newVault(t, "", 1)
	uassert.True(t, strings.HasPrefix(Track(v), `<gno-icon name="circle" label="Milestone 1 pending" /> <gno-icon name="chevron-right" />`), Track(v))
	uassert.Equal(t, 3, strings.Count(Track(v), `name="circle"`))
	wf := Waterfall(v)
	uassert.True(t, strings.Contains(wf, "| 2 | Build | 3 GNOT | `████████░░ 80%` | <gno-icon name=\"circle\" /> pending |"), wf)
	uassert.True(t, strings.Contains(wf, "`██████████ 100%`"), wf)

	uassert.Equal(t, "6d 23h left", FormatRemaining(v.Deadline, t0.Add(30*time.Minute)))
	uassert.Equal(t, "2h 5m left", FormatRemaining(t0.Add(125*time.Minute), t0))
	uassert.Equal(t, "deadline passed", FormatRemaining(t0, t0))

	uassert.Equal(t, 13, len([]rune(ShortAddr(funder))))
	uassert.Equal(t, "[https://x\\.dev/pr/1](https://x.dev/pr/1)", ProofLink("https://x.dev/pr/1"))
	uassert.False(t, strings.Contains(ProofLink("javascript:alert(1)"), "]("), "unsafe scheme is not linked")
	uassert.Equal(t, "\\*\\*bold\\*\\*", SafeText("**bold**"))
	uassert.Equal(t, "a\\|b", SafeCell("a|b"))
	uassert.Equal(t, `<gno-icon name="check-circle" /> **completed**`, VaultCompleted.Badge())
	uassert.Equal(t, `<gno-icon name="undo" /> refunded`, MilestoneRefunded.Badge())
}
