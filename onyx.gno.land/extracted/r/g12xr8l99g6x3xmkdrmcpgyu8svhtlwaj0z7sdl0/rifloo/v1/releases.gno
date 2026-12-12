package rifloo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// CutRelease freezes the Root's current canon path as a Release and
// records every distinct contributor on it. Owner or maintainer only.
func CutRelease(cur realm, rootID uint64, title string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if !r.isMaintainer(caller) {
		panic(ErrNotMaintainer)
	}
	title = strings.TrimSpace(title)
	if !rules.ValidTitle(title) {
		panic(ErrInvalidTitle)
	}
	path := pathTo(r.CanonHead)
	contribs := []address{}
	for _, id := range path {
		a := mustPassage(id).Author
		if !containsAddr(contribs, a) {
			if len(contribs) >= rules.MaxContribs {
				panic(ErrTooMany)
			}
			contribs = append(contribs, a)
		}
	}

	id := uint64(releaseSeq.Next())
	rel := &Release{
		ID:           id,
		RootID:       r.ID,
		Head:         r.CanonHead,
		Title:        title,
		Path:         path,
		Contributors: contribs,
		Claimed:      map[string]int64{},
		Height:       height(),
	}
	releases.Set(key(id), rel)
	releasesByRoot.Set(key(r.ID)+"/"+key(id), id)
	r.Releases++
	touchRoot(r)

	chain.Emit("ReleaseCut", "releaseId", u64(id), "rootId", u64(r.ID), "head", u64(r.CanonHead),
		"contributors", itoa(len(contribs)))
	record("release_cut", r.ID, r.CanonHead, caller)
	return id
}

// FundRelease adds the ugnot sent with this call to a Release's pool.
// Each contributor can then claim an equal share with Claim.
func FundRelease(cur realm, releaseID uint64) {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUserCall)
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if len(sent) != 1 || amount <= 0 {
		panic(ErrBadFunds)
	}
	rel := mustRelease(releaseID)
	rel.Funded += amount
	chain.Emit("ReleaseFunded", "releaseId", u64(releaseID), "amount", i64(amount), "by", prev.Address().String())
	record("release_funded", rel.RootID, rel.Head, prev.Address())
}

// Claimable returns how many ugnot addr can claim from a Release now.
func Claimable(releaseID uint64, addr address) int64 {
	v := releases.Get(key(releaseID))
	if v == nil {
		return 0
	}
	rel := v.(*Release)
	if !rel.isContributor(addr) {
		return 0
	}
	owed := rules.Share(rel.Funded, len(rel.Contributors)) - rel.Claimed[addr.String()]
	if owed < 0 {
		return 0
	}
	return owed
}

// Claim pays the caller their unclaimed equal share of a Release's pool.
// Pull-payment pattern: state is updated before coins are sent.
//
// Claim deliberately ignores the pause switch: pausing must never lock
// contributors out of funds they are already owed.
func Claim(cur realm, releaseID uint64) {
	caller := cur.Previous().Address()
	rel := mustRelease(releaseID)
	if !rel.isContributor(caller) {
		panic(ErrNotContributor)
	}
	owed := Claimable(releaseID, caller)
	if owed <= 0 {
		panic(ErrNothingToClaim)
	}
	rel.Claimed[caller.String()] += owed

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", owed)))

	chain.Emit("Claimed", "releaseId", u64(releaseID), "amount", i64(owed), "to", caller.String())
}
