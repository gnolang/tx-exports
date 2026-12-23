package idox_v2

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

func registerJSONRoutes(router *mux.Router) {
	router.HandleFunc("json/policy", renderJSONPolicy)
	router.HandleFunc("json/vaults", renderJSONVaults)
	router.HandleFunc("json/vault/{id}", renderJSONVaultDetail)
	router.HandleFunc("json/builder/{addr}", renderJSONBuilderProfile)
	router.HandleFunc("json/audits", renderJSONAudits)
	router.HandleFunc("json/templates", renderJSONTemplates)
	router.HandleFunc("json/pending", renderJSONPending)
}

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	s = strings.ReplaceAll(s, "\r", "\\r")
	s = strings.ReplaceAll(s, "\t", "\\t")
	return s
}

func statusCodeString(s MilestoneStatus) string {
	switch s {
	case StatusPending:
		return "PENDING"
	case StatusSubmitted:
		return "SUBMITTED"
	case StatusApproved:
		return "APPROVED"
	case StatusRejected:
		return "REJECTED"
	default:
		return "UNKNOWN"
	}
}

func renderJSONPolicy(res *mux.ResponseWriter, req *mux.Request) {
	out := ufmt.Sprintf(
		`{"adminAddr":"%s","agentAddr":"%s","maxSinglePayout":%d,"dailySpendLimit":%d,"dailySpent":%d,"cooldownBlocks":%d,"requireBadgeMatch":%t,"paused":%t,"vaultCount":%d,"profileCount":%d,"auditCount":%d}`,
		jsonEscape(adminAddr.String()),
		jsonEscape(policy.AgentAddr.String()),
		policy.MaxSinglePayout,
		policy.DailySpendLimit,
		dailySpent,
		policy.CooldownBlocks,
		policy.RequireBadgeMatch,
		policy.IsPaused(),
		vaults.Size(),
		profiles.Size(),
		len(auditLogs),
	)
	res.Write(out)
}

func renderJSONVaults(res *mux.ResponseWriter, req *mux.Request) {
	var items []string
	vaults.Iterate("", "", func(key string, value any) bool {
		v := value.(*ProjectVault)
		paid := countApprovedMilestones(v)
		item := ufmt.Sprintf(
			`{"id":%d,"title":"%s","sponsor":"%s","contractor":"%s","totalEscrowed":%d,"releasedAmount":%d,"milestoneCount":%d,"approvedCount":%d,"createdBlock":%d}`,
			v.ID,
			jsonEscape(v.Title),
			jsonEscape(v.Sponsor.String()),
			jsonEscape(v.Contractor.String()),
			v.TotalEscrowed.Amount,
			v.ReleasedAmount,
			len(v.Milestones),
			paid,
			v.CreatedBlock,
		)
		items = append(items, item)
		return false
	})
	res.Write(`{"vaults":[` + strings.Join(items, ",") + `]}`)
}

func renderJSONVaultDetail(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write(`{"error":"invalid_project_id"}`)
		return
	}
	v := findVault(id)
	if v == nil {
		res.Write(`{"error":"vault_not_found"}`)
		return
	}

	var ms []string
	for _, m := range v.Milestones {
		hasBadge := contractorHasBadge(v.Contractor, m.RequiredBadge)
		ms = append(ms, ufmt.Sprintf(
			`{"id":%d,"title":"%s","requiredBadge":"%s","hasRequiredBadge":%t,"allocation":%d,"status":"%s","proofHash":"%s","auditNote":"%s"}`,
			m.ID,
			jsonEscape(m.Title),
			jsonEscape(m.RequiredBadge),
			hasBadge,
			m.Allocation,
			statusCodeString(m.Status),
			jsonEscape(m.ProofHash),
			jsonEscape(m.AuditNote),
		))
	}

	out := ufmt.Sprintf(
		`{"id":%d,"title":"%s","sponsor":"%s","contractor":"%s","totalEscrowed":%d,"releasedAmount":%d,"createdBlock":%d,"milestones":[%s]}`,
		v.ID,
		jsonEscape(v.Title),
		jsonEscape(v.Sponsor.String()),
		jsonEscape(v.Contractor.String()),
		v.TotalEscrowed.Amount,
		v.ReleasedAmount,
		v.CreatedBlock,
		strings.Join(ms, ","),
	)
	res.Write(out)
}

func renderJSONBuilderProfile(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	raw := profiles.Get(addrStr)
	if raw == nil {
		res.Write(`{"error":"builder_not_found"}`)
		return
	}
	p := raw.(*BuilderProfile)

	var badges []string
	p.Badges.Iterate("", "", func(key string, value any) bool {
		b := value.(*Badge)
		badges = append(badges, ufmt.Sprintf(
			`{"id":"%s","name":"%s","issuer":"%s","issuedBlock":%d}`,
			jsonEscape(b.ID),
			jsonEscape(b.Name),
			jsonEscape(b.Issuer.String()),
			b.IssuedBlock,
		))
		return false
	})

	out := ufmt.Sprintf(
		`{"address":"%s","handle":"%s","completedTasks":%d,"totalEarned":%d,"reputationScore":%d,"badges":[%s]}`,
		jsonEscape(p.Addr.String()),
		jsonEscape(p.Handle),
		p.CompletedTasks,
		p.TotalEarned,
		p.ReputationScore,
		strings.Join(badges, ","),
	)
	res.Write(out)
}

func renderJSONAudits(res *mux.ResponseWriter, req *mux.Request) {
	var entries []string
	for i := len(auditLogs) - 1; i >= 0; i-- {
		log := auditLogs[i]
		entries = append(entries, ufmt.Sprintf(
			`{"blockHeight":%d,"projectID":%d,"milestoneID":%d,"action":"%s","reason":"%s"}`,
			log.BlockHeight,
			log.ProjectID,
			log.MilestoneID,
			jsonEscape(log.Action),
			jsonEscape(log.Reason),
		))
	}
	res.Write(`{"audits":[` + strings.Join(entries, ",") + `]}`)
}
