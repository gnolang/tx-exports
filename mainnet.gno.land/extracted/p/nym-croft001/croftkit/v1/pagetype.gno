package croftkit

import (
	"errors"
	"strconv"
	"strings"
)

// Page types supported by Croft (DEC-006).
const (
	PageTypePortfolio = "portfolio"
	PageTypePersonal  = "portfolio" // alias kept for backward compatibility
	PageTypeProject   = "project"
	PageTypeEvent     = "event"
	PageTypeCommunity = "community"
	PageTypeCampaign  = "campaign"
	DefaultPageType   = PageTypePortfolio

	MaxTags     = 5
	MaxTagChars = 24
)

// AllPageTypes returns the supported page types in canonical display order.
func AllPageTypes() []string {
	return []string{
		PageTypeCommunity,
		PageTypeEvent,
		PageTypeProject,
		PageTypeCampaign,
		PageTypePortfolio,
	}
}

// NormalizePageType maps legacy aliases (e.g. "personal") to their canonical type.
func NormalizePageType(t string) string {
	s := strings.ToLower(strings.TrimSpace(t))
	if s == "personal" {
		return PageTypePortfolio
	}
	return s
}

// IsValidPageType reports whether t is a recognized Croft page type.
func IsValidPageType(t string) bool {
	switch NormalizePageType(t) {
	case PageTypePortfolio, PageTypeProject, PageTypeEvent, PageTypeCommunity, PageTypeCampaign:
		return true
	default:
		return false
	}
}

// PageTypeLabel returns the icon + human label for a page type.
func PageTypeLabel(t string) string {
	switch NormalizePageType(t) {
	case PageTypeProject:
		return "🚀 Project"
	case PageTypeEvent:
		return "📅 Event"
	case PageTypeCommunity:
		return "🏛️ Community"
	case PageTypeCampaign:
		return "🎯 Campaign"
	default:
		return "💼 Portfolio"
	}
}

// ParseTags validates and normalizes a comma-separated tag list (<= MaxTags).
func ParseTags(raw string) ([]string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, nil
	}
	parts := strings.Split(trimmed, ",")
	seen := make(map[string]bool, len(parts))
	tags := make([]string, 0, len(parts))
	for _, p := range parts {
		tag := strings.ToLower(strings.TrimSpace(p))
		if tag == "" {
			continue
		}
		if err := ValidateTag(tag); err != nil {
			return nil, err
		}
		if seen[tag] {
			continue
		}
		if len(tags) >= MaxTags {
			return nil, errors.New("at most " + strconv.Itoa(MaxTags) + " tags are allowed")
		}
		seen[tag] = true
		tags = append(tags, tag)
	}
	return tags, nil
}

// ValidateTag checks that a single tag is 2..MaxTagChars lowercase ASCII/digits/'-'.
func ValidateTag(tag string) error {
	if len(tag) < 2 || len(tag) > MaxTagChars {
		return errors.New("tag '" + tag + "' must be 2.." + strconv.Itoa(MaxTagChars) + " characters")
	}
	for i := 0; i < len(tag); i++ {
		c := tag[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' {
			return errors.New("tag '" + tag + "' may contain only lowercase letters, digits, '-'")
		}
	}
	if tag[0] == '-' || tag[len(tag)-1] == '-' {
		return errors.New("tag '" + tag + "' cannot start or end with '-'")
	}
	return nil
}

// ProjectTemplateVariants returns the 3 project starter template variants
// (matching UI/ref/{technical,creative,research}-project.html).
func ProjectTemplateVariants() []string {
	return []string{"technical", "creative", "research", "swarm"}
}

// ProjectTemplateLabel returns the display label for a project template variant.
func ProjectTemplateLabel(variant string) string {
	switch variant {
	case "creative":
		return "🎨 Project: Creative"
	case "research":
		return "🔬 Project: Research"
	case "swarm":
		return "🤖 Project: Agent Swarm"
	default:
		return "⚙️ Project: Technical"
	}
}

// ProjectStarterTemplate returns a valid Croftfile for one of the 3 project
// templates: "technical" (Atlas Sync), "creative" (Solstice Conservatory),
// or "research" (Watershed Atlas).
func ProjectStarterTemplate(variant string) string {
	switch variant {
	case "creative":
		return `title: Solstice Conservatory — Creative Project
type: project
tags: design, creative, exhibition
theme: oak
widget: hero | Solstice Conservatory :: Identity, wayfinding, and seasonal field monograph for an urban conservatory. :: Exhibition Guide=https://gno.land :: 🎨 Creative Project
widget: services | The Problem :: Visitors struggled to navigate six glasshouse biomes without interrupting quiet contemplation. ; The Approach :: Patinated brass wayfinding markers paired with tactile seasonal monographs. ; What Changed :: Self-guided exploration time rose 40% with zero digital screen clutter.
widget: showcase | Brass Biome Markers=https://gno.land | fabrication | Hand-etched directional markers across six biomes ; Seasonal Field Monograph=https://docs.gno.land | print | Illustrated botanical pocket guide updated quarterly ; Whisper Audio Medallions=/r/nym-croft001/croft/v1 | live | Ambient botanical stories triggered at key exhibits
widget: roadmap | [done] Spatial audit & typography study ; [active] Brass fabrication & print proof ; [planned] Autumn conservatory opening
widget: links | Studio Archive=https://gno.land ; Design Notes=https://docs.gno.land
widget: feed
widget: guestbook | max=200
widget: donate | amounts=1,5
`
	case "research":
		return `title: Watershed Atlas — Research Project
type: project
tags: research, open-data, ecology
theme: moss
widget: hero | Watershed Atlas :: Community water clarity tracking and open datasets across six urban creeks. :: Open Dataset=https://gno.land :: 🔬 Research Project
widget: services | The Problem :: Municipal water reports lagged months behind storm runoff events in neighborhood creeks. ; The Method :: Volunteer field sampling paired with quarterly lab verification and open protocols. ; What Changed :: Published 18 months of calibrated turbidity data used in 3 local policy briefs.
widget: showcase | Illustrated Field Protocol=https://docs.gno.land | v1.2 | Step-by-step sampling handbook for citizen scientists ; Quarterly Lab Verification=https://gno.land | verified | Cross-checked lab assay results published every quarter ; Neighborhood Policy Briefs=/r/nym-croft001/croft/v1 | live | Actionable watershed summaries for city councils
widget: roadmap | [done] Baseline sampling across 6 creeks ; [active] Q4 lab cross-verification ; [planned] Open API & watershed map release
widget: poll
widget: links | Field Protocol=https://docs.gno.land ; Open Data=https://gno.land
widget: feed
widget: donate | amounts=1,5
widget: guestbook | max=200
`
	case "swarm":
		return `title: Gnosh Swarm — Multi-Agent Orchestration
type: project
tags: agents, gnosh, swarm, gno
theme: ember
widget: hero | Gnosh Swarm :: Multi-agent task orchestration coordinating GnoVM sessions against a shared on-chain plan and live Croft storefront. :: Gnosh AI=https://gnosh.ai :: 🤖 Agent Swarm
widget: services | Task Tree in mem :: Agents push and pop task frames in Gno so every todo is claimed and completed once. ; Verifiable Output :: Every swarm run publishes test results and status updates directly on-chain.
widget: showcase | Coordinator Realm=/r/nym-croft001/croft/v1 | live | Shared on-chain task ledger and public storefront ; Gnosh Harness=https://gnosh.ai | active | Local GnoVM agent harness with call-stack memory
widget: code | sh :: gnosh --mcp gnomcp "Claim next open todo, run gno test ./..., and post update to croft"
widget: roadmap | [done] Shared Gno task realm & schema ; [active] Parallel Gnosh worker sessions ; [planned] Automated verification & bounty payout
widget: poll | Next swarm capability? :: Automated PR Audits ; Testnet Monitor ; Continuous Fuzzing
widget: links | Gnosh AI=https://gnosh.ai ; Gno.land=https://gno.land ; gnomcp=https://mcp.gno.dev
widget: feed
widget: donate | amounts=1,5
`
	default:
		return `title: Atlas Sync — Technical Project
type: project
tags: systems, local-first, gno
theme: ember
widget: hero | Atlas Sync :: Local-first state sync engine for offline-ready web and on-chain apps. :: GitHub Repo=https://github.com/gnolang/gno :: ⚙️ Technical Project
widget: services | The Problem :: Client apps break or drop edits when networks flake or tabs go offline. ; The Architecture :: Deterministic CRDT merge layer with schema-safe adapters and replayable logs. ; What Changed :: Sub-10ms local writes with conflict-free reconciliation on reconnect.
widget: showcase | Deterministic Conflict Merge=/r/nym-croft001/croft/v1 | core | Pure state reducer with zero non-deterministic merge edges ; Schema-Safe Adapters=https://docs.gno.land | v0.4 | Typed storage bindings with automatic migration checks ; Time-Travel Inspector=https://github.com/gnolang/gno | beta | Inspect and replay state diffs across commits
widget: code | go :: engine := sync.New(schema)\nengine.Apply(delta) // deterministic merge
widget: roadmap | [done] Deterministic CRDT core & fuzz tests ; [active] Schema-safe adapters & Gno.land demo ; [planned] v1.0 release & benchmarks
widget: poll
widget: links | Docs=https://docs.gno.land ; GitHub=https://github.com/gnolang/gno
widget: feed
widget: donate | amounts=1,5
`
	}
}

// StarterTemplate returns a valid, ready-to-apply starter Croftfile for pageType.
func StarterTemplate(pageType string) string {
	switch NormalizePageType(pageType) {
	case PageTypeProject:
		return ProjectStarterTemplate("technical")
	case PageTypeEvent:
		return `title: Luna Lights Fest — On-Chain Event
type: event
tags: event, festival, meetup, gno
theme: ember
widget: hero | Luna Lights Fest :: A compact night of live demos, music, and on-chain community — RSVP & check in with Adena. :: Venue & Map=https://gno.land :: 🎟️ Tickets Open
widget: rsvp
widget: schedule | 18:00 Doors & Check-In (Main Stage) ; 19:00 Opening Demos & Keynotes (Hall A) ; 21:00 Main Set & Lightning Talks (Main Stage) || General Admission (Free RSVP) ; Builder Demo Slot (5 min live realm) ; After-Party Q&A (Open Floor)
widget: faq | Do I need GNOT to RSVP? :: A small GNOT gas fee and refundable storage deposit are required to RSVP on Gno.land. ; Can I stay anonymous? :: Yes — use JoinPrivate to reserve a seat without displaying your address.
`
	case PageTypeCommunity:
		return `title: Builders Guild Hub
type: community
tags: dao, guild, builders
theme: moss
widget: hero | Builders Guild :: Open community coordinating packages, reviews, and discussions on Gno.land. :: Docs=https://docs.gno.land :: 🏛️ Member Feed Active
widget: feed
widget: poll
widget: links | Docs=https://docs.gno.land ; GitHub=https://github.com/gnolang/gno
`
	case PageTypeCampaign:
		return `title: Small Acts, Immense Change
type: campaign
tags: fundraising, grant, impact
theme: ember
widget: tipjar | amounts=10,25,50 ; goal=50 ; label=Small Acts, Immense Change.
widget: roadmap | [done] Community syllabus & outreach ; [goal] 50 GNOT funding sprint ; [planned] Open-source release & impact report
widget: feed
`
	default:
		return `title: Alice — Product Designer & Gno Builder
type: portfolio
tags: gno, design, builder, portfolio
theme: ember
widget: hero | Hello! I'm Alice :: Product designer & Gno smart-contract builder based in Lagos. Crafting zero-hosting on-chain web experiences. :: Talk with me=https://github.com/deyoungjohn/croft :: 🟢 Available for work
widget: experience | Lead Gno Builder @ Croft (2025 - Present) ; Senior Product Designer @ Studio (2022 - 2025) ; Frontend Engineer @ Web3 Labs (2020 - 2022) || Gnome Tavern Finalist (2026) ; 50+ Projects Shipped (6+ Years) ; 10+ Live Gno Realms (Gno.land)
widget: services | Gno Realm Architecture :: End-to-end Interrealm v2 realms with zero external hosting. ; Product & gnoweb Design :: Clean, scannable markdown UIs with interactive txlink flows.
widget: showcase | Croft Platform=/r/nym-croft001/croft/v1 | live | Composable on-chain page platform with untrusted plugin sandboxing ; Croft Poll=/r/nym-croft001/poll/v1 | live | 1-address-1-vote on-chain signaling widget ; Croft RSVP=/r/nym-croft001/rsvp/v1 | live | Capacity-capped event seats with deposit-fair cancellation ; Mode B Home=/r/nym-croft001/home/v1 | live | Standalone realm composing Croft widgets directly
widget: links | GitHub=https://github.com/deyoungjohn/croft ; Gno.land=https://gno.land
widget: feed
widget: guestbook | max=200
widget: tipjar | amounts=1,5
`
	}
}

// PageTypeEmoji returns the bare default emoji for a Croft page type.
func PageTypeEmoji(t string) string {
	switch NormalizePageType(t) {
	case PageTypeCommunity:
		return "🏛️"
	case PageTypeEvent:
		return "📅"
	case PageTypeProject:
		return "🚀"
	case PageTypeCampaign:
		return "🎯"
	default:
		return "💼"
	}
}
