package idox_v2

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

type ContractTemplate struct {
	ID              string
	Title           string
	Category        string
	MilestoneTitles []string
	RequiredBadges  []string
	SplitBps        []int64 // must sum to 10000
	RubricCID       string
	Active          bool
}

var (
	templates      *avl.Tree // templateID -> *ContractTemplate
	vaultTemplates *avl.Tree // vaultID.String() -> templateID + "|" + agreementCID
)

func initTemplates() {
	if templates == nil {
		templates = avl.NewTree()
	}
	if vaultTemplates == nil {
		vaultTemplates = avl.NewTree()
	}
}

// RegisterTemplate saves a semi-populated contract blueprint with locked milestone
// splits (in bps summing to 10000) and required trade/role badges.
func RegisterTemplate(
	cur realm,
	templateID string,
	title string,
	category string,
	milestoneTitles []string,
	requiredBadges []string,
	splitBps []int64,
	rubricCID string,
) {
	initTemplates()
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: only admin can register templates")
	}
	if strings.TrimSpace(templateID) == "" || len(milestoneTitles) == 0 {
		panic("invalid template parameters")
	}
	if len(milestoneTitles) != len(requiredBadges) || len(milestoneTitles) != len(splitBps) {
		panic("template slice lengths must match")
	}

	var sum int64
	for _, bps := range splitBps {
		if bps <= 0 {
			panic("split bps must be positive")
		}
		sum += bps
	}
	if sum != 10000 {
		panic("split bps must sum to 10000")
	}

	templates.Set(templateID, &ContractTemplate{
		ID:              templateID,
		Title:           title,
		Category:        category,
		MilestoneTitles: milestoneTitles,
		RequiredBadges:  requiredBadges,
		SplitBps:        splitBps,
		RubricCID:       rubricCID,
		Active:          true,
	})
}

// CreateVaultFromTemplate hydrates a semi-populated template with deal-specific
// variables (projectTitle, contractor, totalUgnot, agreementCID) and funds escrow.
func CreateVaultFromTemplate(
	cur realm,
	templateID string,
	projectTitle string,
	contractor address,
	totalUgnot int64,
	agreementCID string,
) uint64 {
	initTemplates()
	v := templates.Get(templateID)
	if v == nil {
		panic("contract template not found")
	}
	tpl := v.(*ContractTemplate)
	if !tpl.Active {
		panic("contract template is inactive")
	}
	if totalUgnot <= 0 {
		panic("totalUgnot must be positive")
	}

	n := len(tpl.SplitBps)
	allocations := make([]int64, n)
	var allocated int64
	for i := 0; i < n; i++ {
		if i == n-1 {
			allocations[i] = totalUgnot - allocated // absorb any integer rounding remainder
		} else {
			allocations[i] = (totalUgnot * tpl.SplitBps[i]) / 10000
			allocated += allocations[i]
		}
	}

	title := projectTitle
	if strings.TrimSpace(title) == "" {
		title = tpl.Title
	}

	vaultID := CreateVault(cur, title, contractor, tpl.MilestoneTitles, tpl.RequiredBadges, allocations)
	vaultTemplates.Set(strconv.FormatUint(vaultID, 10), templateID+"|"+agreementCID)
	return vaultID
}

func renderJSONTemplates(res *mux.ResponseWriter, req *mux.Request) {
	initTemplates()
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	templates.Iterate("", "", func(key string, value any) bool {
		t := value.(*ContractTemplate)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(ufmt.Sprintf(
			`{"id":%q,"title":%q,"category":%q,"rubric_cid":%q,"active":%v,"milestones":%d}`,
			t.ID, t.Title, t.Category, t.RubricCID, t.Active, len(t.MilestoneTitles),
		))
		return false
	})
	sb.WriteString("]")
	res.Write(sb.String())
}

func renderJSONPending(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	vaults.Iterate("", "", func(key string, value any) bool {
		v := value.(*ProjectVault)
		for _, m := range v.Milestones {
			if m.Status == StatusSubmitted {
				if !first {
					sb.WriteString(",")
				}
				first = false
				sb.WriteString(ufmt.Sprintf(
					`{"vault_id":%d,"vault_title":%q,"milestone_id":%d,"milestone_title":%q,"required_badge":%q,"allocation":%d,"proof_hash":%q,"contractor":%q}`,
					v.ID, v.Title, m.ID, m.Title, m.RequiredBadge, m.Allocation, m.ProofHash, v.Contractor.String(),
				))
			}
		}
		return false
	})
	sb.WriteString("]")
	res.Write(sb.String())
}
