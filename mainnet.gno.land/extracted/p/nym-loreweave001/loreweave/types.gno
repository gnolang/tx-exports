package loreweave

import (
	"errors"
	"strings"
	"time"
)

// Entity type constants.
const (
	TypeCharacter = "character"
	TypePlace     = "place"
	TypeEvent     = "event"
	TypeItem      = "item"
	TypeConcept   = "concept"
	TypeFaction   = "faction"
)

// Default Canon voting thresholds.
const (
	DefaultQuorum      = 3
	DefaultApprovalPct = 66
)

// Proof-of-Lore contribution weights.
const (
	ScoreEntityCreated = 5
	ScoreRelationAdded = 3
	ScoreCanonPromoted = 15
	ScoreVoteCast      = 1
)

// Input length and cardinality bounds to prevent storage bloat.
const (
	MaxWorldIDLen    = 32
	MaxNameLen       = 80
	MaxDescLen       = 2000
	MaxTagsPerEntity = 8
	MaxTagLen        = 24
	MaxTagsCSVLen    = 256
	MaxRelTypeLen    = 32
	MaxRelDescLen    = 500
)

// World represents an isolated lore universe with its own Canon quorum settings.
type World struct {
	ID               string
	Name             string
	Description      string
	Creator          address
	CreatedAt        time.Time
	CanonQuorum      int
	CanonApprovalPct int
	EntityCount      int
	RelationCount    int
	CanonCount       int
}

// Entity represents a node in a World's knowledge graph.
// Once IsCanon is true, the entity is locked and cannot be edited in place.
type Entity struct {
	ID          string
	WorldID     string
	Type        string
	Name        string
	Description string
	Creator     address
	CreatedAt   time.Time
	UpdatedAt   time.Time
	Tags        []string
	Upvotes     int
	Downvotes   int
	Score       int
	IsCanon     bool
}

// Relation represents a directed typed edge between two entities in the same World.
// Once IsCanon is true, the relation is locked.
type Relation struct {
	ID           string
	WorldID      string
	FromID       string
	ToID         string
	RelationType string
	Description  string
	Creator      address
	CreatedAt    time.Time
	Upvotes      int
	Downvotes    int
	Score        int
	IsCanon      bool
}

// ContributorStats tracks Proof-of-Lore contribution metrics for an address.
type ContributorStats struct {
	Address         address
	EntitiesCreated int
	RelationsAdded  int
	CanonCount      int
	VotesCast       int
	LoreScore       int
}

// Clone returns a safe value copy of an Entity, including a copied Tags slice.
func (e Entity) Clone() Entity {
	cp := e
	if len(e.Tags) > 0 {
		cp.Tags = make([]string, len(e.Tags))
		copy(cp.Tags, e.Tags)
	} else {
		cp.Tags = nil
	}
	return cp
}

// AllEntityTypes returns the canonical ordered list of supported entity types.
func AllEntityTypes() []string {
	return []string{
		TypeCharacter,
		TypePlace,
		TypeEvent,
		TypeItem,
		TypeConcept,
		TypeFaction,
	}
}

// IsValidEntityType checks whether t is one of the supported entity types.
func IsValidEntityType(t string) bool {
	switch t {
	case TypeCharacter, TypePlace, TypeEvent, TypeItem, TypeConcept, TypeFaction:
		return true
	default:
		return false
	}
}

// NormalizeSlug lowercases, trims, and validates a slug (lowercase a-z, 0-9, '-', '_').
// Spaces are converted to hyphens. Returns empty string if no valid characters remain.
func NormalizeSlug(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if s == "" {
		return ""
	}
	var b strings.Builder
	prevSep := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		isAlphaNum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if isAlphaNum {
			b.WriteByte(c)
			prevSep = false
		} else if c == '-' || c == '_' || c == ' ' {
			if b.Len() > 0 && !prevSep {
				if c == ' ' {
					b.WriteByte('-')
				} else {
					b.WriteByte(c)
				}
				prevSep = true
			}
		}
	}
	out := b.String()
	out = strings.TrimRight(out, "-_")
	return out
}

// NormalizeTag normalizes a single tag into lowercase alphanumeric + hyphen format.
func NormalizeTag(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if s == "" {
		return ""
	}
	var b strings.Builder
	prevDash := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		isAlphaNum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if isAlphaNum {
			b.WriteByte(c)
			prevDash = false
		} else if (c == '-' || c == ' ' || c == '_') && b.Len() > 0 && !prevDash {
			b.WriteByte('-')
			prevDash = true
		}
	}
	return strings.TrimRight(b.String(), "-")
}

// ParseTagsCSV parses a comma-separated tag list into normalized, deduplicated tags.
// Enforces MaxTagsPerEntity and MaxTagLen without using Go maps.
func ParseTagsCSV(csv string) ([]string, error) {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil, nil
	}
	if len(csv) > MaxTagsCSVLen {
		return nil, errors.New("tags CSV exceeds maximum length")
	}
	parts := strings.Split(csv, ",")
	out := make([]string, 0, len(parts))
	for _, raw := range parts {
		tag := NormalizeTag(raw)
		if tag == "" {
			continue
		}
		if len(tag) > MaxTagLen {
			return nil, errors.New("tag exceeds maximum length")
		}
		dup := false
		for _, existing := range out {
			if existing == tag {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		if len(out) >= MaxTagsPerEntity {
			return nil, errors.New("too many tags on entity")
		}
		out = append(out, tag)
	}
	return out, nil
}

// ValidateWorldInput validates inputs for CreateWorld.
func ValidateWorldInput(id, name, desc string, quorum, approvalPct int) error {
	if id == "" {
		return errors.New("world ID is required")
	}
	if len(id) > MaxWorldIDLen {
		return errors.New("world ID exceeds maximum length")
	}
	name = strings.TrimSpace(name)
	if name == "" {
		return errors.New("world name is required")
	}
	if len(name) > MaxNameLen {
		return errors.New("world name exceeds maximum length")
	}
	if len(strings.TrimSpace(desc)) > MaxDescLen {
		return errors.New("world description exceeds maximum length")
	}
	if quorum < 1 {
		return errors.New("canon quorum must be at least 1")
	}
	if approvalPct < 50 || approvalPct > 100 {
		return errors.New("canon approval percentage must be between 50 and 100")
	}
	return nil
}

// ValidateEntityInput validates inputs for CreateEntity / UpdateEntity.
func ValidateEntityInput(entityType, name, desc string, tags []string) error {
	if !IsValidEntityType(entityType) {
		return errors.New("invalid entity type")
	}
	name = strings.TrimSpace(name)
	if name == "" {
		return errors.New("entity name is required")
	}
	if len(name) > MaxNameLen {
		return errors.New("entity name exceeds maximum length")
	}
	desc = strings.TrimSpace(desc)
	if desc == "" {
		return errors.New("entity description is required")
	}
	if len(desc) > MaxDescLen {
		return errors.New("entity description exceeds maximum length")
	}
	if len(tags) > MaxTagsPerEntity {
		return errors.New("too many tags on entity")
	}
	for _, t := range tags {
		if t == "" || len(t) > MaxTagLen {
			return errors.New("invalid tag length")
		}
	}
	return nil
}

// ValidateRelationInput validates inputs for CreateRelation.
func ValidateRelationInput(relType, desc string) error {
	if relType == "" {
		return errors.New("relation type is required")
	}
	if len(relType) > MaxRelTypeLen {
		return errors.New("relation type exceeds maximum length")
	}
	if len(strings.TrimSpace(desc)) > MaxRelDescLen {
		return errors.New("relation description exceeds maximum length")
	}
	return nil
}
