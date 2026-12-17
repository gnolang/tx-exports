package loreweave

import (
	"strconv"
	"strings"
)

const hexDigits = "0123456789abcdef"

// EscapeJSON escapes a string for safe inclusion inside JSON double quotes.
func EscapeJSON(s string) string {
	var b strings.Builder
	b.Grow(len(s) + 8)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func writeJSONString(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(EscapeJSON(s))
	b.WriteByte('"')
}

func writeJSONBool(b *strings.Builder, v bool) {
	if v {
		b.WriteString("true")
	} else {
		b.WriteString("false")
	}
}

func writeWorldJSON(b *strings.Builder, w World) {
	b.WriteString(`{"id":`)
	writeJSONString(b, w.ID)
	b.WriteString(`,"name":`)
	writeJSONString(b, w.Name)
	b.WriteString(`,"description":`)
	writeJSONString(b, w.Description)
	b.WriteString(`,"creator":`)
	writeJSONString(b, w.Creator.String())
	b.WriteString(`,"canon_quorum":`)
	b.WriteString(strconv.Itoa(w.CanonQuorum))
	b.WriteString(`,"canon_approval_pct":`)
	b.WriteString(strconv.Itoa(w.CanonApprovalPct))
	b.WriteString(`,"entity_count":`)
	b.WriteString(strconv.Itoa(w.EntityCount))
	b.WriteString(`,"relation_count":`)
	b.WriteString(strconv.Itoa(w.RelationCount))
	b.WriteString(`,"canon_count":`)
	b.WriteString(strconv.Itoa(w.CanonCount))
	b.WriteByte('}')
}

func writeEntityJSON(b *strings.Builder, e Entity) {
	b.WriteString(`{"id":`)
	writeJSONString(b, e.ID)
	b.WriteString(`,"world_id":`)
	writeJSONString(b, e.WorldID)
	b.WriteString(`,"type":`)
	writeJSONString(b, e.Type)
	b.WriteString(`,"name":`)
	writeJSONString(b, e.Name)
	b.WriteString(`,"description":`)
	writeJSONString(b, e.Description)
	b.WriteString(`,"creator":`)
	writeJSONString(b, e.Creator.String())
	b.WriteString(`,"tags":[`)
	for i, tag := range e.Tags {
		if i > 0 {
			b.WriteByte(',')
		}
		writeJSONString(b, tag)
	}
	b.WriteString(`],"upvotes":`)
	b.WriteString(strconv.Itoa(e.Upvotes))
	b.WriteString(`,"downvotes":`)
	b.WriteString(strconv.Itoa(e.Downvotes))
	b.WriteString(`,"score":`)
	b.WriteString(strconv.Itoa(e.Score))
	b.WriteString(`,"is_canon":`)
	writeJSONBool(b, e.IsCanon)
	b.WriteByte('}')
}

func writeRelationJSON(b *strings.Builder, r Relation) {
	b.WriteString(`{"id":`)
	writeJSONString(b, r.ID)
	b.WriteString(`,"world_id":`)
	writeJSONString(b, r.WorldID)
	b.WriteString(`,"from_id":`)
	writeJSONString(b, r.FromID)
	b.WriteString(`,"to_id":`)
	writeJSONString(b, r.ToID)
	b.WriteString(`,"relation_type":`)
	writeJSONString(b, r.RelationType)
	b.WriteString(`,"description":`)
	writeJSONString(b, r.Description)
	b.WriteString(`,"creator":`)
	writeJSONString(b, r.Creator.String())
	b.WriteString(`,"upvotes":`)
	b.WriteString(strconv.Itoa(r.Upvotes))
	b.WriteString(`,"downvotes":`)
	b.WriteString(strconv.Itoa(r.Downvotes))
	b.WriteString(`,"score":`)
	b.WriteString(strconv.Itoa(r.Score))
	b.WriteString(`,"is_canon":`)
	writeJSONBool(b, r.IsCanon)
	b.WriteByte('}')
}

func serializeGraphJSON(worlds []World, entities []Entity, relations []Relation) string {
	var b strings.Builder
	b.WriteString(`{"worlds":[`)
	for i, w := range worlds {
		if i > 0 {
			b.WriteByte(',')
		}
		writeWorldJSON(&b, w)
	}
	b.WriteString(`],"entities":[`)
	for i, e := range entities {
		if i > 0 {
			b.WriteByte(',')
		}
		writeEntityJSON(&b, e)
	}
	b.WriteString(`],"relations":[`)
	for i, r := range relations {
		if i > 0 {
			b.WriteByte(',')
		}
		writeRelationJSON(&b, r)
	}
	b.WriteString(`]}`)
	return b.String()
}

// ExportJSON returns the entire Graph as deterministic JSON for viewer/index.html,
// indexers, and AI agents.
func (g *Graph) ExportJSON() string {
	worlds := g.ListWorlds()
	entities := make([]Entity, 0, g.entities.Size())
	g.entities.Iterate("", "", func(_ string, v any) bool {
		entities = append(entities, v.(*Entity).Clone())
		return false
	})
	relations := g.ListRelationsByWorld("")
	return serializeGraphJSON(worlds, entities, relations)
}

// ExportWorldJSON returns a single World's entities and relations as deterministic JSON.
func (g *Graph) ExportWorldJSON(worldID string) string {
	w, ok := g.GetWorld(worldID)
	if !ok {
		return `{"worlds":[],"entities":[],"relations":[]}`
	}
	entities := g.collectEntitiesByPrefix(g.byWorld, w.ID+":")
	relations := g.ListRelationsByWorld(w.ID)
	return serializeGraphJSON([]World{w}, entities, relations)
}
