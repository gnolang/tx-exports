package hall

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score"
)

// Read-only queries for bots, agents and other realms. They need no
// transaction: call them with
//
//	gnokey query vm/qeval -data 'gno.land/r/<ns>/seerhall/hall.Info(1)'
//
// Multi-field results are separated by "|"; a title is always last because
// it may contain any other character. Times are Unix seconds (UTC) and
// amounts are ugnot.

// Info returns a question's summary:
//
//	id|status|closeAt|resolveAt|crowd%|forecasts|bond|title
//
// status is one of: open, closed, awaiting report, reported, disputed,
// final, annulled. crowd% is the rounded mean forecast (0 with no
// forecasts); forecasts is how many players forecast it. Example:
//
//	1|open|1827619200|1830297600|70|1|1000000|Will Gno.land mainnet ...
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

// ForecastOf returns addr's current forecast on question id (1-99), or 0
// if addr has not forecast it.
func ForecastOf(id int, addr address) int {
	if v := getQuestion(id).forecasts.Get(addr.String()); v != nil {
		return v.(int)
	}
	return 0
}

// PlayerInfo returns a player's record:
//
//	rating|level|title|honor|forecasts|scored
//
// forecasts counts questions forecast, scored those already graded. An
// address that never played returns 0|1|Apprentice|0|0|0.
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
