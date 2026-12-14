package hall

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score"
)

// Ask posts a new question. Only hosts can ask: curated questions keep
// ratings meaningful (nobody can farm points on questions they made up).
// closeAt and resolveAt are RFC 3339 times ("2027-03-01T12:00:00Z") or
// dates ("2027-03-01", midnight UTC). details must say exactly how the
// question resolves; it can never be edited.
func Ask(cur realm, title, details, closeAt, resolveAt string) int {
	noCoins(cur)
	caller := cur.Previous().Address()
	if !isHost(caller) {
		panic("only hosts can ask questions")
	}
	title = strings.TrimSpace(title)
	details = strings.TrimSpace(details)
	if len(title) < minTitle || len(title) > maxTitle {
		panic("title must be " + strconv.Itoa(minTitle) + "-" + strconv.Itoa(maxTitle) + " bytes")
	}
	if strings.ContainsAny(title, "\n\r") {
		panic("title must be one line")
	}
	if len(details) > maxDetails {
		panic("details must be at most " + strconv.Itoa(maxDetails) + " bytes")
	}
	t := now()
	c := parseTime(closeAt)
	r := parseTime(resolveAt)
	if c < t+minWindow {
		panic("closeAt must be at least a minute in the future")
	}
	if r < c {
		panic("resolveAt must not be before closeAt")
	}
	lastID++
	q := &Question{
		ID: lastID, Title: title, Details: details, Host: caller,
		CreatedAt: t, CloseAt: c, ResolveAt: r,
		Bond: params.Bond, ChallengeSecs: params.ChallengeSecs, VoteSecs: params.VoteSecs,
		StaleSecs: params.StaleSecs,
	}
	questions.Set(qkey(q.ID), q)
	chain.Emit("QuestionAsked", "id", strconv.Itoa(q.ID), "host", caller.String())
	return q.ID
}

// Forecast sets the caller's probability (1-99, percent) that question id
// resolves YES. It can be changed until forecasting closes; the last
// forecast counts.
func Forecast(cur realm, id int, prob int) {
	noCoins(cur)
	caller := cur.Previous().Address()
	q := getQuestion(id)
	if q.Final != None || now() >= q.CloseAt {
		panic("forecasting is closed for #" + strconv.Itoa(id))
	}
	if caller == q.Host {
		panic("hosts cannot forecast on their own questions")
	}
	if !score.ValidProb(prob) {
		panic("probability must be between 1 and 99")
	}
	p := mustPlayer(caller)
	if old := q.forecasts.Get(caller.String()); old != nil {
		q.sumProb -= int64(old.(int))
	} else {
		if q.forecasts.Size() >= MaxForecasters {
			panic("question #" + strconv.Itoa(id) + " is full")
		}
		p.Forecasts++
	}
	q.forecasts.Set(caller.String(), prob)
	q.sumProb += int64(prob)
	chain.Emit("Forecast", "id", strconv.Itoa(id), "player", caller.String(), "prob", strconv.Itoa(prob))
}

// isHost reports whether a may ask questions.
func isHost(a address) bool { return hosts.Has(a.String()) }

// isElder reports whether a is an elder (may judge regardless of level).
func isElder(a address) bool { return elders.Has(a.String()) }

// noCoins rejects coins sent along with a call that does not take them,
// so nobody loses funds to a typo. (OriginSend only describes this realm's
// receipt when the caller is the wallet itself.)
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && !unsafe.OriginSend().IsZero() {
		panic("this function does not accept coins")
	}
}

// parseTime reads an RFC 3339 time ("2027-03-01T12:00:00Z") or a date
// ("2027-03-01", meaning midnight UTC) and returns Unix seconds.
func parseTime(s string) int64 {
	s = strings.TrimSpace(s)
	if t, err := time.Parse(time.RFC3339, s); err == nil {
		return t.Unix()
	}
	if t, err := time.Parse("2006-01-02", s); err == nil {
		return t.Unix()
	}
	panic("invalid time " + strconv.Quote(s) + ": use 2027-03-01 or 2027-03-01T12:00:00Z")
}
