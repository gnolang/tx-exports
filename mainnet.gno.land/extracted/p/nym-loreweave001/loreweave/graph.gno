package loreweave

import (
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Graph is a self-contained, AVL-backed collaborative knowledge graph.
// All persistent collections use *avl.Tree with deterministic composite keys (zero Go maps).
type Graph struct {
	worlds       *avl.Tree // worldID -> *World
	entities     *avl.Tree // entityID (ent_000001) -> *Entity
	relations    *avl.Tree // relID (rel_000001) -> *Relation
	contributors *avl.Tree // addr.String() -> *ContributorStats

	// Secondary & adjacency indexes
	byWorld     *avl.Tree // worldID + ":" + entityID -> entityID
	relByWorld  *avl.Tree // worldID + ":" + relID -> relID
	outRels     *avl.Tree // fromID + ":" + relID -> relID
	inRels      *avl.Tree // toID + ":" + relID -> relID
	byType      *avl.Tree // entityType + ":" + entityID -> entityID
	byWorldType *avl.Tree // worldID + ":" + entityType + ":" + entityID -> entityID
	byTag       *avl.Tree // tag + ":" + entityID -> entityID
	byCreator   *avl.Tree // creatorAddr + ":" + entityID -> entityID
	votes       *avl.Tree // targetID + ":" + voterAddr -> int (+1 or -1)
	voteAwarded *avl.Tree // targetID + ":" + voterAddr -> bool (anti-farming guard)

	nextEntityID int
	nextRelID    int
}

// NewGraph initializes an empty Loreweave Graph with all AVL indexes ready.
func NewGraph() *Graph {
	return &Graph{
		worlds:       avl.NewTree(),
		entities:     avl.NewTree(),
		relations:    avl.NewTree(),
		contributors: avl.NewTree(),
		byWorld:      avl.NewTree(),
		relByWorld:   avl.NewTree(),
		outRels:      avl.NewTree(),
		inRels:       avl.NewTree(),
		byType:       avl.NewTree(),
		byWorldType:  avl.NewTree(),
		byTag:        avl.NewTree(),
		byCreator:    avl.NewTree(),
		votes:        avl.NewTree(),
		voteAwarded:  avl.NewTree(),
	}
}

// pad6 formats a positive integer as a 6-digit zero-padded string (e.g. 1 -> "000001")
// so lexicographical AVL ordering matches chronological creation order.
func pad6(n int) string {
	s := strconv.Itoa(n)
	if len(s) >= 6 {
		return s
	}
	return strings.Repeat("0", 6-len(s)) + s
}

func formatEntityID(n int) string {
	return "ent_" + pad6(n)
}

func formatRelID(n int) string {
	return "rel_" + pad6(n)
}

func (g *Graph) getOrCreateContributor(addr address) *ContributorStats {
	key := addr.String()
	if v := g.contributors.Get(key); v != nil {
		return v.(*ContributorStats)
	}
	stats := &ContributorStats{
		Address: addr,
	}
	g.contributors.Set(key, stats)
	return stats
}

// CreateWorld creates a new isolated lore World with configurable Canon thresholds.
// If quorum <= 0, DefaultQuorum is used. If approvalPct <= 0, DefaultApprovalPct is used.
func (g *Graph) CreateWorld(creator address, id, name, desc string, quorum, approvalPct int) (World, error) {
	if creator == "" {
		return World{}, errors.New("creator address is required")
	}
	normID := NormalizeSlug(id)
	if quorum <= 0 {
		quorum = DefaultQuorum
	}
	if approvalPct <= 0 {
		approvalPct = DefaultApprovalPct
	}
	if err := ValidateWorldInput(normID, name, desc, quorum, approvalPct); err != nil {
		return World{}, err
	}
	if g.worlds.Has(normID) {
		return World{}, errors.New("world ID already exists")
	}

	w := &World{
		ID:               normID,
		Name:             strings.TrimSpace(name),
		Description:      strings.TrimSpace(desc),
		Creator:          creator,
		CreatedAt:        time.Now(),
		CanonQuorum:      quorum,
		CanonApprovalPct: approvalPct,
	}
	g.worlds.Set(normID, w)
	return *w, nil
}

// GetWorld returns a safe value copy of a World by ID.
func (g *Graph) GetWorld(worldID string) (World, bool) {
	normID := NormalizeSlug(worldID)
	v := g.worlds.Get(normID)
	if v == nil {
		return World{}, false
	}
	return *v.(*World), true
}

// CreateEntity creates a new lore Entity inside an existing World and updates all indexes.
func (g *Graph) CreateEntity(creator address, worldID, entityType, name, desc, tagsCSV string) (Entity, error) {
	if creator == "" {
		return Entity{}, errors.New("creator address is required")
	}
	normWorldID := NormalizeSlug(worldID)
	wv := g.worlds.Get(normWorldID)
	if wv == nil {
		return Entity{}, errors.New("world not found")
	}
	w := wv.(*World)

	normType := strings.ToLower(strings.TrimSpace(entityType))
	tags, err := ParseTagsCSV(tagsCSV)
	if err != nil {
		return Entity{}, err
	}
	if err := ValidateEntityInput(normType, name, desc, tags); err != nil {
		return Entity{}, err
	}

	g.nextEntityID++
	id := formatEntityID(g.nextEntityID)
	now := time.Now()

	e := &Entity{
		ID:          id,
		WorldID:     normWorldID,
		Type:        normType,
		Name:        strings.TrimSpace(name),
		Description: strings.TrimSpace(desc),
		Creator:     creator,
		CreatedAt:   now,
		UpdatedAt:   now,
		Tags:        tags,
	}

	g.entities.Set(id, e)
	g.byWorld.Set(normWorldID+":"+id, id)
	g.byType.Set(normType+":"+id, id)
	g.byWorldType.Set(normWorldID+":"+normType+":"+id, id)
	g.byCreator.Set(creator.String()+":"+id, id)
	for _, tag := range tags {
		g.byTag.Set(tag+":"+id, id)
	}

	w.EntityCount++

	stats := g.getOrCreateContributor(creator)
	stats.EntitiesCreated++
	stats.LoreScore += ScoreEntityCreated

	return e.Clone(), nil
}

// UpdateEntity edits an existing Entity.
// Enforces creator ownership AND the Anti-Rug-Pull Canon Lock: once IsCanon is true,
// in-place edits are permanently rejected.
func (g *Graph) UpdateEntity(caller address, entityID, name, desc, tagsCSV string) (Entity, error) {
	if caller == "" {
		return Entity{}, errors.New("caller address is required")
	}
	ev := g.entities.Get(entityID)
	if ev == nil {
		return Entity{}, errors.New("entity not found")
	}
	e := ev.(*Entity)

	if e.Creator != caller {
		return Entity{}, errors.New("only the creator can edit this entity")
	}
	if e.IsCanon {
		return Entity{}, errors.New("cannot edit a Canon entity: Canon is immutable")
	}

	newTags, err := ParseTagsCSV(tagsCSV)
	if err != nil {
		return Entity{}, err
	}
	if err := ValidateEntityInput(e.Type, name, desc, newTags); err != nil {
		return Entity{}, err
	}

	// Remove stale tag index entries before writing updated tags.
	for _, oldTag := range e.Tags {
		g.byTag.Remove(oldTag + ":" + e.ID)
	}
	for _, newTag := range newTags {
		g.byTag.Set(newTag+":"+e.ID, e.ID)
	}

	e.Name = strings.TrimSpace(name)
	e.Description = strings.TrimSpace(desc)
	e.Tags = newTags
	e.UpdatedAt = time.Now()

	return e.Clone(), nil
}

// GetEntity returns a safe deep-cloned value copy of an Entity by ID.
func (g *Graph) GetEntity(entityID string) (Entity, bool) {
	v := g.entities.Get(entityID)
	if v == nil {
		return Entity{}, false
	}
	return v.(*Entity).Clone(), true
}

// IsCanon returns true if the entity exists and has been promoted to immutable Canon.
func (g *Graph) IsCanon(entityID string) bool {
	v := g.entities.Get(entityID)
	if v == nil {
		return false
	}
	return v.(*Entity).IsCanon
}

// GetContributorStats returns a safe value copy of an address's Proof-of-Lore stats.
func (g *Graph) GetContributorStats(addr address) (ContributorStats, bool) {
	v := g.contributors.Get(addr.String())
	if v == nil {
		return ContributorStats{}, false
	}
	return *v.(*ContributorStats), true
}

// WorldCount returns the total number of Worlds in the Graph.
func (g *Graph) WorldCount() int {
	return g.worlds.Size()
}

// EntityCount returns the total number of Entities in the Graph.
func (g *Graph) EntityCount() int {
	return g.entities.Size()
}

// RelationCount returns the total number of Relations in the Graph.
func (g *Graph) RelationCount() int {
	return g.relations.Size()
}

// CreateRelation creates a directed typed relation between two distinct entities
// in the same World and indexes it in outRels and inRels for O(log R + k) lookups.
func (g *Graph) CreateRelation(creator address, fromID, toID, relType, desc string) (Relation, error) {
	if creator == "" {
		return Relation{}, errors.New("creator address is required")
	}
	if fromID == "" || toID == "" {
		return Relation{}, errors.New("both fromID and toID are required")
	}
	if fromID == toID {
		return Relation{}, errors.New("cannot create self-referencing relation")
	}

	fromVal := g.entities.Get(fromID)
	if fromVal == nil {
		return Relation{}, errors.New("source entity not found")
	}
	toVal := g.entities.Get(toID)
	if toVal == nil {
		return Relation{}, errors.New("target entity not found")
	}
	fromEnt := fromVal.(*Entity)
	toEnt := toVal.(*Entity)

	if fromEnt.WorldID != toEnt.WorldID {
		return Relation{}, errors.New("entities must belong to the same world")
	}

	normType := NormalizeSlug(relType)
	if err := ValidateRelationInput(normType, desc); err != nil {
		return Relation{}, err
	}

	wv := g.worlds.Get(fromEnt.WorldID)
	if wv == nil {
		return Relation{}, errors.New("world not found")
	}
	w := wv.(*World)

	g.nextRelID++
	id := formatRelID(g.nextRelID)

	r := &Relation{
		ID:           id,
		WorldID:      fromEnt.WorldID,
		FromID:       fromID,
		ToID:         toID,
		RelationType: normType,
		Description:  strings.TrimSpace(desc),
		Creator:      creator,
		CreatedAt:    time.Now(),
	}

	g.relations.Set(id, r)
	g.relByWorld.Set(r.WorldID+":"+id, id)
	g.outRels.Set(fromID+":"+id, id)
	g.inRels.Set(toID+":"+id, id)

	w.RelationCount++

	stats := g.getOrCreateContributor(creator)
	stats.RelationsAdded++
	stats.LoreScore += ScoreRelationAdded

	return *r, nil
}

// GetRelation returns a safe value copy of a Relation by ID.
func (g *Graph) GetRelation(relID string) (Relation, bool) {
	v := g.relations.Get(relID)
	if v == nil {
		return Relation{}, false
	}
	return *v.(*Relation), true
}

// IsRelationCanon returns true if the relation exists and has been promoted to Canon.
func (g *Graph) IsRelationCanon(relID string) bool {
	v := g.relations.Get(relID)
	if v == nil {
		return false
	}
	return v.(*Relation).IsCanon
}

// collectRelationsByPrefix scans an adjacency AVL index for keys matching prefix.
func (g *Graph) collectRelationsByPrefix(index *avl.Tree, prefix string) []Relation {
	var out []Relation
	index.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		relID := v.(string)
		if rv := g.relations.Get(relID); rv != nil {
			out = append(out, *rv.(*Relation))
		}
		return false
	})
	return out
}

// GetOutgoingRelations returns all relations originating from entityID in O(log R + k).
func (g *Graph) GetOutgoingRelations(entityID string) []Relation {
	if entityID == "" {
		return nil
	}
	return g.collectRelationsByPrefix(g.outRels, entityID+":")
}

// GetIncomingRelations returns all relations pointing to entityID in O(log R + k).
func (g *Graph) GetIncomingRelations(entityID string) []Relation {
	if entityID == "" {
		return nil
	}
	return g.collectRelationsByPrefix(g.inRels, entityID+":")
}

// GetRelations returns all outgoing and incoming relations connected to entityID.
func (g *Graph) GetRelations(entityID string) []Relation {
	if entityID == "" {
		return nil
	}
	out := g.GetOutgoingRelations(entityID)
	in := g.GetIncomingRelations(entityID)
	if len(in) == 0 {
		return out
	}
	return append(out, in...)
}

// checkCanon returns true when total votes meet quorum and upvote ratio meets approvalPct.
func checkCanon(upvotes, downvotes, quorum, approvalPct int) bool {
	total := upvotes + downvotes
	if total < quorum || total == 0 {
		return false
	}
	return (upvotes*100)/total >= approvalPct
}

// applyVote handles +1 (upvote), -1 (downvote), and 0 (retract) transitions cleanly
// with zero double-counting and awards LoreScore to a voter only once per target.
func (g *Graph) applyVote(targetID string, voter address, vote int, upvotes, downvotes int) (int, int, int, error) {
	if voter == "" {
		return 0, 0, 0, errors.New("voter address is required")
	}
	if vote != -1 && vote != 0 && vote != 1 {
		return 0, 0, 0, errors.New("vote must be -1, 0, or 1")
	}

	key := targetID + ":" + voter.String()
	prev := 0
	if v := g.votes.Get(key); v != nil {
		prev = v.(int)
	}
	if prev == vote {
		return 0, 0, 0, errors.New("vote unchanged")
	}

	// Undo previous vote
	if prev == 1 {
		upvotes--
	} else if prev == -1 {
		downvotes--
	}

	// Apply new vote
	switch vote {
	case 1:
		upvotes++
		g.votes.Set(key, 1)
	case -1:
		downvotes++
		g.votes.Set(key, -1)
	case 0:
		g.votes.Remove(key)
	}

	// Anti-farming: award vote LoreScore only on the voter's first non-zero vote on this target.
	if vote != 0 && !g.voteAwarded.Has(key) {
		g.voteAwarded.Set(key, true)
		stats := g.getOrCreateContributor(voter)
		stats.VotesCast++
		stats.LoreScore += ScoreVoteCast
	}

	return upvotes, downvotes, upvotes - downvotes, nil
}

// VoteEntity casts, flips, or retracts a vote on an Entity and promotes it to Canon
// automatically once the World's quorum and approval ratio are met.
func (g *Graph) VoteEntity(voter address, entityID string, vote int) (Entity, error) {
	ev := g.entities.Get(entityID)
	if ev == nil {
		return Entity{}, errors.New("entity not found")
	}
	e := ev.(*Entity)

	wv := g.worlds.Get(e.WorldID)
	if wv == nil {
		return Entity{}, errors.New("world not found")
	}
	w := wv.(*World)

	up, down, score, err := g.applyVote(entityID, voter, vote, e.Upvotes, e.Downvotes)
	if err != nil {
		return Entity{}, err
	}
	e.Upvotes = up
	e.Downvotes = down
	e.Score = score

	if !e.IsCanon && checkCanon(e.Upvotes, e.Downvotes, w.CanonQuorum, w.CanonApprovalPct) {
		e.IsCanon = true
		w.CanonCount++
		creatorStats := g.getOrCreateContributor(e.Creator)
		creatorStats.CanonCount++
		creatorStats.LoreScore += ScoreCanonPromoted
	}

	return e.Clone(), nil
}

// VoteRelation casts, flips, or retracts a vote on a Relation and promotes it to Canon
// automatically once the World's quorum and approval ratio are met.
func (g *Graph) VoteRelation(voter address, relID string, vote int) (Relation, error) {
	rv := g.relations.Get(relID)
	if rv == nil {
		return Relation{}, errors.New("relation not found")
	}
	r := rv.(*Relation)

	wv := g.worlds.Get(r.WorldID)
	if wv == nil {
		return Relation{}, errors.New("world not found")
	}
	w := wv.(*World)

	up, down, score, err := g.applyVote(relID, voter, vote, r.Upvotes, r.Downvotes)
	if err != nil {
		return Relation{}, err
	}
	r.Upvotes = up
	r.Downvotes = down
	r.Score = score

	if !r.IsCanon && checkCanon(r.Upvotes, r.Downvotes, w.CanonQuorum, w.CanonApprovalPct) {
		r.IsCanon = true
		creatorStats := g.getOrCreateContributor(r.Creator)
		creatorStats.CanonCount++
		creatorStats.LoreScore += ScoreCanonPromoted
	}

	return *r, nil
}

// GetVote returns the current vote (-1, 0, or +1) cast by voter on targetID.
func (g *Graph) GetVote(targetID string, voter address) int {
	if targetID == "" || voter == "" {
		return 0
	}
	v := g.votes.Get(targetID + ":" + voter.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// contributorSorter implements sort.Interface for deterministic leaderboard ordering.
type contributorSorter []ContributorStats

func (s contributorSorter) Len() int      { return len(s) }
func (s contributorSorter) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s contributorSorter) Less(i, j int) bool {
	if s[i].LoreScore != s[j].LoreScore {
		return s[i].LoreScore > s[j].LoreScore
	}
	if s[i].CanonCount != s[j].CanonCount {
		return s[i].CanonCount > s[j].CanonCount
	}
	if s[i].EntitiesCreated != s[j].EntitiesCreated {
		return s[i].EntitiesCreated > s[j].EntitiesCreated
	}
	return s[i].Address.String() < s[j].Address.String()
}

// GetLeaderboard returns contributors sorted deterministically by LoreScore descending,
// breaking ties by CanonCount desc, EntitiesCreated desc, then Address ascending.
func (g *Graph) GetLeaderboard(limit int) []ContributorStats {
	out := make([]ContributorStats, 0, g.contributors.Size())
	g.contributors.Iterate("", "", func(_ string, v any) bool {
		out = append(out, *v.(*ContributorStats))
		return false
	})

	sort.Sort(contributorSorter(out))

	if limit > 0 && len(out) > limit {
		return out[:limit]
	}
	return out
}

const (
	DefaultPageSize = 20
	MaxPageSize     = 100
)

func normalizePage(page, pageSize int) (int, int) {
	if page < 1 {
		page = 1
	}
	if pageSize <= 0 {
		pageSize = DefaultPageSize
	}
	if pageSize > MaxPageSize {
		pageSize = MaxPageSize
	}
	return page, pageSize
}

func paginateEntities(all []Entity, page, pageSize int) ([]Entity, int) {
	total := len(all)
	page, pageSize = normalizePage(page, pageSize)
	start := (page - 1) * pageSize
	if start >= total {
		return nil, total
	}
	end := start + pageSize
	if end > total {
		end = total
	}
	return all[start:end], total
}

func (g *Graph) collectEntitiesByPrefix(index *avl.Tree, prefix string) []Entity {
	var out []Entity
	index.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		entID := v.(string)
		if ev := g.entities.Get(entID); ev != nil {
			out = append(out, ev.(*Entity).Clone())
		}
		return false
	})
	return out
}

// ListWorlds returns all Worlds in deterministic ID order (safe value copies).
func (g *Graph) ListWorlds() []World {
	out := make([]World, 0, g.worlds.Size())
	g.worlds.Iterate("", "", func(_ string, v any) bool {
		out = append(out, *v.(*World))
		return false
	})
	return out
}

// ListEntitiesByWorld returns a paginated slice of entities in worldID and the total count.
func (g *Graph) ListEntitiesByWorld(worldID string, page, pageSize int) ([]Entity, int) {
	normID := NormalizeSlug(worldID)
	if normID == "" {
		return nil, 0
	}
	all := g.collectEntitiesByPrefix(g.byWorld, normID+":")
	return paginateEntities(all, page, pageSize)
}

// ListLatestEntities returns entities newest-first using ReverseIterate, plus total entity count.
func (g *Graph) ListLatestEntities(page, pageSize int) ([]Entity, int) {
	total := g.entities.Size()
	page, pageSize = normalizePage(page, pageSize)
	start := (page - 1) * pageSize
	if start >= total {
		return nil, total
	}

	out := make([]Entity, 0, pageSize)
	idx := 0
	g.entities.ReverseIterate("", "", func(_ string, v any) bool {
		if idx >= start {
			out = append(out, v.(*Entity).Clone())
			if len(out) >= pageSize {
				return true
			}
		}
		idx++
		return false
	})
	return out, total
}

// ListByType returns paginated entities matching entityType.
// If worldID is non-empty, results are scoped to that World via byWorldType.
func (g *Graph) ListByType(worldID, entityType string, page, pageSize int) ([]Entity, int) {
	normType := strings.ToLower(strings.TrimSpace(entityType))
	if !IsValidEntityType(normType) {
		return nil, 0
	}
	normWorld := NormalizeSlug(worldID)
	var all []Entity
	if normWorld != "" {
		all = g.collectEntitiesByPrefix(g.byWorldType, normWorld+":"+normType+":")
	} else {
		all = g.collectEntitiesByPrefix(g.byType, normType+":")
	}
	return paginateEntities(all, page, pageSize)
}

// ListByTag returns paginated entities matching tag via the byTag AVL index.
func (g *Graph) ListByTag(tag string, page, pageSize int) ([]Entity, int) {
	normTag := NormalizeTag(tag)
	if normTag == "" {
		return nil, 0
	}
	all := g.collectEntitiesByPrefix(g.byTag, normTag+":")
	return paginateEntities(all, page, pageSize)
}

// canonEntitySorter sorts Canon entities by Score desc, Upvotes desc, ID asc.
type canonEntitySorter []Entity

func (s canonEntitySorter) Len() int      { return len(s) }
func (s canonEntitySorter) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s canonEntitySorter) Less(i, j int) bool {
	if s[i].Score != s[j].Score {
		return s[i].Score > s[j].Score
	}
	if s[i].Upvotes != s[j].Upvotes {
		return s[i].Upvotes > s[j].Upvotes
	}
	return s[i].ID < s[j].ID
}

// ListCanon returns paginated Canon entities (optionally scoped to worldID),
// ordered deterministically by Score descending.
func (g *Graph) ListCanon(worldID string, page, pageSize int) ([]Entity, int) {
	normWorld := NormalizeSlug(worldID)
	var all []Entity
	if normWorld != "" {
		prefix := normWorld + ":"
		g.byWorld.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
			entID := v.(string)
			if ev := g.entities.Get(entID); ev != nil {
				e := ev.(*Entity)
				if e.IsCanon {
					all = append(all, e.Clone())
				}
			}
			return false
		})
	} else {
		g.entities.Iterate("", "", func(_ string, v any) bool {
			e := v.(*Entity)
			if e.IsCanon {
				all = append(all, e.Clone())
			}
			return false
		})
	}
	sort.Sort(canonEntitySorter(all))
	return paginateEntities(all, page, pageSize)
}

// ListTimeline returns paginated event entities in chronological creation order.
func (g *Graph) ListTimeline(worldID string, page, pageSize int) ([]Entity, int) {
	return g.ListByType(worldID, TypeEvent, page, pageSize)
}

// SearchEntities performs a deterministic, case-insensitive substring search
// across entity Name, Description, and Tags.
func (g *Graph) SearchEntities(query string, page, pageSize int) ([]Entity, int) {
	q := strings.ToLower(strings.TrimSpace(query))
	if q == "" {
		return nil, 0
	}
	var matches []Entity
	g.entities.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entity)
		matched := strings.Contains(strings.ToLower(e.Name), q) ||
			strings.Contains(strings.ToLower(e.Description), q)
		if !matched {
			for _, tag := range e.Tags {
				if strings.Contains(tag, q) {
					matched = true
					break
				}
			}
		}
		if matched {
			matches = append(matches, e.Clone())
		}
		return false
	})
	return paginateEntities(matches, page, pageSize)
}

// ListRelationsByWorld returns all relations in worldID (or all relations if worldID == "").
func (g *Graph) ListRelationsByWorld(worldID string) []Relation {
	normWorld := NormalizeSlug(worldID)
	if normWorld != "" {
		return g.collectRelationsByPrefix(g.relByWorld, normWorld+":")
	}
	out := make([]Relation, 0, g.relations.Size())
	g.relations.Iterate("", "", func(_ string, v any) bool {
		out = append(out, *v.(*Relation))
		return false
	})
	return out
}
