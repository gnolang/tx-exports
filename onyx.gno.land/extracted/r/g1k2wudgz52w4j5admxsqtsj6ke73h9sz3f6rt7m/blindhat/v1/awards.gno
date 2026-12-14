package blindhat

import (
	"chain"
	"crypto/sha256"
	"errors"
	"strings"
	"time"

	"gno.land/p/nt/grc721/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/designs/awards2026"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"
)

// Awards are NFTs the protocol issues to reward players, apart from round
// keepsakes. The launch awards are claimed by the player, under rules this
// realm checks from the public record. Later awards are granted by a
// campaign realm the publisher registers for each key, which checks its own
// rules, for example from Facts. None can be transferred.
const (
	awardLabel  = "blindhat/v1/award"
	awardName   = "Blind Hat Award"
	awardSymbol = "BHAW"

	// The round awards ask for groups of at least six, so farming one takes
	// six wallets of the farmer's own money.
	minAwardGroup = 6
	sparkRounds   = 3
)

var errAwardNotTradeable = errors.New("awards cannot be transferred")

// awardKind is an award list entry.
type awardKind struct {
	Label   string
	Design  string // an award design's id
	Granter string // the campaign realm that grants it; "" for launch awards
}

// heldAward is one award a wallet holds.
type heldAward struct {
	Key  string
	Name string // the holder's nickname when it was issued
	At   int64
}

var (
	awardKinds   map[string]string // award key -> packed awardKind
	awardOrder   []string          // award keys, oldest first
	awardsHeld   book              // address -> packed heldAward entries
	awardsIssued int64
)

func initAwards() {
	awardKinds = map[string]string{}
	for _, a := range []struct{ key, label string }{
		{"first-round", "First round"},
		{"detective", "Detective"},
		{"watchdog", "Watchdog"},
		{"host", "Host"},
		{"spark", "Spark"},
	} {
		setAwardKind(a.key, awardKind{Label: a.label, Design: awards2026.ID})
		awardOrder = append(awardOrder, a.key)
	}
}

// ClaimAward issues a launch award the caller has earned. id names the round
// for "detective" (you named your Santa in a round of at least six) and
// "host" (a round you hosted reached exchange day with at least six); the
// others ("first-round", "watchdog", "spark") ignore it. It returns the
// award's token id.
func ClaimAward(cur realm, key string, id uint64) string {
	who := cur.Previous().Address()
	a := mustAwardKind(key)
	if a.Granter != "" {
		panic("That award is granted by " + a.Granter + ".")
	}
	if !earned(who, key, id) {
		panic("You have not earned that award.")
	}
	return issue(who, key)
}

// earned checks a launch award's rule.
func earned(who address, key string, id uint64) bool {
	s := readStats(who)
	switch key {
	case "first-round":
		return s.Kept >= 1
	case "watchdog":
		return s.Watchdog >= 1
	case "spark":
		return s.Spark >= sparkRounds
	case "detective":
		r := mustRound(id)
		m := r.member(who)
		return !r.Cancelled && m != nil && m.Out == "" && r.detective(m) && len(r.active()) >= minAwardGroup
	case "host":
		r := mustRound(id)
		return r.Host == who && r.finished && !r.Cancelled && len(r.active()) >= minAwardGroup
	}
	return false
}

// AddAward adds an award key, granted by the campaign realm at granter and
// drawn in an award design. Only the publisher may add one, and it never
// changes.
func AddAward(cur realm, key, label, designID, granter string) {
	mustPublisher(cur)
	checkKey(key, "award")
	if _, ok := awardKinds[key]; ok {
		panic("That award exists already.")
	}
	checkText(label, maxLabel, "label", false)
	d := mustDesign(designID)
	if d.Kind != kindAward || d.Retired {
		panic("That design cannot draw awards.")
	}
	if !strings.HasPrefix(granter, "gno.land/r/") || len(granter) > maxPath || granter == self {
		panic("The granter must be another realm.")
	}
	setAwardKind(key, awardKind{Label: label, Design: designID, Granter: granter})
	awardOrder = append(awardOrder, key)
	chain.Emit("AddAward", "key", key, "granter", granter)
}

// Grant issues award key to who. Only the campaign realm registered for the
// key may call it, and a wallet holds each award once. It returns the
// award's token id.
func Grant(cur realm, key string, who address) string {
	a := mustAwardKind(key)
	if a.Granter == "" || cur.Previous().PkgPath() != a.Granter {
		panic("Only the award's campaign realm can grant it.")
	}
	if !who.IsValid() {
		panic("That is not a wallet address.")
	}
	return issue(who, key)
}

// AwardInput is what award tid is drawn from, for the realm that draws its
// design. The holder's facts are live.
func AwardInput(tid string) ornament.Input {
	who, h := mustAward(tid)
	a := mustAwardKind(h.Key)
	return ornament.Input{
		Seed:      awardSeed(who.String(), h.Key),
		RoundSeed: awardSeed("", h.Key),
		Name:      h.Name,
		Design:    a.Design,
		Award:     h.Key,
		Title:     a.Label,
		Facts:     Facts(who),
	}
}

// AwardURI is award tid's metadata, served by the realm that draws it.
func AwardURI(tid string) string {
	_, h := mustAward(tid)
	return designPath(mustAwardKind(h.Key).Design) + ":award/" + tid + ".json"
}

// Awards is the award token, read-only.
func Awards() grc721.Teller { return awardTeller{} }

type awardTeller struct{}

func (awardTeller) GetName() string    { return awardName }
func (awardTeller) GetSymbol() string  { return awardSymbol }
func (awardTeller) ID() string         { return self + "." + awardSymbol }
func (awardTeller) TotalSupply() int64 { return awardsIssued }

func (awardTeller) BalanceOf(owner address) (int64, error) {
	if !owner.IsValid() {
		return 0, grc721.ErrInvalidAddress
	}
	return int64(len(heldBy(owner))), nil
}

func (awardTeller) OwnerOf(tid grc721.TokenID) (address, error) {
	who, _, ok := findAward(string(tid))
	if !ok {
		return "", grc721.ErrInvalidTokenId
	}
	return who, nil
}

func (awardTeller) GetApproved(tid grc721.TokenID) (address, error) {
	if _, _, ok := findAward(string(tid)); !ok {
		return "", grc721.ErrInvalidTokenId
	}
	return "", grc721.ErrTokenIdNotApproved
}

func (awardTeller) IsApprovedForAll(owner, operator address) bool { return false }

func (awardTeller) Approve(_ int, rlm realm, to address, tid grc721.TokenID) error {
	return errAwardNotTradeable
}

func (awardTeller) SetApprovalForAll(_ int, rlm realm, operator address, approved bool) error {
	return errAwardNotTradeable
}

func (awardTeller) TransferFrom(_ int, rlm realm, from, to address, tid grc721.TokenID) error {
	return errAwardNotTradeable
}

// issue records the award in the holder's list. Its token id is
// "<address>-<key>": an address has no "-", so the id names its owner and
// needs no index.
func issue(who address, key string) string {
	for _, h := range heldBy(who) {
		if h.Key == key {
			panic("You hold that award already.")
		}
	}
	entry := (&packer{}).str(key).str(profileOf(who).Nickname).num(time.Now().Unix()).done()
	awardsHeld.set(who, awardsHeld.get(who)+entry)
	awardsIssued++
	tid := awardID(who, key)
	chain.Emit("Award", "who", who.String(), "key", key, "token", tid)
	return tid
}

func awardID(who address, key string) string { return who.String() + "-" + key }

// heldBy is every award who holds, oldest first.
func heldBy(who address) []heldAward {
	s := awardsHeld.get(who)
	var out []heldAward
	u := &unpacker{s: s}
	for u.at < len(s) {
		out = append(out, heldAward{Key: u.str(), Name: u.str(), At: u.num()})
	}
	return out
}

func findAward(tid string) (address, heldAward, bool) {
	i := strings.IndexByte(tid, '-')
	if i < 0 {
		return "", heldAward{}, false
	}
	who := address(tid[:i])
	if !who.IsValid() {
		return "", heldAward{}, false
	}
	for _, h := range heldBy(who) {
		if h.Key == tid[i+1:] {
			return who, h, true
		}
	}
	return "", heldAward{}, false
}

func mustAward(tid string) (address, heldAward) {
	who, h, ok := findAward(tid)
	if !ok {
		panic("No such award.")
	}
	return who, h
}

// awardSeed is SHA-256(label ‖ 0 ‖ address ‖ key), or without the address
// for the seed every holder of an award shares.
func awardSeed(who, key string) []byte {
	b := []byte(awardLabel)
	b = append(b, 0)
	b = append(b, who...)
	b = append(b, key...)
	h := sha256.Sum256(b)
	return h[:]
}

func setAwardKind(key string, a awardKind) {
	awardKinds[key] = (&packer{}).str(a.Label).str(a.Design).str(a.Granter).done()
}

func awardKindOf(key string) (awardKind, bool) {
	s, ok := awardKinds[key]
	if !ok {
		return awardKind{}, false
	}
	u := &unpacker{s: s}
	return awardKind{Label: u.str(), Design: u.str(), Granter: u.str()}, true
}

func mustAwardKind(key string) awardKind {
	a, ok := awardKindOf(key)
	if !ok {
		panic("No such award.")
	}
	return a
}

// claimable lists the launch awards who could claim from their record
// alone; the round awards need a round id and are not listed.
func claimable(who address) []string {
	held := map[string]bool{}
	for _, h := range heldBy(who) {
		held[h.Key] = true
	}
	var out []string
	for _, k := range []string{"first-round", "watchdog", "spark"} {
		if !held[k] && earned(who, k, 0) {
			out = append(out, k)
		}
	}
	return out
}
