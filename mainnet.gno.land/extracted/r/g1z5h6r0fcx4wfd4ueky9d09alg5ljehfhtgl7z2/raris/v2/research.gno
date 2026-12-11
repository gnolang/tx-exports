package raris

import (
	"chain"
	"strings"
)

const (
	maxCandidates            = 8
	recommendationLife int64 = 3_600
)

type receipt struct {
	strategy string
	kind     string
	report   report
}

type assessment struct {
	id             string
	rank           int64
	risk           int64
	confidence     int64
	score          int64
	reason         string
	wrappedReserve int64
	tokenReserve   int64
}

type decision struct {
	owner       address
	signer      address
	when        int64
	budget      int64
	spent       int64
	choice      string
	risk        int64
	confidence  int64
	receipts    []receipt
	assessments []assessment
}

var nextRunID int64
var runs = make(map[int64]*decision)
var evidenceKinds = []string{"market", "risk", "liquidity", "diligence"}

// SetEvidencePublisher lets the treasury owner pin a specific publisher.
// Calling with an empty address removes the pin for this evidence category.
func SetEvidencePublisher(cur realm, id, kind string, publisher address) {
	owner := noCoins(cur)
	v := getVault(owner)
	getStrategy(id)
	if !sourceKind(kind) {
		panic("unknown evidence kind")
	}
	key := id + "/" + kind
	if publisher == "" {
		delete(v.evidencePublishers, key)
	} else {
		v.evidencePublishers[key] = publisher
	}
	chain.Emit("EvidencePublisherSet", "owner", string(owner), "strategy", id, "kind", kind, "publisher", string(publisher))
}

func candidateList(ids string) []assessment {
	if len(ids) > maxCandidates*25 {
		panic("too many candidates")
	}
	list := strings.Split(ids, ",")
	if len(list) > maxCandidates {
		panic("too many candidates")
	}
	result := make([]assessment, 0, len(list))
	seen := make(map[string]bool)
	for _, id := range list {
		s := getStrategy(id)
		if seen[id] || !s.enabled {
			panic("duplicate or disabled candidate")
		}
		seen[id] = true
		// Give more research priority to abnormally high advertised yields.
		rank := s.yield
		if rank > 1_500 {
			rank += 1_500
		}
		row := assessment{id: id, rank: rank, risk: 100, reason: "not-allowlisted"}
		i := len(result)
		result = append(result, row)
		for i > 0 && (result[i-1].rank < rank || result[i-1].rank == rank && result[i-1].id > id) {
			result[i] = result[i-1]
			i--
		}
		result[i] = row
	}
	return result
}

// RunResearch screens up to eight comma-separated strategy IDs. It pays for
// usable evidence and stores a recommendation or abstention in the same tx.
func RunResearch(cur realm, owner address, ids string, budget int64) int64 {
	signer := noCoins(cur)
	v := getVault(owner)
	authorize(v, owner, signer)
	if !validMoney(budget) || budget > v.limits.research {
		panic("research run limit exceeded")
	}
	at := now()
	if budget > available(v, at) {
		panic("research budget exceeds treasury balance or daily limit")
	}
	d := &decision{owner: owner, signer: signer, when: at, budget: budget, assessments: candidateList(ids)}
	// Once a candidate passes screening, reserve enough to finish a review.
	reviewCosts := make([]int64, len(d.assessments))
	var reserved int64
	for i := range d.assessments {
		row := &d.assessments[i]
		if !v.allowed[row.id] {
			continue
		}
		risk := availableEvidence(v, row.id, "risk", at)
		if risk.revision == 0 {
			row.reason = "missing-risk"
			continue
		}
		left := d.budget - d.spent
		if risk.cost > left {
			row.reason = "insufficient-screening-budget"
			continue
		}
		if risk.cost > left-reserved {
			row.reason = "budget-reserved-for-review"
			continue
		}
		buyEvidence(0, cur, v, d, row.id, "risk")
		row.risk = risk.value
		if row.risk > v.limits.maxRisk {
			row.reason = "risk-limit"
			continue
		}
		row.reason = "risk-screened"
		cost := reviewCost(v, row, at, d.budget-d.spent)
		reviewCosts[i] = cost
		if cost > 0 && (reserved == 0 || cost < reserved) {
			reserved = cost
		}
	}

	// Spend the reserve on a complete review before attempting any other bundle.
	for i, cost := range reviewCosts {
		if cost > 0 && cost <= d.budget-d.spent {
			evaluate(0, cur, v, d, &d.assessments[i], at)
			break
		}
	}

	var best int64
	for i := range d.assessments {
		row := &d.assessments[i]
		if row.reason == "risk-screened" {
			evaluate(0, cur, v, d, row, at)
		}
		if row.reason == "eligible" && (d.choice == "" || row.score > best) {
			d.choice = row.id
			d.risk = row.risk
			d.confidence = row.confidence
			best = row.score
		}
	}
	nextRunID++
	runs[nextRunID] = d
	v.runIDs = append(v.runIDs, nextRunID)
	chain.Emit("ResearchCompleted", "owner", string(owner), "run", number(nextRunID), "selected", d.choice,
		"ugnot", number(d.spent), "risk", number(d.risk), "confidence", number(d.confidence))
	return nextRunID
}

func reviewCost(v *vault, row *assessment, at, budget int64) int64 {
	s := strategies[row.id]
	if s.swapToken != "" {
		row.wrappedReserve, row.tokenReserve = poolBalances(s)
		if row.wrappedReserve <= 0 || row.tokenReserve <= 0 {
			row.reason = "pool-unfunded"
			return 0
		}
	} else if !currentQuote(s, at) {
		row.reason = "stale-quote"
		return 0
	}
	liquidity := availableEvidence(v, row.id, "liquidity", at)
	diligence := availableEvidence(v, row.id, "diligence", at)
	if liquidity.revision == 0 || diligence.revision == 0 {
		row.reason = "missing-liquidity-or-diligence"
		return 0
	}
	required := liquidity.cost + diligence.cost
	if required > budget {
		row.reason = "insufficient-evidence-budget"
		return 0
	}
	market := availableEvidence(v, row.id, "market", at)
	if market.cost <= budget-required {
		return required + market.cost
	}
	return required
}

func evaluate(_ int, rlm realm, v *vault, d *decision, row *assessment, at int64) {
	liquidity := availableEvidence(v, row.id, "liquidity", at)
	diligence := availableEvidence(v, row.id, "diligence", at)
	if liquidity.cost+diligence.cost > d.budget-d.spent {
		row.reason = "insufficient-evidence-budget"
		return
	}
	buyEvidence(0, rlm, v, d, row.id, "liquidity")
	buyEvidence(0, rlm, v, d, row.id, "diligence")
	market := buyEvidence(0, rlm, v, d, row.id, "market")
	// Scores from market, liquidity and diligence are favorable when high.
	row.risk = (2*row.risk + (100 - liquidity.value) + (100 - diligence.value)) / 4
	row.confidence = (liquidity.value*4 + diligence.value*4 + market.value*2) / 10
	if row.risk > v.limits.maxRisk || row.confidence < v.limits.minConfidence {
		row.reason = "policy-rejected"
		return
	}
	y := strategies[row.id].yield
	if y > 1_500 {
		y = 1_500
	}
	row.score = y + 10*row.confidence - 20*row.risk
	row.reason = "eligible"
}

func availableEvidence(v *vault, id, kind string, at int64) report {
	s := strategies[id]
	r := s.reports[kind]
	pin := v.evidencePublishers[id+"/"+kind]
	if r.revision == 0 || r.publisher != s.providers[kind] || r.expires <= at ||
		pin != "" && r.publisher != pin {
		return report{}
	}
	return r
}

func evidenceCurrent(v *vault, d *decision, at int64) bool {
	for _, receipt := range d.receipts {
		if receipt.strategy != d.choice {
			continue
		}
		current := availableEvidence(v, d.choice, receipt.kind, at)
		if current.revision != receipt.report.revision || current.publisher != receipt.report.publisher {
			return false
		}
	}
	return true
}

func buyEvidence(_ int, rlm realm, v *vault, d *decision, id, kind string) report {
	r := availableEvidence(v, id, kind, d.when)
	if r.revision == 0 || r.cost > d.budget-d.spent {
		return report{}
	}
	debit(v, r.cost, d.when)
	d.spent += r.cost
	d.receipts = append(d.receipts, receipt{id, kind, r})
	send(0, rlm, r.publisher, r.cost)
	return r
}
