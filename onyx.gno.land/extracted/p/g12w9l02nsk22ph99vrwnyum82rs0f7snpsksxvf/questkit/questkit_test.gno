package questkit

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestStatus(t *testing.T) {
	uassert.Equal(t, "open", StatusOpen.String())
	uassert.Equal(t, "expired", StatusExpired.String())
	uassert.Equal(t, "unknown", Status(42).String())
	uassert.True(t, StatusCompleted.IsFinal())
	uassert.False(t, StatusSubmitted.IsFinal())
	uassert.True(t, StatusSubmitted.IsActive())
	s, ok := ParseStatus("submitted")
	uassert.True(t, ok)
	uassert.Equal(t, int(StatusSubmitted), int(s))
	_, ok = ParseStatus("nope")
	uassert.False(t, ok)
}

func TestRanks(t *testing.T) {
	r, next := RankFor(0)
	uassert.Equal(t, "Tavern Regular", r.Name)
	uassert.Equal(t, int64(100), next)
	r, next = RankFor(299)
	uassert.Equal(t, "Apprentice", r.Name)
	uassert.Equal(t, int64(300), next)
	r, next = RankFor(99999)
	uassert.Equal(t, "Legend", r.Name)
	uassert.Equal(t, int64(0), next)
	uassert.Equal(t, "█████░░░░░ 200/300 XP", ProgressBar(200))
	uassert.Equal(t, "██████████ MAX", ProgressBar(5000))
}

func TestQuestXP(t *testing.T) {
	uassert.Equal(t, int64(100), QuestXP(0))
	uassert.Equal(t, int64(100), QuestXP(999_999))
	uassert.Equal(t, int64(150), QuestXP(5_000_000))
	uassert.Equal(t, int64(300), QuestXP(1_000_000_000)) // capped
}

func TestParseTags(t *testing.T) {
	tags, err := ParseTags(" Audit, #gno ,, audit , docs-2 ")
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(tags))
	uassert.Equal(t, "audit", tags[0])
	uassert.Equal(t, "gno", tags[1])
	uassert.Equal(t, "docs-2", tags[2])

	tags, err = ParseTags("")
	uassert.NoError(t, err)
	uassert.Equal(t, 0, len(tags))

	_, err = ParseTags("ok, not ok")
	uassert.ErrorIs(t, err, ErrBadTag)
	_, err = ParseTags("a,b,c,d,e,f")
	uassert.ErrorIs(t, err, ErrTooManyTags)
	_, err = ParseTags("[x](javascript:alert)")
	uassert.ErrorIs(t, err, ErrBadTag)
}

func TestFormatGNOT(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "2 GNOT", FormatGNOT(2_000_000))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))
	uassert.Equal(t, "-0.25 GNOT", FormatGNOT(-250_000))
}

func TestJSONString(t *testing.T) {
	uassert.Equal(t, `"plain"`, JSONString("plain"))
	uassert.Equal(t, `"a\"b\\c\nd\u0001"`, JSONString("a\"b\\c\nd\x01"))
	uassert.Equal(t, `"🍺 ok"`, JSONString("🍺 ok"))
}

func TestHumanDuration(t *testing.T) {
	uassert.Equal(t, "<1m", HumanDuration(30))
	uassert.Equal(t, "42m", HumanDuration(42*60))
	uassert.Equal(t, "5h 12m", HumanDuration(5*3600+12*60))
	uassert.Equal(t, "3d 4h", HumanDuration(3*86400+4*3600+59))
}
