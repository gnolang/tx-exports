package hub

import (
	"strconv"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/avl"
)

// All primary realm indexes use balanced O(log N) AVL Trees (p/byline/v4/avl)
// instead of unbounded raw Go maps, enabling bounded prefix range scans and
// deterministic storage-deposit reclamation on BurnEdition.
var (
	profilesTree          *avl.Tree // handle -> *Profile
	creatorSeqTree        *avl.Tree // PadUint64(seq) -> handle
	handleByOwnerTree     *avl.Tree // ownerAddr -> string
	postsTree             *avl.Tree // PadUint64(postID) -> *Post
	postBySlugTree        *avl.Tree // slug -> uint64
	editionsTree          *avl.Tree // PadUint64(tokenID) -> *Edition
	ownerEditionsTree     *avl.Tree // ownerAddr + ":" + PadUint64(tokenID) -> uint64
	ownerBalanceTree      *avl.Tree // ownerAddr -> uint64
	ownerPostCountTree    *avl.Tree // ownerAddr + ":" + PadUint64(postID) -> int
	tokenApprovalsTree    *avl.Tree // PadUint64(tokenID) -> address
	operatorApprovalsTree *avl.Tree // ownerAddr + ":" + operatorAddr -> bool
	tipsByHandleTree      *avl.Tree // handle + ":" + PadUint64(tipID) -> *Tip
	notesByPostTree       *avl.Tree // PadUint64(postID) + ":" + PadUint64(noteID) -> *Note
	supportersTree        *avl.Tree // handle + ":" + addr -> bool
	mintedByWalletTree    *avl.Tree // PadUint64(postID) + ":" + addr -> int64
	followsByFollowerTree *avl.Tree // followerAddr + ":" + handle -> bool
	followersByHandleTree *avl.Tree // handle + ":" + followerAddr -> bool
	seriesTree            *avl.Tree // slug -> *Series
	seriesSeqTree         *avl.Tree // PadUint64(seriesID) -> slug
	membershipsTree       *avl.Tree // handle + ":" + memberAddr -> *Membership

	nextCreatorSeq   uint64 = 1
	nextPostID       uint64 = 1
	nextEditionID    uint64 = 1
	nextTipID        uint64 = 1
	nextNoteID       uint64 = 1
	nextSeriesID     uint64 = 1
	totalVolumeUgnot int64
)

func resetState() {
	profilesTree = avl.NewTree()
	creatorSeqTree = avl.NewTree()
	handleByOwnerTree = avl.NewTree()
	postsTree = avl.NewTree()
	postBySlugTree = avl.NewTree()
	editionsTree = avl.NewTree()
	ownerEditionsTree = avl.NewTree()
	ownerBalanceTree = avl.NewTree()
	ownerPostCountTree = avl.NewTree()
	tokenApprovalsTree = avl.NewTree()
	operatorApprovalsTree = avl.NewTree()
	tipsByHandleTree = avl.NewTree()
	notesByPostTree = avl.NewTree()
	supportersTree = avl.NewTree()
	mintedByWalletTree = avl.NewTree()
	followsByFollowerTree = avl.NewTree()
	followersByHandleTree = avl.NewTree()
	seriesTree = avl.NewTree()
	seriesSeqTree = avl.NewTree()
	membershipsTree = avl.NewTree()

	nextCreatorSeq = 1
	nextPostID = 1
	nextEditionID = 1
	nextTipID = 1
	nextNoteID = 1
	nextSeriesID = 1
	totalVolumeUgnot = 0
}

func addCreatorSeq(handle string) {
	creatorSeqTree.Set(avl.PadUint64(nextCreatorSeq), handle)
	nextCreatorSeq++
}

func addTip(handle string, tip *Tip) {
	tipsByHandleTree.Set(handle+":"+avl.PadUint64(tip.ID), tip)
}

func getTipsForHandle(handle string) []*Tip {
	start, end := ownerPrefix(handle)
	var out []*Tip
	tipsByHandleTree.Iterate(start, end, func(_ string, v any) bool {
		if v != nil {
			out = append(out, v.(*Tip))
		}
		return false
	})
	return out
}

func addNote(postID uint64, note *Note) {
	notesByPostTree.Set(avl.PadUint64(postID)+":"+avl.PadUint64(note.ID), note)
}

func getNotesForPost(postID uint64) []*Note {
	p := avl.PadUint64(postID)
	var out []*Note
	notesByPostTree.Iterate(p+":", p+";", func(_ string, v any) bool {
		if v != nil {
			out = append(out, v.(*Note))
		}
		return false
	})
	return out
}

func countNotesForPost(postID uint64) int {
	p := avl.PadUint64(postID)
	cnt := 0
	notesByPostTree.Iterate(p+":", p+";", func(_ string, _ any) bool {
		cnt++
		return false
	})
	return cnt
}

func setSupporter(handle, addr string) {
	supportersTree.Set(handle+":"+addr, true)
}

func isSupporterAddr(handle, addr string) bool {
	v, ok := supportersTree.Get(handle + ":" + addr)
	return ok && v != nil && v.(bool)
}

func getProfile(handle string) (*Profile, bool) {
	v, ok := profilesTree.Get(handle)
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Profile), true
}

func setProfile(handle string, p *Profile) {
	profilesTree.Set(handle, p)
}

func getHandleByOwner(owner string) (string, bool) {
	v, ok := handleByOwnerTree.Get(owner)
	if !ok || v == nil {
		return "", false
	}
	return v.(string), true
}

func setHandleByOwner(owner, handle string) {
	handleByOwnerTree.Set(owner, handle)
}

func getPost(postID uint64) (*Post, bool) {
	v, ok := postsTree.Get(avl.PadUint64(postID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Post), true
}

func setPost(p *Post) {
	postsTree.Set(avl.PadUint64(p.ID), p)
}

func hasPostSlug(slug string) bool {
	return postBySlugTree.Has(slug)
}

func setPostSlug(slug string, postID uint64) {
	postBySlugTree.Set(slug, postID)
}

func getEdition(tokenID uint64) (*Edition, bool) {
	v, ok := editionsTree.Get(avl.PadUint64(tokenID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Edition), true
}

func setEdition(ed *Edition) {
	editionsTree.Set(avl.PadUint64(ed.TokenID), ed)
}

func deleteEdition(tokenID uint64) {
	editionsTree.Remove(avl.PadUint64(tokenID))
}

func ownerPrefix(owner string) (string, string) {
	return owner + ":", owner + ";" // ';' is ASCII 59, immediately after ':' (58)
}

func ownerEditionKey(owner string, tokenID uint64) string {
	return owner + ":" + avl.PadUint64(tokenID)
}

func ownerPostKey(owner string, postID uint64) string {
	return owner + ":" + avl.PadUint64(postID)
}

func ownerEditionCount(owner string) uint64 {
	v, ok := ownerBalanceTree.Get(owner)
	if !ok || v == nil {
		return 0
	}
	return v.(uint64)
}

func ownerEditionIDs(owner string) []uint64 {
	start, end := ownerPrefix(owner)
	var ids []uint64
	ownerEditionsTree.Iterate(start, end, func(_ string, v any) bool {
		if v != nil {
			ids = append(ids, v.(uint64))
		}
		return false
	})
	return ids
}

func incOwnerPostCount(owner string, postID uint64) {
	k := ownerPostKey(owner, postID)
	cnt := 0
	if v, ok := ownerPostCountTree.Get(k); ok && v != nil {
		cnt = v.(int)
	}
	ownerPostCountTree.Set(k, cnt+1)
}

func decOwnerPostCount(owner string, postID uint64) {
	k := ownerPostKey(owner, postID)
	v, ok := ownerPostCountTree.Get(k)
	if !ok || v == nil {
		return
	}
	cnt := v.(int)
	if cnt <= 1 {
		ownerPostCountTree.Remove(k)
	} else {
		ownerPostCountTree.Set(k, cnt-1)
	}
}

func hasOwnerPost(owner string, postID uint64) bool {
	v, ok := ownerPostCountTree.Get(ownerPostKey(owner, postID))
	return ok && v != nil && v.(int) > 0
}

func addOwnedToken(owner string, tokenID, postID uint64) {
	ownerEditionsTree.Set(ownerEditionKey(owner, tokenID), tokenID)
	bal := ownerEditionCount(owner)
	ownerBalanceTree.Set(owner, bal+1)
	incOwnerPostCount(owner, postID)
}

func removeOwnedToken(owner string, tokenID, postID uint64) {
	if _, removed := ownerEditionsTree.Remove(ownerEditionKey(owner, tokenID)); removed {
		bal := ownerEditionCount(owner)
		if bal <= 1 {
			ownerBalanceTree.Remove(owner)
		} else {
			ownerBalanceTree.Set(owner, bal-1)
		}
		decOwnerPostCount(owner, postID)
	}
}

func getTokenApproval(tokenID uint64) address {
	v, ok := tokenApprovalsTree.Get(avl.PadUint64(tokenID))
	if !ok || v == nil {
		return address("")
	}
	return v.(address)
}

func setTokenApproval(tokenID uint64, to address) {
	tokenApprovalsTree.Set(avl.PadUint64(tokenID), to)
}

func delTokenApproval(tokenID uint64) {
	tokenApprovalsTree.Remove(avl.PadUint64(tokenID))
}

func operatorKey(owner, operator address) string {
	return owner.String() + ":" + operator.String()
}

func getOperatorApproved(owner, operator address) bool {
	v, ok := operatorApprovalsTree.Get(operatorKey(owner, operator))
	return ok && v != nil && v.(bool)
}

func setOperatorApproved(owner, operator address, approved bool) {
	k := operatorKey(owner, operator)
	if approved {
		operatorApprovalsTree.Set(k, true)
	} else {
		operatorApprovalsTree.Remove(k)
	}
}

func parseTokenIDStr(raw string) uint64 {
	id, err := strconv.ParseUint(raw, 10, 64)
	if err != nil || id == 0 {
		panic("invalid tokenID string")
	}
	return id
}

func walletMintKey(postID uint64, addr string) string {
	return avl.PadUint64(postID) + ":" + addr
}

func getMintedByWallet(postID uint64, addr string) int64 {
	v, ok := mintedByWalletTree.Get(walletMintKey(postID, addr))
	if !ok || v == nil {
		return 0
	}
	return v.(int64)
}

func addMintedByWallet(postID uint64, addr string, delta int64) int64 {
	next := getMintedByWallet(postID, addr) + delta
	mintedByWalletTree.Set(walletMintKey(postID, addr), next)
	return next
}

func setFollow(follower, handle string) bool {
	fk := follower + ":" + handle
	if v, ok := followsByFollowerTree.Get(fk); ok && v != nil && v.(bool) {
		return false
	}
	followsByFollowerTree.Set(fk, true)
	followersByHandleTree.Set(handle+":"+follower, true)
	return true
}

func removeFollow(follower, handle string) bool {
	fk := follower + ":" + handle
	if v, ok := followsByFollowerTree.Get(fk); !ok || v == nil || !v.(bool) {
		return false
	}
	followsByFollowerTree.Remove(fk)
	followersByHandleTree.Remove(handle + ":" + follower)
	return true
}

func isFollowingAddr(follower, handle string) bool {
	v, ok := followsByFollowerTree.Get(follower + ":" + handle)
	return ok && v != nil && v.(bool)
}

func getFollowingHandles(follower string) []string {
	start, end := ownerPrefix(follower)
	var out []string
	prefixLen := len(follower) + 1
	followsByFollowerTree.Iterate(start, end, func(k string, v any) bool {
		if v != nil && v.(bool) && len(k) > prefixLen {
			out = append(out, k[prefixLen:])
		}
		return false
	})
	return out
}

func getNote(postID, noteID uint64) (*Note, bool) {
	v, ok := notesByPostTree.Get(avl.PadUint64(postID) + ":" + avl.PadUint64(noteID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Note), true
}

func getSeries(slug string) (*Series, bool) {
	v, ok := seriesTree.Get(slug)
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Series), true
}

func setSeries(s *Series) {
	seriesTree.Set(s.Slug, s)
}

func addSeriesSeq(id uint64, slug string) {
	seriesSeqTree.Set(avl.PadUint64(id), slug)
}

func getAllSeriesOrdered() []*Series {
	var out []*Series
	seriesSeqTree.Iterate("", "", func(_ string, v any) bool {
		if v != nil {
			if s, ok := getSeries(v.(string)); ok {
				out = append(out, s)
			}
		}
		return false
	})
	return out
}

func getMembership(handle, addr string) (*Membership, bool) {
	v, ok := membershipsTree.Get(handle + ":" + addr)
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Membership), true
}

func setMembership(m *Membership) {
	membershipsTree.Set(m.Handle+":"+m.Member.String(), m)
}

func getMembersForHandle(handle string) []*Membership {
	start, end := ownerPrefix(handle)
	var out []*Membership
	membershipsTree.Iterate(start, end, func(_ string, v any) bool {
		if v != nil {
			out = append(out, v.(*Membership))
		}
		return false
	})
	return out
}

func getFollowersForHandle(handle string) []string {
	start, end := ownerPrefix(handle)
	var out []string
	prefixLen := len(handle) + 1
	followersByHandleTree.Iterate(start, end, func(k string, v any) bool {
		if v != nil && v.(bool) && len(k) > prefixLen {
			out = append(out, k[prefixLen:])
		}
		return false
	})
	return out
}
