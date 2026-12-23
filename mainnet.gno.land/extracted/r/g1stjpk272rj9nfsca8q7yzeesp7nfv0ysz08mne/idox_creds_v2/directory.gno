package idox_creds_v2

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type RoleDef struct {
	ID          string
	Label       string
	Description string
	Active      bool
}

type VerticalConfig struct {
	ID           string
	Label        string
	Enabled      bool   // true = live for public vaults; false = baked-in / staged
	AllowedRoles string // CSV of role IDs enabled for this contract vertical
}

var (
	roleDirectory *avl.Tree // roleID -> *RoleDef
	verticals     *avl.Tree // verticalID -> *VerticalConfig
)

func initDirectory() {
	if roleDirectory != nil {
		return
	}
	roleDirectory = avl.NewTree()
	verticals = avl.NewTree()

	// Seed default roles across all 4 verticals
	defaults := []RoleDef{
		{ID: "borrower", Label: "Client / Borrower", Description: "Creates and funds milestone escrow vaults", Active: true},
		{ID: "contractor", Label: "Contractor / Builder", Description: "Executes physical or technical milestones", Active: true},
		{ID: "underwriter", Label: "Underwriter / Funder", Description: "Provides pool liquidity and risk sign-off", Active: true},
		{ID: "auditor", Label: "AI / Human Auditor", Description: "Verifies milestone evidence bundles", Active: true},
		{ID: "inspector", Label: "Field / Code Inspector", Description: "Issues municipal or technical sign-offs", Active: true},
		{ID: "grant_applicant", Label: "Grant Recipient", Description: "Receives milestone-based ecosystem or nonprofit grants", Active: true},
		{ID: "dao_contributor", Label: "DAO Contributor", Description: "Delivers DAO treasury bounties and working-group scopes", Active: true},
		{ID: "launchpad_founder", Label: "Launchpad Founder", Description: "Unlocks raised capital via post-launch product milestones", Active: true},
	}
	for i := range defaults {
		d := defaults[i]
		roleDirectory.Set(d.ID, &d)
	}

	// Seed contract verticals (Construction baked in with Enabled: false until regulatory greenlight)
	vDefaults := []VerticalConfig{
		{ID: "grants", Label: "Grants & Ecosystem Funding", Enabled: true, AllowedRoles: "grant_applicant,auditor,underwriter"},
		{ID: "dao_treasury", Label: "DAO Treasury Funding", Enabled: true, AllowedRoles: "dao_contributor,auditor,underwriter"},
		{ID: "launchpad", Label: "Launchpad Milestone Projects", Enabled: true, AllowedRoles: "launchpad_founder,auditor,underwriter"},
		{ID: "construction", Label: "Construction & RWA Rehab (Baked-In)", Enabled: false, AllowedRoles: "borrower,contractor,inspector,auditor,underwriter"},
	}
	for i := range vDefaults {
		v := vDefaults[i]
		verticals.Set(v.ID, &v)
	}
}

// UpsertRole adds a new accepted role or updates an existing role's label/status.
func UpsertRole(cur realm, roleID, label, description string, active bool) {
	initDirectory()
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	id := strings.TrimSpace(roleID)
	if id == "" {
		panic("roleID required")
	}
	roleDirectory.Set(id, &RoleDef{
		ID:          id,
		Label:       label,
		Description: description,
		Active:      active,
	})
}

// ConfigureVertical sets whether a contract vertical is enabled and which roles apply.
func ConfigureVertical(cur realm, verticalID, label string, enabled bool, allowedRolesCSV string) {
	initDirectory()
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	id := strings.TrimSpace(verticalID)
	if id == "" {
		panic("verticalID required")
	}
	verticals.Set(id, &VerticalConfig{
		ID:           id,
		Label:        label,
		Enabled:      enabled,
		AllowedRoles: allowedRolesCSV,
	})
}

// ToggleVerticalRole enables or disables a single role inside a specific contract vertical.
func ToggleVerticalRole(cur realm, verticalID, roleID string, enabled bool) {
	initDirectory()
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	raw := verticals.Get(verticalID)
	if raw == nil {
		panic("vertical not found")
	}
	vc := raw.(*VerticalConfig)

	var updated []string
	found := false
	for _, r := range strings.Split(vc.AllowedRoles, ",") {
		trimmed := strings.TrimSpace(r)
		if trimmed == "" {
			continue
		}
		if trimmed == roleID {
			found = true
			if enabled {
				updated = append(updated, trimmed)
			}
		} else {
			updated = append(updated, trimmed)
		}
	}
	if enabled && !found {
		updated = append(updated, roleID)
	}
	vc.AllowedRoles = strings.Join(updated, ",")
}

func IsRoleAccepted(roleID string) bool {
	initDirectory()
	raw := roleDirectory.Get(roleID)
	if raw == nil {
		return false
	}
	return raw.(*RoleDef).Active
}

func RenderDirectoryJSON() string {
	initDirectory()
	var sb strings.Builder
	sb.WriteString(`{"roles":[`)
	first := true
	roleDirectory.Iterate("", "", func(key string, value any) bool {
		r := value.(*RoleDef)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(ufmt.Sprintf(`{"id":%q,"label":%q,"description":%q,"active":%v}`,
			r.ID, r.Label, r.Description, r.Active))
		return false
	})
	sb.WriteString(`],"verticals":[`)
	first = true
	verticals.Iterate("", "", func(key string, value any) bool {
		v := value.(*VerticalConfig)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(ufmt.Sprintf(`{"id":%q,"label":%q,"enabled":%v,"allowed_roles":%q}`,
			v.ID, v.Label, v.Enabled, v.AllowedRoles))
		return false
	})
	sb.WriteString(`]}`)
	return sb.String()
}
