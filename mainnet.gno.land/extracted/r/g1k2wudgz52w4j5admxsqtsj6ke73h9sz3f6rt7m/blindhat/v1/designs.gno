package blindhat

import (
	"chain"
	"strings"
	"time"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/design/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/designs/awards2026"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/designs/secretsanta2026"
)

// Occasions and designs are lists the publisher extends after deployment. A
// design is drawn by a realm of its own, registered here by path, and that
// path never changes, so a token is never redrawn by different code. This
// realm draws the built-in designs itself.
const (
	kindKeepsake = "keepsake"
	kindAward    = "award"

	maxKey   = 24
	maxLabel = 40
	maxPath  = 200
)

// designInfo is a design list entry.
type designInfo struct {
	Path      string // the realm that draws it; "" for this realm
	Kind      string // kindKeepsake or kindAward
	Occasions string // comma-separated occasion keys, for keepsakes
	From      int64  // exchange day must be at or after this; 0: no start
	Until     int64  // exchange day must be before this; 0: no end
	Retired   bool   // new rounds cannot choose it; its tokens still draw
}

var (
	occasions   map[string]string // occasion key -> label
	designList  map[string]string // design id -> packed designInfo
	defaultOf   map[string]string // occasion key -> design id
	designOrder []string          // design ids, oldest first, for listing
	occOrder    []string          // occasion keys, oldest first, for listing
)

func initDesigns() {
	occasions = map[string]string{occasionSecretSanta: "Secret Santa"}
	occOrder = []string{occasionSecretSanta}
	designList = map[string]string{}
	setDesign(secretsanta2026.ID, designInfo{Kind: kindKeepsake, Occasions: occasionSecretSanta})
	setDesign(awards2026.ID, designInfo{Kind: kindAward})
	designOrder = []string{secretsanta2026.ID, awards2026.ID}
	defaultOf = map[string]string{occasionSecretSanta: secretsanta2026.ID}
}

// builtIn is the art this realm draws itself, or false for a design drawn by
// another realm.
func builtIn(id string) (design.Art, bool) {
	switch id {
	case secretsanta2026.ID:
		return design.Art{ID: id, Occasion: occasionSecretSanta, Themes: secretsanta2026.Themes(), Render: secretsanta2026.Render, Traits: secretsanta2026.Traits}, true
	case awards2026.ID:
		return design.Art{ID: id, Themes: awards2026.Themes(), Render: awards2026.Render, Traits: awards2026.Traits}, true
	}
	return design.Art{}, false
}

// AddOccasion adds an occasion hosts can choose, such as "birthday". Only the
// publisher may add one; an occasion is never removed or relabelled. It can
// be chosen once a design serves it and is its default.
func AddOccasion(cur realm, key, label string) {
	mustPublisher(cur)
	checkKey(key, "occasion")
	checkText(label, maxLabel, "label", false)
	if _, ok := occasions[key]; ok {
		panic("That occasion exists already.")
	}
	occasions[key] = label
	occOrder = append(occOrder, key)
	chain.Emit("AddOccasion", "key", key)
}

// AddDesign registers a design drawn by the realm at path. kind is "keepsake"
// or "award". A keepsake design lists the occasions it serves, comma
// separated; an award design lists none. from and until, when not 0, limit the
// exchange days of rounds that can choose it, so a seasonal design can only
// be had that season. Only the publisher may add one, and it never changes.
func AddDesign(cur realm, id, path, kind, occasionList string, from, until int64) {
	mustPublisher(cur)
	checkKey(id, "design")
	if _, ok := designList[id]; ok {
		panic("That design exists already.")
	}
	if !strings.HasPrefix(path, "gno.land/r/") || len(path) > maxPath || path == self {
		panic("The design must be drawn by another realm.")
	}
	switch kind {
	case kindKeepsake:
		if occasionList == "" {
			panic("A keepsake design must serve an occasion.")
		}
		for _, o := range strings.Split(occasionList, ",") {
			if _, ok := occasions[o]; !ok {
				panic("That occasion is not on the list: " + o + ".")
			}
		}
	case kindAward:
		if occasionList != "" {
			panic("An award design serves no occasion.")
		}
	default:
		panic("A design is a keepsake or an award.")
	}
	if from < 0 || until < 0 || (until != 0 && until <= from) {
		panic("The design's window is not valid.")
	}
	setDesign(id, designInfo{Path: path, Kind: kind, Occasions: occasionList, From: from, Until: until})
	designOrder = append(designOrder, id)
	chain.Emit("AddDesign", "id", id, "path", path)
}

// RetireDesign stops new rounds and awards from choosing a design. Its tokens
// still draw. An occasion's default cannot be retired; set another first.
func RetireDesign(cur realm, id string) {
	mustPublisher(cur)
	d := mustDesign(id)
	if d.Retired {
		panic("That design is retired already.")
	}
	for _, def := range defaultOf {
		if def == id {
			panic("That design is an occasion's default.")
		}
	}
	d.Retired = true
	setDesign(id, d)
	chain.Emit("RetireDesign", "id", id)
}

// SetDefaultDesign sets the design a round of occasion gets when its host
// picks none.
func SetDefaultDesign(cur realm, occasion, id string) {
	mustPublisher(cur)
	if _, ok := occasions[occasion]; !ok {
		panic("That occasion is not on the list.")
	}
	d := mustDesign(id)
	if d.Kind != kindKeepsake || !serves(d, occasion) || d.Retired {
		panic("That design cannot be the default for this occasion.")
	}
	defaultOf[occasion] = id
	chain.Emit("SetDefaultDesign", "occasion", occasion, "id", id)
}

// SetLook changes the round's design and theme. Only the host may, and only
// before Start; from Start the look is fixed.
func SetLook(cur realm, id uint64, designID, theme string) {
	r := mustRound(id)
	r.mustHost(cur)
	r.mustLive()
	if r.StartedAt != 0 {
		panic("The look is fixed from Start.")
	}
	checkTheme(theme)
	r.Design = pickDesign(r.Occasion, designID, r.ExchangeAt)
	r.Theme = theme
	chain.Emit("SetLook", "id", idStr(id), "design", r.Design, "theme", theme)
}

// pickDesign checks a host's choice for a round and returns the design id:
// the occasion's default when designID is empty.
func pickDesign(occasion, designID string, exchangeAt int64) string {
	if _, ok := occasions[occasion]; !ok {
		panic("That occasion is not on the list.")
	}
	if designID == "" {
		designID = defaultOf[occasion]
		if designID == "" {
			panic("That occasion has no design yet.")
		}
	}
	d, ok := designOf(designID)
	if !ok || d.Kind != kindKeepsake || !serves(d, occasion) {
		panic("That design does not serve this occasion.")
	}
	if d.Retired {
		panic("That design is retired.")
	}
	checkSeason(d, exchangeAt)
	return designID
}

func checkSeason(d designInfo, exchangeAt int64) {
	if (d.From != 0 && exchangeAt < d.From) || (d.Until != 0 && exchangeAt >= d.Until) {
		panic("That design is not available for this exchange day.")
	}
}

// checkTheme checks the theme's shape only: the design knows its themes, and
// an unknown one falls back to the colours the round seed picks.
func checkTheme(theme string) {
	if theme != "" {
		checkKey(theme, "theme")
	}
}

// checkKey allows 1 to 24 characters of a–z, 0–9 and "-".
func checkKey(k, what string) {
	if len(k) == 0 || len(k) > maxKey {
		panic("The " + what + " must be 1 to 24 characters.")
	}
	for i := 0; i < len(k); i++ {
		c := k[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			panic("The " + what + " may use only a-z, 0-9 and -.")
		}
	}
}

func serves(d designInfo, occasion string) bool {
	for _, o := range strings.Split(d.Occasions, ",") {
		if o == occasion {
			return true
		}
	}
	return false
}

func mustPublisher(cur realm) {
	if cur.Previous().Address() != publisher {
		panic("Only the publisher can do this.")
	}
}

func setDesign(id string, d designInfo) {
	p := &packer{}
	p.str(d.Path).str(d.Kind).str(d.Occasions).num(d.From).num(d.Until).bit(d.Retired)
	designList[id] = p.done()
}

func designOf(id string) (designInfo, bool) {
	s, ok := designList[id]
	if !ok {
		return designInfo{}, false
	}
	u := &unpacker{s: s}
	return designInfo{Path: u.str(), Kind: u.str(), Occasions: u.str(), From: u.num(), Until: u.num(), Retired: u.bit()}, true
}

func mustDesign(id string) designInfo {
	d, ok := designOf(id)
	if !ok {
		panic("No such design.")
	}
	return d
}

// designPath is the realm that draws design id.
func designPath(id string) string {
	if d, ok := designOf(id); ok && d.Path != "" {
		return d.Path
	}
	return self
}

// mustArt is the built-in art for id, or a panic naming the realm that draws it.
func mustArt(id string) design.Art {
	art, ok := builtIn(id)
	if !ok {
		panic("This is drawn by " + designPath(id) + ".")
	}
	return art
}

// designsJSON lists occasions, designs and awards for the app.
func designsJSON() string {
	j := design.NewJSON()
	j.Open('{')
	j.Key("occasions")
	j.Open('[')
	for _, k := range occOrder {
		j.Open('{')
		j.S("key", k)
		j.S("label", occasions[k])
		j.S("default", defaultOf[k])
		j.Close('}')
	}
	j.Close(']')
	j.Key("designs")
	j.Open('[')
	for _, id := range designOrder {
		d, _ := designOf(id)
		j.Open('{')
		j.S("id", id)
		j.S("path", designPath(id))
		j.S("kind", d.Kind)
		j.Key("occasions")
		j.Open('[')
		if d.Occasions != "" {
			for _, o := range strings.Split(d.Occasions, ",") {
				j.Item(o)
			}
		}
		j.Close(']')
		j.I("from", d.From)
		j.I("until", d.Until)
		j.B("retired", d.Retired)
		j.Close('}')
	}
	j.Close(']')
	j.Key("awards")
	j.Open('[')
	for _, k := range awardOrder {
		a, _ := awardKindOf(k)
		j.Open('{')
		j.S("key", k)
		j.S("label", a.Label)
		j.S("design", a.Design)
		j.S("granter", a.Granter)
		j.Close('}')
	}
	j.Close(']')
	j.Close('}')
	return j.String()
}

// yearOf is t's year in UTC.
func yearOf(t int64) int { return time.Unix(t, 0).UTC().Year() }
