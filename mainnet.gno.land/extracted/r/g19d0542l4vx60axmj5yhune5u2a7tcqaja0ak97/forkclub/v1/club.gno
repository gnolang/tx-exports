// Package forkclub is the Fork Club lens realm.
//
// Posts live in the commons realm and are never deleted. A club is a lens
// over one family of posts: moderators, labels and a policy written in
// readable Go. Anyone can fork a club in one transaction; the fork sees
// every post in the family and changes only the rules.
//
// Every discussion "about" something (a GovDAO proposal, a package, an
// outside ID) also has an anchor root: a lens with the open policy and no
// moderators, which anyone can fork to moderate their own view.
package forkclub

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
)

// Limits.
const (
	MaxNameLen     = 64
	MaxReasonLen   = 140
	MaxParamKeyLen = 32
	MaxParamValLen = 1024
	MaxParams      = 16
	MaxMods        = 20
	MaxDescLen     = 140
	MaxPins        = 10
	MaxSourceLen   = 200

	// AnchorPrefix starts the family key, and the parent ID, of every
	// anchor root lens.
	AnchorPrefix = "anchor:"
	// ClubPrefix starts the family key of a club created with NewClub.
	ClubPrefix = "club:"
	// DefaultPolicy is the policy of new clubs and anchor roots.
	DefaultPolicy = "open"
	// BuiltinSource is the package that declares the built-in policies.
	BuiltinSource = "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
)

// Character sets for IDs and package paths, checked with the native
// markdown.MatchCharsetN so no regular expression is stored in the realm.
var (
	lowerLo, lowerHi = charMask("abcdefghijklmnopqrstuvwxyz")
	slugLo, slugHi   = charMask("abcdefghijklmnopqrstuvwxyz0123456789-")
	pathLo, pathHi   = charMask("abcdefghijklmnopqrstuvwxyz0123456789_./-")
)

// isSlug reports whether s is 3-32 lowercase letters, digits or hyphens,
// starting with a letter.
func isSlug(s string) bool {
	return markdown.MatchCharsetN(s, lowerLo, lowerHi, slugLo, slugHi, 3, 32)
}

// isParamName reports whether s is 1-32 lowercase letters, digits or
// hyphens, starting with a letter.
func isParamName(s string) bool {
	return markdown.MatchCharsetN(s, lowerLo, lowerHi, slugLo, slugHi, 1, MaxParamKeyLen)
}

// isPackagePath reports whether s looks like a /p/ package path.
func isPackagePath(s string) bool {
	const prefix = "gno.land/p/"
	if !strings.HasPrefix(s, prefix) || len(s) > MaxSourceLen ||
		strings.Contains(s, "..") || strings.Contains(s, "//") || strings.HasSuffix(s, "/") {
		return false
	}
	rest := s[len(prefix):]
	return markdown.MatchCharsetN(rest, pathLo, pathHi, pathLo, pathHi, 1, MaxSourceLen) && rest[0] != '/' && rest[0] != '.'
}

func charMask(chars string) (lo, hi uint64) {
	for i := 0; i < len(chars); i++ {
		c := chars[i]
		if c < 64 {
			lo |= 1 << c
		} else {
			hi |= 1 << (c - 64)
		}
	}
	return lo, hi
}

// Club is a lens over one family of commons posts.
type Club struct {
	ID            string
	Name          string
	Family        string
	Parent        string // parent club ID, an anchor root ID, or "" for a root club
	Anchor        string // set when the family is an anchor discussion
	ForkHeight    int64
	ForkSeq       uint64 // labels of the parent with Seq up to this are inherited
	InheritLabels bool
	Creator       address
	Created       int64
	Policy        string
	Params        map[string]string
	Mods          []address

	labels *avl.Tree     // post key -> []storedLabel, created on first label
	logs   [][]LogEntry // moderation log in chunks, oldest first
	pins   []uint64     // pinned posts, newest pin last

	virtual bool // anchor roots are computed, never stored
}

// storedLabel is a label plus the sequence number it was first applied
// with. Editing a label keeps its number, so forks keep inheriting it.
type storedLabel struct {
	policy.Label
	Seq uint64
}

// LogEntry is one line of a club's public moderation log.
type LogEntry struct {
	Height int64
	Time   int64
	By     address
	Action string
	Post   uint64
	Detail string
}

// PolicyEntry is a registered policy.
type PolicyEntry struct {
	Name        string
	Description string
	Source      string // package path that declares Fn, as claimed at registration
	Fn          policy.Func
	Builtin     bool
	Registrar   address
	RegistrarPk string // package path of the registering realm, if any
	Height      int64
}

var (
	clubs       = avl.NewTree() // club ID -> *Club
	children    = avl.NewTree() // parent ID \x00 child ID -> nil
	recentForks []string        // IDs of the latest forks, oldest first, at most maxRecentForks
	policies    = avl.NewTree() // name -> *PolicyEntry
	labelSeq    seqid.ID        // last label sequence number handed out
)

const maxRecentForks = 10

func init() {
	for _, b := range policy.Builtins() {
		policies.Set(b.Name, &PolicyEntry{
			Name:        b.Name,
			Description: b.Description,
			Source:      BuiltinSource,
			Fn:          b.Fn,
			Builtin:     true,
		})
	}
}

// NewClub creates a root club with its own family. The caller becomes its
// first moderator. policyName may be empty for the default policy.
func NewClub(cur realm, id, name, policyName string) {
	caller := cur.Previous().Address()
	assertSlug(id)
	if clubs.Has(id) {
		panic("club already exists: " + id)
	}
	if policyName == "" {
		policyName = DefaultPolicy
	}
	mustPolicy(policyName)

	c := newClub(id, cleanText(name, MaxNameLen, id), ClubPrefix+id, caller, policyName)
	clubs.Set(c.ID, c)
	c.addLog(caller, "create", 0, "policy "+policyName)
	chain.Emit("ClubCreated", "club", id, "family", c.Family, "by", caller.String())
}

// Fork creates club id as a fork of parentID. The fork shares every post in
// the parent's family, copies its policy and parameters, and makes the
// caller its only moderator. With inheritLabels, the parent's labels applied
// so far also apply in the fork. parentID may be an anchor root, such as
// "anchor:gno.land/r/gov/dao:21".
func Fork(cur realm, parentID, id, name string, inheritLabels bool) {
	caller := cur.Previous().Address()
	parent := mustClub(parentID)
	assertSlug(id)
	if clubs.Has(id) {
		panic("club already exists: " + id)
	}

	c := newClub(id, cleanText(name, MaxNameLen, id), parent.Family, caller, parent.Policy)
	c.Parent = parent.ID
	c.Anchor = parent.Anchor
	c.ForkHeight = c.Created
	c.ForkSeq = uint64(labelSeq)
	c.InheritLabels = inheritLabels && !parent.virtual
	for k, v := range parent.Params {
		c.Params[k] = v
	}
	clubs.Set(c.ID, c)
	children.Set(parent.ID+"\x00"+id, nil)
	next := append([]string{}, recentForks...)
	next = append(next, id)
	if len(next) > maxRecentForks {
		next = next[len(next)-maxRecentForks:]
	}
	recentForks = append([]string{}, next...)

	detail := "forked from " + parent.ID
	if c.InheritLabels {
		detail += ", inheriting its labels"
	}
	c.addLog(caller, "fork", 0, detail)
	chain.Emit("Fork", "club", id, "parent", parent.ID, "family", c.Family, "by", caller.String())
}

// Label marks a post inside one club. Only the club's moderators can label,
// and the post must belong to the club's family. A label of the same kind
// is updated in place.
func Label(cur realm, clubID string, postID uint64, kind, reason string) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	if !policy.IsLabelKind(kind) {
		panic("unknown label kind: " + kind)
	}
	reason = cleanText(reason, MaxReasonLen, "")
	p, ok := commons.Get(postID)
	if !ok {
		panic("post not found")
	}
	if p.Family != c.Family {
		panic("the post belongs to another family")
	}

	l := storedLabel{Label: policy.Label{Kind: kind, By: caller, Height: runtime.ChainHeight(), Reason: reason}}
	next := []storedLabel{}
	for _, old := range c.labelsOn(postID) {
		if old.Kind == kind {
			l.Seq = old.Seq // an edit keeps its place, so forks keep inheriting it
			continue
		}
		next = append(next, old)
	}
	if l.Seq == 0 {
		l.Seq = uint64(labelSeq.Next())
	}
	next = append(next, l)
	if c.labels == nil {
		c.labels = avl.NewTree()
	}
	c.labels.Set(postKey(postID), next)
	if kind == policy.LabelPin {
		c.addPin(postID)
	}

	c.addLog(caller, "label "+kind, postID, reason)
	chain.Emit("Label", "club", clubID, "post", strconv.FormatUint(postID, 10), "kind", kind, "by", caller.String())
}

// Unlabel removes this club's label of the given kind from a post.
func Unlabel(cur realm, clubID string, postID uint64, kind string) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)

	current := c.labelsOn(postID)
	next := []storedLabel{}
	found := false
	for _, l := range current {
		if l.Kind == kind {
			found = true
			continue
		}
		next = append(next, l)
	}
	if !found {
		panic("the post has no " + kind + " label in this club")
	}
	if len(next) == 0 {
		c.labels.Remove(postKey(postID))
	} else {
		c.labels.Set(postKey(postID), next)
	}
	if kind == policy.LabelPin {
		c.removePin(postID)
	}
	c.addLog(caller, "unlabel "+kind, postID, "")
	chain.Emit("Unlabel", "club", clubID, "post", strconv.FormatUint(postID, 10), "kind", kind, "by", caller.String())
}

// SetPolicy switches the club to another registered policy.
func SetPolicy(cur realm, clubID, policyName string) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	mustPolicy(policyName)
	old := c.Policy
	c.Policy = policyName
	c.addLog(caller, "policy", 0, old+" -> "+policyName)
	chain.Emit("PolicySwitch", "club", clubID, "from", old, "to", policyName, "by", caller.String())
}

// SetParam sets a policy parameter; an empty value removes it.
func SetParam(cur realm, clubID, key, value string) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	if !isParamName(key) {
		panic("invalid parameter name: use 1-32 lowercase letters, digits or hyphens")
	}
	value = cleanText(value, MaxParamValLen, "")
	if value == "" {
		delete(c.Params, key)
	} else {
		if _, exists := c.Params[key]; !exists && len(c.Params) >= MaxParams {
			panic("too many parameters")
		}
		c.Params[key] = value
	}
	c.addLog(caller, "param", 0, key+"="+value)
	chain.Emit("ParamSet", "club", clubID, "key", key, "by", caller.String())
}

// SetInheritLabels turns label inheritance from the parent club on or off.
func SetInheritLabels(cur realm, clubID string, inherit bool) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	if c.Parent == "" || strings.HasPrefix(c.Parent, AnchorPrefix) {
		panic("this club has no parent labels to inherit")
	}
	c.InheritLabels = inherit
	c.addLog(caller, "inherit-labels", 0, strconv.FormatBool(inherit))
}

// AddModerator adds a moderator to the club.
func AddModerator(cur realm, clubID string, addr address) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if c.isMod(addr) {
		panic("already a moderator")
	}
	if len(c.Mods) >= MaxMods {
		panic("too many moderators")
	}
	c.Mods = append(c.Mods, addr)
	c.addLog(caller, "add-moderator", 0, addr.String())
	chain.Emit("ModeratorChange", "club", clubID, "added", addr.String(), "by", caller.String())
}

// RemoveModerator removes a moderator. A club always keeps at least one.
func RemoveModerator(cur realm, clubID string, addr address) {
	caller := cur.Previous().Address()
	c := mustStoredClub(clubID)
	c.assertMod(caller)
	if !c.isMod(addr) {
		panic("not a moderator")
	}
	if len(c.Mods) == 1 {
		panic("a club keeps at least one moderator")
	}
	next := []address{}
	for _, m := range c.Mods {
		if m != addr {
			next = append(next, m)
		}
	}
	c.Mods = next
	c.addLog(caller, "remove-moderator", 0, addr.String())
	chain.Emit("ModeratorChange", "club", clubID, "removed", addr.String(), "by", caller.String())
}

// RegisterPolicy adds a custom policy. Transactions can only pass plain
// values, so this is called from a small realm that imports the policy
// package.
//
// The lens cannot check which package declared fn, so source is a claim:
// pages mark custom policies "unverified" and link to the claimed source.
// fn should be a top-level function in that /p/ package. A function
// declared in a /r/ realm runs across a realm boundary, so if it panics it
// breaks the pages of every club that chose it. Custom policies only ever
// run for clubs that chose them. Registration runs fn on sample posts and
// refuses it if it panics.
func RegisterPolicy(cur realm, name string, fn policy.Func, source, description string) {
	caller := cur.Previous()
	assertSlug(name)
	if policies.Has(name) {
		panic("policy already registered: " + name)
	}
	if fn == nil {
		panic("policy function is required")
	}
	if !isPackagePath(source) {
		panic("source must be the /p/ package path that declares the policy")
	}
	if source == BuiltinSource {
		panic("custom policies cannot claim the built-in package as their source")
	}
	description = cleanText(description, MaxDescLen, "")
	if description == "" {
		panic("description is required (max 140 bytes)")
	}
	if !samplesPass(fn) {
		panic("policy panicked on sample posts")
	}
	policies.Set(name, &PolicyEntry{
		Name:        name,
		Description: description,
		Source:      source,
		Fn:          fn,
		Registrar:   caller.Address(),
		RegistrarPk: caller.PkgPath(),
		Height:      runtime.ChainHeight(),
	})
	chain.Emit("PolicyRegistered", "name", name, "source", source, "by", caller.Address().String())
}

// --- helpers ---

func newClub(id, name, family string, creator address, policyName string) *Club {
	return &Club{
		ID:      id,
		Name:    name,
		Family:  family,
		Creator: creator,
		Created: runtime.ChainHeight(),
		Policy:  policyName,
		Params:  map[string]string{},
		Mods:    []address{creator},
	}
}

// anchorRoot returns the computed root lens of an anchor discussion.
func anchorRoot(anchor string) *Club {
	return &Club{
		ID:      AnchorPrefix + anchor,
		Name:    anchor,
		Family:  AnchorPrefix + anchor,
		Anchor:  anchor,
		Policy:  DefaultPolicy,
		Params:  map[string]string{},
		virtual: true,
	}
}

// validAnchor reports whether anchor can name a discussion: the commons
// accepts it as an anchor and as part of a family.
func validAnchor(anchor string) bool {
	return commons.ValidKey(anchor, commons.MaxAnchorLen)
}

// lookupClub finds a stored club or an anchor root.
func lookupClub(id string) (*Club, bool) {
	if strings.HasPrefix(id, AnchorPrefix) {
		anchor := strings.TrimPrefix(id, AnchorPrefix)
		if !validAnchor(anchor) {
			return nil, false
		}
		return anchorRoot(anchor), true
	}
	v := clubs.Get(id)
	if v == nil {
		return nil, false
	}
	return v.(*Club), true
}

func mustClub(id string) *Club {
	c, ok := lookupClub(id)
	if !ok {
		panic("club not found: " + id)
	}
	return c
}

func mustStoredClub(id string) *Club {
	c := mustClub(id)
	if c.virtual {
		panic("an anchor root has no moderators; fork it to moderate your own lens")
	}
	return c
}

func mustPolicy(name string) *PolicyEntry {
	v := policies.Get(name)
	if v == nil {
		panic("unknown policy: " + name)
	}
	return v.(*PolicyEntry)
}

func (c *Club) isMod(addr address) bool {
	for _, m := range c.Mods {
		if m == addr {
			return true
		}
	}
	return false
}

func (c *Club) assertMod(addr address) {
	if !c.isMod(addr) {
		panic("only a moderator of " + c.ID + " can do this")
	}
}

const logChunkSize = 32

func (c *Club) addLog(by address, action string, post uint64, detail string) {
	e := LogEntry{
		Height: runtime.ChainHeight(),
		Time:   time.Now().Unix(),
		By:     by,
		Action: action,
		Post:   post,
		Detail: detail,
	}
	last := len(c.logs) - 1
	if last < 0 || len(c.logs[last]) >= logChunkSize {
		c.logs = append(c.logs, []LogEntry{e})
	} else {
		c.logs[last] = append(c.logs[last], e)
	}
}

// labelsOn returns this club's own labels on a post, or nil.
func (c *Club) labelsOn(postID uint64) []storedLabel {
	if c.labels == nil {
		return nil
	}
	if v := c.labels.Get(postKey(postID)); v != nil {
		return v.([]storedLabel)
	}
	return nil
}

func (c *Club) addPin(postID uint64) {
	next := []uint64{}
	for _, id := range c.pins {
		if id != postID {
			next = append(next, id)
		}
	}
	next = append(next, postID)
	if len(next) > MaxPins {
		next = next[len(next)-MaxPins:]
	}
	c.pins = append([]uint64{}, next...)
}

func (c *Club) removePin(postID uint64) {
	next := []uint64{}
	for _, id := range c.pins {
		if id != postID {
			next = append(next, id)
		}
	}
	c.pins = next
}

func assertSlug(s string) {
	if !isSlug(s) {
		panic("invalid id " + strconv.Quote(s) + ": use 3-32 lowercase letters, digits or hyphens, starting with a letter")
	}
}

// cleanText strips bidi and zero-width characters, rejects control
// characters, folds whitespace runs into single spaces and enforces max.
// An empty result becomes fallback.
func cleanText(s string, max int, fallback string) string {
	if len(s) > 4*max {
		panic("text is too long")
	}
	s = markdown.StripBidiAndZeroWidth(s)
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 && s[i] != ' ' && s[i] != '\t' && s[i] != '\n' || s[i] == 0x7F {
			panic("text contains control characters")
		}
	}
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > max {
		panic("text is too long (max " + strconv.Itoa(max) + " bytes)")
	}
	if s == "" {
		return fallback
	}
	return s
}

func postKey(id uint64) string {
	return seqid.ID(id).Binary()
}

// samplesPass runs fn on a few representative posts and reports whether it
// returned without panicking.
func samplesPass(fn policy.Func) bool {
	samples := []policy.Post{
		{ID: 1, Body: "hello"},
		{ID: 2, Parent: 1, AuthorName: "alice", AuthorFirstHeight: 1, Body: "see https://gno.land", Height: 10},
		{ID: 3, Retracted: true, Body: ""},
	}
	ctxs := []policy.Context{
		{Club: "sample", Height: 100},
		{Club: "sample", Height: 100, Labels: []policy.Label{{Kind: policy.LabelSpam}}, Params: map[string]string{"blocks": "5"}},
	}
	for _, p := range samples {
		for _, c := range ctxs {
			if _, failed := safeEval(fn, p, c); failed {
				return false
			}
		}
	}
	return true
}
