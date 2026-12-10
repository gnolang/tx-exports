package rubrictest

import (
	"chain"
	"chain/runtime"
	"strconv"
)

// Anti-cheating and levels.
//
// A badge that is granted (by the owner or a moderator, or by passing the
// quiz) starts "provisional". It becomes a full "expert" badge once the
// holder's own settled record in that domain meets the badge bar (5 counted
// votes, 80% agreement). Every badge, earned or not, is withdrawn
// automatically if agreement over the last AutoRevokeWindow counted votes in
// that domain falls below AutoRevokeBelowPercent. Rubric does not try to
// detect AI use or copying: it makes accuracy, with the holder's own stake at
// risk, the thing that keeps a badge.
//
// Levels: rater -> expert (holds any badge) -> appeal-juror (at least
// AppealMinVotes counted votes overall with AppealMinPercent agreement).
// Appeal rounds draw from appeal jurors when enough are eligible; otherwise
// from the usual pool (all raters, or the domain's experts).

const (
	AutoRevokeWindow       = 10 // counted votes looked at
	AutoRevokeBelowPercent = 60 // below this agreement over the window, the badge is withdrawn
	AppealMinVotes         = 10
	AppealMinPercent       = 80

	LevelRater       = "rater"
	LevelExpert      = "expert"
	LevelAppealJuror = "appeal-juror"
	LevelSuspended   = "suspended"
)

func initLevels() {
	suspensions = map[string]*suspension{}
	reviews = map[uint64]address{}
}

// push records the outcome of one counted vote in the rolling window.
func (c *catRecord) push(agreed bool) {
	c.hist <<= 1
	if agreed {
		c.hist |= 1
	}
	c.hist &= (1 << AutoRevokeWindow) - 1
	if c.histN < AutoRevokeWindow {
		c.histN++
	}
}

func (c *catRecord) windowAgreed() int {
	n := 0
	for h := c.hist; h != 0; h >>= 1 {
		n += int(h & 1)
	}
	return n
}

// resetWindow gives who a fresh window in domain (after an automatic
// withdrawal and a new grant).
func resetWindow(who address, domain string) {
	if r := getRater(who); r != nil {
		for _, c := range r.cats {
			if c.category == domain {
				c.hist, c.histN = 0, 0
			}
		}
	}
}

// checkAutoRevoke withdraws who's badge in domain when the last window of
// counted votes agreed too rarely.
func checkAutoRevoke(who address, domain string, cr *catRecord) {
	if cr.histN < AutoRevokeWindow || cr.windowAgreed()*100 >= AutoRevokeBelowPercent*AutoRevokeWindow {
		return
	}
	key := badgeKey(domain, who)
	if BadgeSource(domain, who) == "" {
		return
	}
	delete(badges, key)
	autoRevoked[key] = true
	chain.Emit("AutoRevoke", "rater", who.String(), "domain", domain, "agreed", strconv.Itoa(cr.windowAgreed()), "of", strconv.Itoa(cr.histN))
}

// BadgeLevel is "expert" for a badge earned by results or confirmed by
// them, "provisional" for a granted or quiz badge the record has not yet
// confirmed, and "" when who holds no badge in domain.
func BadgeLevel(domain string, who address) string {
	switch BadgeSource(domain, who) {
	case "":
		return ""
	case BadgeEarned:
		return LevelExpert
	}
	if recordConfirmed(domain, who) {
		return LevelExpert
	}
	return "provisional"
}

// WindowOf returns how many of who's last counted votes in domain agreed
// with the ruling, and how many are recorded (at most AutoRevokeWindow).
func WindowOf(who address, domain string) (agreed, of int) {
	if r := getRater(who); r != nil {
		for _, c := range r.cats {
			if c.category == domain {
				return c.windowAgreed(), c.histN
			}
		}
	}
	return 0, 0
}

// WasAutoRevoked reports whether who's badge in domain was withdrawn for
// low accuracy (until the owner grants it again).
func WasAutoRevoked(who address, domain string) bool { return autoRevoked[badgeKey(domain, who)] }

// countedAgreed totals counted and agreeing votes across all domains.
func countedAgreed(who address) (counted, agreed int) {
	if r := getRater(who); r != nil {
		for _, c := range r.cats {
			counted += c.coherent + c.incoherent + c.near
			agreed += c.coherent + c.near
		}
	}
	return
}

// LevelOf returns who's level: "suspended", "appeal-juror", "expert" or
// "rater"; "" when who is not a registered rater.
func LevelOf(who address) string {
	if getRater(who) == nil {
		return ""
	}
	if court.IsBarred(who) {
		return LevelSuspended
	}
	if counted, agreed := countedAgreed(who); counted >= AppealMinVotes && agreed*100 >= AppealMinPercent*counted {
		return LevelAppealJuror
	}
	for _, d := range Domains {
		if BadgeSource(d, who) != "" {
			return LevelExpert
		}
	}
	return LevelRater
}

// appealJurors lists the registered raters at appeal-juror level; for an
// experts-only case only those who also hold the domain's badge.
func appealJurors(experts bool, category string) []address {
	var out []address
	raters.Iterate("", "", func(k string, _ any) bool {
		a := address(k)
		if LevelOf(a) == LevelAppealJuror && inArea(a, category) && (!experts || BadgeSource(category, a) != "") {
			out = append(out, a)
		}
		return false
	})
	return out
}

// drawPool returns the list a round must be drawn from and whether the draw
// is restricted to it. Experts-only cases always are. Appeal rounds prefer
// appeal jurors when enough are eligible, else fall back to the usual pool.
func drawPool(t *task, id uint64, isAppeal bool) ([]address, bool) {
	var pool []address
	restricted := false
	if t.experts {
		pool, restricted = expertsOf(t.category), true
	} else if areaSetters > 0 {
		pool, restricted = areaPool(t.category), true
	}
	if isAppeal {
		pref := appealJurors(t.experts, t.category)
		if have, _ := court.EligibleCount(id, pref); len(pref) > 0 && have >= mustSize(id) {
			return pref, true
		}
	}
	return pool, restricted
}

// ---------- removal rule ----------

// A rater can be suspended only by the owner, only with a written reason
// and the case ids behind it, both stored on chain for anyone to read. A
// suspended rater is never drawn onto a new jury, keeps their stake (it
// stays withdrawable) and may appeal once, by paying ReviewFee, which
// becomes the reward of a fresh jury (not including the owner or the
// rater) asked "reinstate or keep suspended".

const (
	ReviewFee    = 2 * MinReward // reward of the review jury, paid by the suspended rater
	maxReasonLen = 300
	maxCasesLen  = 100

	SuspendActive     = "suspended"
	SuspendReinstated = "reinstated"
	SuspendUpheld     = "upheld"
)

type suspension struct {
	rater      address
	reason     string
	cases      string
	at         int64
	status     string
	appealed   bool
	reviewCase uint64
}

var (
	suspensions map[string]*suspension // address -> latest suspension
	reviews     map[uint64]address     // review case id -> suspended rater
)

// SuspensionInfo is the public record of a suspension.
type SuspensionInfo struct {
	Rater      address
	Reason     string
	Cases      string // case ids the reason refers to, e.g. "3,5,9"
	At         int64
	Status     string // "suspended", "upheld" (after review) or "reinstated"
	Appealed   bool
	ReviewCase uint64
}

func (s *suspension) info() SuspensionInfo {
	return SuspensionInfo{Rater: s.rater, Reason: s.reason, Cases: s.cases, At: s.at, Status: s.status, Appealed: s.appealed, ReviewCase: s.reviewCase}
}

func validCaseList(s string) bool {
	if s == "" || len(s) > maxCasesLen {
		return false
	}
	digit := false
	for i := 0; i < len(s); i++ {
		switch c := s[i]; {
		case c >= '0' && c <= '9':
			digit = true
		case c == ',' && digit && i+1 < len(s):
			digit = false
		default:
			return false
		}
	}
	return digit
}

// Suspend bars a rater from new juries. reason is 10 to 300 characters,
// caseIDs a comma-separated list of case ids such as "3,5,9" (each must be
// an existing case). Owner only.
func Suspend(cur realm, who address, reason, caseIDs string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if getRater(who) == nil {
		panic("not a registered rater")
	}
	if len(reason) < 10 || len(reason) > maxReasonLen {
		panic("the reason must be 10 to 300 characters")
	}
	if !validCaseList(caseIDs) {
		panic("caseIDs must be a comma-separated list of case ids, at most 100 characters")
	}
	for _, p := range splitCommas(caseIDs) {
		n, err := strconv.ParseUint(p, 10, 64)
		if err != nil || n == 0 || n > court.CaseCount() {
			panic("unknown case id " + p)
		}
	}
	if s := suspensions[who.String()]; s != nil && (s.status == SuspendActive || s.status == SuspendUpheld) {
		panic("already suspended")
	}
	must(court.SetBarred(who, true))
	suspensions[who.String()] = &suspension{rater: who, reason: reason, cases: caseIDs, at: runtime.ChainHeight(), status: SuspendActive}
	chain.Emit("Suspend", "rater", who.String(), "cases", caseIDs)
}

func splitCommas(s string) []string {
	var out []string
	start := 0
	for i := 0; i <= len(s); i++ {
		if i == len(s) || s[i] == ',' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return out
}

// Reinstate lifts a suspension. Owner only.
func Reinstate(cur realm, who address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	s := suspensions[who.String()]
	if s == nil || (s.status != SuspendActive && s.status != SuspendUpheld) {
		panic("not suspended")
	}
	must(court.SetBarred(who, false))
	s.status = SuspendReinstated
	chain.Emit("Reinstate", "rater", who.String())
}

// Suspension returns the latest suspension record of who.
func SuspensionOf(who address) (SuspensionInfo, bool) {
	s := suspensions[who.String()]
	if s == nil {
		return SuspensionInfo{}, false
	}
	return s.info(), true
}

// Suspensions lists every suspension record (current and past).
func Suspensions() []SuspensionInfo {
	var out []SuspensionInfo
	raters.Iterate("", "", func(k string, _ any) bool {
		if s := suspensions[k]; s != nil {
			out = append(out, s.info())
		}
		return false
	})
	return out
}

// AppealSuspension lets a suspended rater ask a fresh jury, once, whether
// to reinstate them. Send exactly ReviewFee: it is the jury's reward. The
// jury never includes the rater or the owner.
func AppealSuspension(cur realm) uint64 {
	caller := cur.Previous().Address()
	paid := receive0(cur)
	s := suspensions[caller.String()]
	if s == nil || s.status != SuspendActive {
		panic("you are not under a suspension you can appeal")
	}
	if s.appealed {
		panic("a suspension can be appealed only once")
	}
	if paid != ReviewFee {
		panic("send exactly " + itoa64(ReviewFee) + " ugnot: the review jury's reward")
	}
	t := &task{
		kind: KindAB, format: FormatText, category: "general",
		question: "Should this rater be reinstated?",
		prompt:   "Rater " + caller.String() + " was suspended. Reason given: " + s.reason + " Cases named: " + s.cases + ".",
		answerA:  "Reinstate the rater",
		answerB:  "Keep the rater suspended",
		rubric:   "Vote A if the reason and the named cases do not justify the suspension. Vote B if they do.",
		requester: caller,
	}
	id := openCase(t, paid, caller, owner.Owner())
	tasks.Set(caseKey(id), t)
	open.Set(caseKey(id), true)
	s.appealed, s.reviewCase = true, id
	reviews[id] = caller
	assertSolvent()
	chain.Emit("AppealSuspension", "rater", caller.String(), "case", u64s(id))
	return id
}

// finishReview applies a settled review case: ruling 1 (A) reinstates.
func finishReview(id uint64, ruling int) {
	who, ok := reviews[id]
	if !ok {
		return
	}
	delete(reviews, id)
	s := suspensions[who.String()]
	if s == nil {
		return
	}
	if ruling == 1 {
		must(court.SetBarred(who, false))
		s.status = SuspendReinstated
	} else {
		s.status = SuspendUpheld
	}
	chain.Emit("ReviewDone", "rater", who.String(), "ruling", strconv.Itoa(ruling))
}
