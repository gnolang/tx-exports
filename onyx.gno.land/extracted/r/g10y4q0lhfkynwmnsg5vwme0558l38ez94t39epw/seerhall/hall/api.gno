package hall

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score"
)

// Read-only helpers for bots and agents (vm/qeval). Fields are separated
// by "|"; titles are last because they may contain anything else.

// Info: id|status|closeAt|resolveAt|crowd%|forecasts|bond|title
func Info(id int) string {
	q := getQuestion(id)
	avg, n := q.crowd()
	return strings.Join([]string{
		strconv.Itoa(q.ID), q.status(now()),
		strconv.FormatInt(q.CloseAt, 10), strconv.FormatInt(q.ResolveAt, 10),
		strconv.Itoa(avg), strconv.Itoa(n), strconv.FormatInt(q.Bond, 10), q.Title,
	}, "|")
}

// Details returns a question's resolution criteria.
func Details(id int) string { return getQuestion(id).Details }

// OpenQuestions returns the ids of questions open for forecasting, newest
// first, comma-separated: at most 100, among the newest scanLimit questions.
func OpenQuestions() string {
	t := now()
	var ids []string
	scanned := 0
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		if q.status(t) == "open" {
			ids = append(ids, strconv.Itoa(q.ID))
		}
		scanned++
		return len(ids) >= 100 || scanned >= scanLimit
	})
	return strings.Join(ids, ",")
}

// NeedsScoring returns the ids of settled questions with forecasts still
// to score (call Score on them), newest first, comma-separated.
func NeedsScoring() string {
	var ids []string
	scanned := 0
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		if q.needsScoring() {
			ids = append(ids, strconv.Itoa(q.ID))
		}
		scanned++
		return len(ids) >= 100 || scanned >= scanLimit
	})
	return strings.Join(ids, ",")
}

// ForecastOf returns addr's forecast on question id, or 0.
func ForecastOf(id int, addr address) int {
	if v := getQuestion(id).forecasts.Get(addr.String()); v != nil {
		return v.(int)
	}
	return 0
}

// PlayerInfo: rating|level|title|honor|forecasts|scored
func PlayerInfo(addr address) string {
	var rating, honor int64
	var forecasts, scored int
	if p := getPlayer(addr); p != nil {
		rating, honor, forecasts, scored = p.Rating, p.Honor, p.Forecasts, p.Scored
	}
	lvl := score.Level(rating)
	return strings.Join([]string{
		strconv.FormatInt(rating, 10), strconv.Itoa(lvl), score.Title(lvl),
		strconv.FormatInt(honor, 10), strconv.Itoa(forecasts), strconv.Itoa(scored),
	}, "|")
}

// RealmAddress is where deposits are held while questions are being settled.
func RealmAddress() string { return chain.PackageAddress(pkgPath).String() }

// QuestionCount returns the number of questions ever asked.
func QuestionCount() int { return lastID }
