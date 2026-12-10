package rubrictest

import (
	"chain"
	"strconv"

	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// Domain tracks. Every task belongs to one of a fixed list of domains (its
// category). Per domain the owner sets the first-panel size (3, 5 or 7), the
// minimum reward and whether only expert-badge holders may be drawn.
//
// A badge is address + domain + how it was earned, nothing else. It is
// earned when the realm's own settled-case records show at least
// BadgeMinVotes counted votes in the domain with at least BadgeMinPercent
// agreement, or granted by the owner or a moderator (for example after a
// private, off-chain check of credentials). Only the owner can revoke a
// granted badge. No personal data or documents are ever stored here.

const (
	BadgeMinVotes   = 5  // counted votes in a domain for an earned badge
	BadgeMinPercent = 80 // agreement with the final ruling, in percent
	scoreTolerance  = 1  // score votes this close to the ruling are neither rewarded nor penalized

	BadgeEarned  = "earned"
	BadgeGranted = "granted"
	BadgeQuiz    = "quiz" // passed the domain qualification quiz
)

// Domains is the fixed list, in display order.
var Domains = []string{"medical", "legal", "finance", "coding", "education", "customer-support", "general"}

type domainSetting struct {
	size       int   // jurors in the first panel: 3, 5 or 7
	minReward  int64 // ugnot
	minRate    int64 // ugnot per juror-hour: reward / panel / minutes * 60 must reach it
	expertOnly bool
}

var (
	domainSettings map[string]*domainSetting
	badges         map[string]string // domain + "/" + address -> BadgeGranted or BadgeQuiz
	autoRevoked    map[string]bool   // domain + "/" + address: badge withdrawn for low accuracy
)

func initDomains() {
	domainSettings = map[string]*domainSetting{}
	badges = map[string]string{}
	autoRevoked = map[string]bool{}
	for _, d := range Domains {
		s := &domainSetting{size: 3, minReward: MinReward, minRate: 2 * MinReward}
		if d == "medical" || d == "legal" || d == "finance" {
			s.size, s.minReward, s.minRate, s.expertOnly = 5, 2*MinReward, 5*MinReward, true
		}
		domainSettings[d] = s
	}
}

func isDomain(d string) bool {
	_, ok := domainSettings[d]
	return ok
}

// settingFor returns the settings of a category. A category outside the
// list (only the owner's direct NewTask can use one) gets the plain defaults.
func settingFor(category string) domainSetting {
	if s, ok := domainSettings[category]; ok {
		return *s
	}
	return domainSetting{size: 3, minReward: MinReward, minRate: 2 * MinReward}
}

// DomainInfo is one domain's current settings.
type DomainInfo struct {
	Name       string
	Panel      int
	MinReward  int64
	MinRate    int64 // ugnot per juror-hour
	ExpertOnly bool
}

// DomainSettings lists every domain with its settings.
func DomainSettings() []DomainInfo {
	var out []DomainInfo
	for _, d := range Domains {
		s := domainSettings[d]
		out = append(out, DomainInfo{Name: d, Panel: s.size, MinReward: s.minReward, MinRate: s.minRate, ExpertOnly: s.expertOnly})
	}
	return out
}

// SetDomain sets a domain's first-panel size (3, 5 or 7), minimum reward
// (at least MinReward), minimum hourly rate per juror (ugnot per hour, see
// MinRewardFor) and experts-only switch. It applies to requests
// approved after the change. Owner only.
func SetDomain(cur realm, domain string, panel int, minReward, minRate int64, expertOnly bool) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	s, ok := domainSettings[domain]
	if !ok {
		panic("unknown domain")
	}
	if panel != 3 && panel != 5 && panel != 7 {
		panic("panel must be 3, 5 or 7")
	}
	if minReward < MinReward || minReward > jury.MaxAmount {
		panic("minimum reward must be at least " + itoa64(MinReward) + " ugnot")
	}
	if minRate < 0 || minRate > jury.MaxAmount {
		panic("invalid minimum hourly rate")
	}
	s.size, s.minReward, s.minRate, s.expertOnly = panel, minReward, minRate, expertOnly
	chain.Emit("SetDomain", "domain", domain, "panel", strconv.Itoa(panel), "minReward", itoa64(minReward), "minRate", itoa64(minRate), "expertOnly", strconv.FormatBool(expertOnly))
}

// ---------- badges ----------

func badgeKey(domain string, who address) string { return domain + "/" + who.String() }

// earnedBadge reports whether the settled-case record of who in domain
// qualifies: at least BadgeMinVotes counted votes and BadgeMinPercent
// agreement. A vote counts when it was revealed on a case that had a ruling;
// it agrees when it matched the ruling or was within the score tolerance.
func earnedBadge(domain string, who address) bool {
	if autoRevoked[badgeKey(domain, who)] {
		return false
	}
	return recordConfirmed(domain, who)
}

// recordConfirmed reports whether the settled record of who in domain meets
// the badge bar (BadgeMinVotes counted votes, BadgeMinPercent agreement).
func recordConfirmed(domain string, who address) bool {
	r := getRater(who)
	if r == nil {
		return false
	}
	for _, c := range r.cats {
		if c.category == domain {
			counted := c.coherent + c.incoherent + c.near
			return counted >= BadgeMinVotes && (c.coherent+c.near)*100 >= BadgeMinPercent*counted
		}
	}
	return false
}

// BadgeSource says how who holds the expert badge of domain: "granted",
// "earned", or "" when they do not hold it.
func BadgeSource(domain string, who address) string {
	if s := badges[badgeKey(domain, who)]; s != "" {
		return s
	}
	if earnedBadge(domain, who) {
		return BadgeEarned
	}
	return ""
}

// HasBadge reports whether who holds the expert badge of domain.
func HasBadge(domain string, who address) bool { return BadgeSource(domain, who) != "" }

// Badge is one badge of one address.
type Badge struct {
	Domain string
	Source string // "granted", "quiz" or "earned"
	Level  string // "provisional" until the record confirms it, then "expert"
}

// BadgesOf lists the badges an address holds.
func BadgesOf(who address) []Badge {
	var out []Badge
	for _, d := range Domains {
		if s := BadgeSource(d, who); s != "" {
			out = append(out, Badge{Domain: d, Source: s, Level: BadgeLevel(d, who)})
		}
	}
	return out
}

// GrantBadge gives who the expert badge of domain, for example after a
// private, off-chain review of their credentials. Owner or moderator.
func GrantBadge(cur realm, who address, domain string) {
	caller := cur.Previous().Address()
	assertStaff(caller)
	noCoins(cur)
	if !who.IsValid() {
		panic("invalid address")
	}
	if !isDomain(domain) {
		panic("unknown domain")
	}
	key := badgeKey(domain, who)
	if autoRevoked[key] { // a fresh start after an automatic withdrawal
		delete(autoRevoked, key)
		resetWindow(who, domain)
	}
	badges[key] = BadgeGranted
	chain.Emit("GrantBadge", "rater", who.String(), "domain", domain, "by", caller.String())
}

// RevokeBadge removes a granted badge. Owner only. A badge earned through
// results cannot be revoked: it simply follows the record.
func RevokeBadge(cur realm, who address, domain string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if _, ok := badges[badgeKey(domain, who)]; !ok {
		panic("no granted badge to revoke")
	}
	delete(badges, badgeKey(domain, who))
	chain.Emit("RevokeBadge", "rater", who.String(), "domain", domain)
}

// expertsOf lists registered raters who hold the badge of domain. The pool is
// capped (Config.MaxJurors) so this is cheap.
func expertsOf(domain string) []address {
	var out []address
	raters.Iterate("", "", func(k string, _ any) bool {
		a := address(k)
		if BadgeSource(domain, a) != "" && inArea(a, domain) {
			out = append(out, a)
		}
		return false
	})
	return out
}

// ExpertsWaiting returns how many more eligible experts a case needs before
// its next round can be drawn (0 when it is not an experts-only case, is
// already drawn, or has enough).
func ExpertsWaiting(id uint64) int {
	t := getTaskOrNil(id)
	if t == nil || !t.experts {
		return 0
	}
	ci, ok := court.Case(id)
	if !ok || ci.Phase != jury.PhaseOpen {
		return 0
	}
	need, _ := court.RoundSizeOf(id)
	have, _ := court.EligibleCount(id, expertsOf(t.category))
	if have >= need {
		return 0
	}
	return need - have
}

func getTaskOrNil(id uint64) *task {
	v := tasks.Get(caseKey(id))
	if v == nil {
		return nil
	}
	return v.(*task)
}

// ---------- opening a case with the domain's rules ----------

// openCase creates the jury case for t and keeps the requester and approver
// off its juries. It applies the domain's panel size and experts-only switch,
// and lets score votes one point from the ruling pass without penalty.
func openCase(t *task, reward int64, kept ...address) uint64 {
	s := settingFor(t.category)
	options := t.validate()
	o := jury.CaseOpts{Options: options, Reward: reward, Size: s.size, Restricted: s.expertOnly}
	if t.kind == KindScore {
		o.Tolerance = scoreTolerance
	}
	if t.kind == KindRank {
		o.Rank = t.rankCount()
	}
	id, err := court.NewCaseWith(o)
	must(err)
	var ex []address
	for _, a := range kept {
		if a.IsValid() {
			ex = append(ex, a)
		}
	}
	if len(ex) > 0 {
		must(court.Exclude(id, ex...))
	}
	t.experts, t.panel = s.expertOnly, s.size
	return id
}


// Estimated minutes per juror a requester can pick. The estimate is the
// requester's own and is not measured: time cannot be proven on chain, so
// Rubric pays per task and only shows an hourly figure.
var allowedMinutes = []int{3, 5, 10, 20, 30, 60}

func validMinutes(m int) bool {
	for _, a := range allowedMinutes {
		if a == m {
			return true
		}
	}
	return false
}

// MinRewardFor returns the smallest reward (ugnot) the realm accepts for a
// task in domain with the given estimated minutes per juror: the larger of
// the domain's minimum reward and the minimum hourly rate times the panel
// size times the hours (rounded up).
func MinRewardFor(domain string, minutes int) int64 {
	s := settingFor(domain)
	need := (s.minRate*int64(s.size)*int64(minutes) + 59) / 60
	if need < s.minReward {
		need = s.minReward
	}
	return need
}

// HourlyRate returns the estimated pay per juror-hour in ugnot for a
// reward, panel size and estimated minutes (0 when minutes is 0).
func HourlyRate(reward int64, panel, minutes int) int64 {
	if panel <= 0 || minutes <= 0 {
		return 0
	}
	return reward * 60 / (int64(panel) * int64(minutes))
}
