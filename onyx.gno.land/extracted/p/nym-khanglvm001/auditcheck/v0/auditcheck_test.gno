package auditcheck

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	validSrcHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	validRepHash = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

var (
	auditorA = testutils.TestAddress("auditorA")
	auditorB = testutils.TestAddress("auditorB")
	auditorC = testutils.TestAddress("auditorC")
)

func baseParams() Params {
	return Params{
		ID:           1,
		PkgPath:      "gno.land/r/nym-khanglvm001/crosscheck",
		SourceHash:   validSrcHash,
		ReportHash:   validRepHash,
		ToolVersion:  "0.1.0",
		Counts:       SeverityCounts{Critical: 0, High: 0, Medium: 0, Low: 0},
		StorageBytes: 12000,
		Summary:      "Clean AST audit",
		Auditor:      auditorA,
		Now:          time.Unix(1700000000, 0),
	}
}

func TestSeverityGrading(t *testing.T) {
	uassert.Equal(t, "A", (SeverityCounts{}).Grade())
	uassert.Equal(t, "A", (SeverityCounts{Low: 3}).Grade())
	uassert.Equal(t, "B", (SeverityCounts{Medium: 1}).Grade())
	uassert.Equal(t, "B", (SeverityCounts{Medium: 4, Low: 2}).Grade())
	uassert.Equal(t, "C", (SeverityCounts{High: 1}).Grade())
	uassert.Equal(t, "C", (SeverityCounts{High: 1, Medium: 5}).Grade())
	uassert.Equal(t, "D", (SeverityCounts{High: 2}).Grade())
	uassert.Equal(t, "F", (SeverityCounts{Critical: 1}).Grade())
	uassert.Equal(t, "F", (SeverityCounts{Critical: 1, High: 3}).Grade())
}

func TestNewReportValidation(t *testing.T) {
	r, err := NewReport(baseParams())
	urequire.NoError(t, err)
	uassert.Equal(t, "A", r.Grade())
	uassert.Equal(t, "active", r.Status())
	uassert.Equal(t, int64(1200000), r.DeployDepositUgnot())
	urequire.NoError(t, r.CheckInvariants())

	// Uppercase hex is normalized to lowercase.
	pUpper := baseParams()
	pUpper.SourceHash = strings.ToUpper(validSrcHash)
	rUpper, err := NewReport(pUpper)
	urequire.NoError(t, err)
	uassert.Equal(t, validSrcHash, rUpper.SourceHash)
}

func assertErr(t *testing.T, want, got error) {
	t.Helper()
	urequire.True(t, got != nil, "expected error: "+want.Error())
	uassert.Equal(t, want.Error(), got.Error())
}

func TestNewReportRejectsBadInputs(t *testing.T) {
	badPkg := baseParams()
	badPkg.PkgPath = "github.com/not/gno"
	_, err := NewReport(badPkg)
	assertErr(t, ErrInvalidPkgPath, err)

	traversalPkg := baseParams()
	traversalPkg.PkgPath = "gno.land/r/a/../b"
	_, err = NewReport(traversalPkg)
	assertErr(t, ErrInvalidPkgPath, err)

	badHash := baseParams()
	badHash.SourceHash = "short"
	_, err = NewReport(badHash)
	assertErr(t, ErrInvalidDigest, err)

	nonHex := baseParams()
	nonHex.ReportHash = strings.Repeat("z", 64)
	_, err = NewReport(nonHex)
	assertErr(t, ErrInvalidDigest, err)

	negCount := baseParams()
	negCount.Counts.High = -1
	_, err = NewReport(negCount)
	assertErr(t, ErrInvalidCounts, err)

	negBytes := baseParams()
	negBytes.StorageBytes = -5
	_, err = NewReport(negBytes)
	assertErr(t, ErrInvalidStorageBytes, err)

	overflowBytes := baseParams()
	overflowBytes.StorageBytes = maxInt64
	_, err = NewReport(overflowBytes)
	assertErr(t, ErrInvalidStorageBytes, err)

	longSummary := baseParams()
	longSummary.Summary = strings.Repeat("a", MaxSummaryLen+1)
	_, err = NewReport(longSummary)
	assertErr(t, ErrSummaryTooLong, err)

	badVer := baseParams()
	badVer.ToolVersion = ""
	_, err = NewReport(badVer)
	assertErr(t, ErrInvalidToolVersion, err)

	badAddr := baseParams()
	badAddr.Auditor = address("not-a-valid-address")
	_, err = NewReport(badAddr)
	assertErr(t, ErrInvalidAuditor, err)
}

func TestEndorseRules(t *testing.T) {
	r, err := NewReport(baseParams())
	urequire.NoError(t, err)

	// No self-endorsement.
	assertErr(t, ErrSelfEndorse, r.Endorse(auditorA))
	// Invalid address rejected.
	assertErr(t, ErrInvalidEndorser, r.Endorse(address("")))
	// Peer endorsement succeeds.
	urequire.NoError(t, r.Endorse(auditorB))
	uassert.True(t, r.HasEndorser(auditorB))
	// Duplicate endorsement rejected.
	assertErr(t, ErrAlreadyEndorsed, r.Endorse(auditorB))
	// Second peer succeeds.
	urequire.NoError(t, r.Endorse(auditorC))
	uassert.Equal(t, 2, len(r.Endorsers))
	urequire.NoError(t, r.CheckInvariants())
}

func TestRevokeRules(t *testing.T) {
	r, err := NewReport(baseParams())
	urequire.NoError(t, err)

	now := time.Unix(1700001000, 0)
	// Non-auditor cannot revoke.
	assertErr(t, ErrNotAuditor, r.Revoke(auditorB, "fake", now))
	// Reason length enforced.
	assertErr(t, ErrReasonTooLong, r.Revoke(auditorA, strings.Repeat("x", MaxReasonLen+1), now))
	// Original auditor revokes cleanly.
	urequire.NoError(t, r.Revoke(auditorA, "superseded by v0.2.0", now))
	uassert.Equal(t, "revoked", r.Status())
	uassert.Equal(t, "superseded by v0.2.0", r.RevokeReason)
	// Double revoke rejected.
	assertErr(t, ErrAlreadyRevoked, r.Revoke(auditorA, "again", now))
	// Cannot endorse revoked report.
	assertErr(t, ErrAlreadyRevoked, r.Endorse(auditorB))
}

func TestDigestAndPkgPathHelpers(t *testing.T) {
	uassert.True(t, IsValidDigest(validSrcHash))
	uassert.False(t, IsValidDigest(strings.ToUpper(validSrcHash)))
	uassert.False(t, IsValidDigest(validSrcHash[:63]))
	uassert.True(t, IsValidPkgPath("gno.land/p/nym-khanglvm001/auditcheck/v0"))
	uassert.True(t, IsValidPkgPath("gno.land/r/nym-khanglvm001/crosscheck"))
	uassert.False(t, IsValidPkgPath("gno.land/r/"))
	uassert.False(t, IsValidPkgPath("gno.land/r/bad path"))
}

func TestPaginationHelpers(t *testing.T) {
	w := NormalizePage(0, 0, 20, 50)
	uassert.Equal(t, 1, w.Page)
	uassert.Equal(t, 20, w.PageSize)
	uassert.Equal(t, 0, w.Offset)

	w2 := NormalizePage(3, 100, 20, 50)
	uassert.Equal(t, 3, w2.Page)
	uassert.Equal(t, 50, w2.PageSize)
	uassert.Equal(t, 100, w2.Offset)

	q := ParsePageQuery("page=2&size=15", 20, 50)
	uassert.Equal(t, 2, q.Page)
	uassert.Equal(t, 15, q.PageSize)
	uassert.Equal(t, 15, q.Offset)
}

func TestMarkdownAndFormattingHelpers(t *testing.T) {
	row := EscapeMarkdownTableRow("pkg|inject", "clean")
	uassert.True(t, strings.Contains(row, `pkg\|inject`), row)
	uassert.Equal(t, "1.2 GNOT", FormatGNOT(1_200_000))
	uassert.Equal(t, "0.0005 GNOT", FormatGNOT(500))
	uassert.Equal(t, "aaaaaaaaaaaa", ShortHash(validSrcHash))
	uassert.True(t, strings.Contains(GradeBadge("A"), "Grade A"))
	uassert.True(t, strings.Contains(GradeBadge("F"), "Grade F"))
}

func TestCheckInvariantsDetectsCorruption(t *testing.T) {
	r, err := NewReport(baseParams())
	urequire.NoError(t, err)

	r.Endorsers = append(r.Endorsers, auditorA)
	assertErr(t, ErrSelfEndorse, r.CheckInvariants())
	r.Endorsers = nil

	r.Counts.Critical = -1
	assertErr(t, ErrInvalidCounts, r.CheckInvariants())
	r.Counts.Critical = 0

	r.SourceHash = "short"
	assertErr(t, ErrInvalidDigest, r.CheckInvariants())
	r.SourceHash = validSrcHash

	r.StorageBytes = -10
	assertErr(t, ErrInvalidStorageBytes, r.CheckInvariants())
	r.StorageBytes = 100
	urequire.NoError(t, r.CheckInvariants())
}

func TestEndorserLimitAndFormatEdgeCases(t *testing.T) {
	r, err := NewReport(baseParams())
	urequire.NoError(t, err)
	for i := 0; i < MaxEndorsers; i++ {
		peer := testutils.TestAddress("peer-" + string(rune('a'+(i%26))) + string(rune('0'+(i/26))))
		urequire.NoError(t, r.Endorse(peer))
	}
	extra := testutils.TestAddress("peer-overflow")
	assertErr(t, ErrEndorserLimit, r.Endorse(extra))

	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "-1.5 GNOT", FormatGNOT(-1_500_000))
	uassert.Equal(t, "short", ShortAddr(address("short")))
}
