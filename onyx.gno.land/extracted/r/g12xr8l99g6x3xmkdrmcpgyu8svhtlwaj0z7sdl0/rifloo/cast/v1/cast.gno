// Package cast is a companion realm for Rifloo: the characters of a story or world.
//
// It shows how other realms can build on Rifloo without copying it:
//   - it reads Rifloo's state (who owns a root, where canon is) with plain imported calls;
//   - it keeps its own state and rules (anyone proposes a character, only the root's
//     owner or maintainers decide, using Rifloo's list of who those are);
//   - when a character is accepted, it writes the character's entrance into the story
//     with a cross-realm call, so Rifloo credits the passage to this realm's address.
//
// Rifloo needs no changes for any of this. Its write functions identify callers with
// cur.Previous(), so a realm is just another contributor with its own address.
package cast

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	rifloo "gno.land/r/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/v1"
)

const (
	StatusOpen     = "open"
	StatusAccepted = "accepted"
	StatusDeclined = "declined"

	maxName   = 40
	maxRole   = 40
	maxBio    = 400
	maxReason = 280
)

const (
	ErrRootNotFound  = "cast: root not found on Rifloo"
	ErrBadName       = "cast: name must be 2 to 40 characters on one line"
	ErrBadRole       = "cast: role must be up to 40 characters on one line"
	ErrBadBio        = "cast: bio must be 1 to 400 characters"
	ErrBadReason     = "cast: a reason of 1 to 280 characters is required"
	ErrNotFound      = "cast: character not found"
	ErrNotOpen       = "cast: character has already been decided"
	ErrNotMaintainer = "cast: only the root's owner or a maintainer can decide"
)

// Character is one proposed member of a root's cast.
type Character struct {
	ID        uint64
	RootID    uint64
	Name      string
	Role      string
	Bio       string
	Proposer  address
	Status    string
	Reason    string  // why it was declined
	DecidedBy address // owner or maintainer who decided
	PassageID uint64  // the entrance passage this realm wrote into the story
	Height    int64
	DecidedAt int64
}

var (
	ids        seqid.ID
	characters *avl.Tree // key(id) -> *Character
	byRoot     *avl.Tree // key(rootID)+"/"+key(id) -> *Character
	pkgPath    string
	self       address // this realm's address: the author Rifloo records for entrances
)

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
	self = unsafe.CurrentRealm().Address()
	resetState()
	initRouter()
}

func resetState() {
	ids = 0
	characters = avl.NewTree()
	byRoot = avl.NewTree()
}

// ProposeCharacter suggests a new character for a root's cast. Anyone can propose.
func ProposeCharacter(cur realm, rootID uint64, name, role, bio string) uint64 {
	if _, ok := readRoot(rootID); !ok {
		panic(ErrRootNotFound)
	}
	name, role, bio = strings.TrimSpace(name), strings.TrimSpace(role), strings.TrimSpace(bio)
	if n := runes(name); n < 2 || n > maxName || strings.ContainsAny(name, "\n\r") {
		panic(ErrBadName)
	}
	if runes(role) > maxRole || strings.ContainsAny(role, "\n\r") {
		panic(ErrBadRole)
	}
	if n := runes(bio); n < 1 || n > maxBio {
		panic(ErrBadBio)
	}
	c := &Character{
		ID:       uint64(ids.Next()),
		RootID:   rootID,
		Name:     name,
		Role:     role,
		Bio:      bio,
		Proposer: cur.Previous().Address(),
		Status:   StatusOpen,
		Height:   runtime.ChainHeight(),
	}
	characters.Set(key(c.ID), c)
	byRoot.Set(rootKey(c.RootID, c.ID), c)
	chain.Emit("CharacterProposed", "rootId", u64(rootID), "characterId", u64(c.ID), "by", c.Proposer.String())
	return c.ID
}

// AcceptCharacter adds a character to the cast and writes their entrance into the
// story, continuing from the current canon head. Only the root's owner or a
// maintainer, as Rifloo records them, can accept. Returns the entrance passage id.
func AcceptCharacter(cur realm, characterID uint64) uint64 {
	c := mustOpen(characterID)
	caller := cur.Previous().Address()
	r := mustDecider(c.RootID, caller)

	// Cross-realm write: Rifloo sees this realm as the caller and credits it.
	passageID := rifloo.AddPassage(cross(cur), r.CanonHead, entranceTitle(c), entranceBody(c))

	c.Status = StatusAccepted
	c.DecidedBy = caller
	c.DecidedAt = runtime.ChainHeight()
	c.PassageID = passageID
	chain.Emit("CharacterAccepted", "rootId", u64(c.RootID), "characterId", u64(c.ID),
		"passageId", u64(passageID), "by", caller.String())
	return passageID
}

// DeclineCharacter turns a proposal down with a public reason.
func DeclineCharacter(cur realm, characterID uint64, reason string) {
	c := mustOpen(characterID)
	caller := cur.Previous().Address()
	mustDecider(c.RootID, caller)
	reason = strings.TrimSpace(reason)
	if n := runes(reason); n < 1 || n > maxReason {
		panic(ErrBadReason)
	}
	c.Status = StatusDeclined
	c.Reason = reason
	c.DecidedBy = caller
	c.DecidedAt = runtime.ChainHeight()
	chain.Emit("CharacterDeclined", "rootId", u64(c.RootID), "characterId", u64(c.ID), "by", caller.String())
}

func mustOpen(id uint64) *Character {
	v := characters.Get(key(id))
	if v == nil {
		panic(ErrNotFound)
	}
	c := v.(*Character)
	if c.Status != StatusOpen {
		panic(ErrNotOpen)
	}
	return c
}

// mustDecider reads the root from Rifloo and checks the caller may decide for it.
func mustDecider(rootID uint64, caller address) rootInfo {
	r, ok := readRoot(rootID)
	if !ok {
		panic(ErrRootNotFound)
	}
	if caller.String() != r.Owner && !contains(r.Maintainers, caller.String()) {
		panic(ErrNotMaintainer)
	}
	return r
}

func entranceTitle(c *Character) string { return "Enter " + c.Name }

func entranceBody(c *Character) string {
	if c.Role == "" {
		return c.Name + " joins the story.\n\n" + c.Bio
	}
	return c.Name + ", " + c.Role + ", joins the story.\n\n" + c.Bio
}
