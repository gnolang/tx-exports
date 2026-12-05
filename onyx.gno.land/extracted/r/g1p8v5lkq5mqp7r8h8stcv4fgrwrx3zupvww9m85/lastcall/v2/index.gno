package lastcall

// Open positions and pending orders live in ordered trees, globally and per
// owner, so list reads walk only what is open and the keeper can page them.

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const maxPage = 200

var (
	perps       = avl.NewTree()
	ownerPerps  = avl.NewTree()
	limits      = avl.NewTree()
	ownerLimits = avl.NewTree()
)

func idKey(id uint64) string { return seqid.ID(id).String() }

func ownerTree(index *avl.Tree, owner address) *avl.Tree {
	if v := index.Get(owner.String()); v != nil {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	index.Set(owner.String(), t)
	return t
}

func putItem(all, index *avl.Tree, owner address, id uint64, item any) {
	all.Set(idKey(id), item)
	ownerTree(index, owner).Set(idKey(id), item)
}

func dropItem(all, index *avl.Tree, owner address, id uint64) {
	all.Remove(idKey(id))
	t := ownerTree(index, owner)
	t.Remove(idKey(id))
	if t.Size() == 0 {
		index.Remove(owner.String())
	}
}

func eachOwned(index *avl.Tree, owner address, cb func(item any)) {
	v := index.Get(owner.String())
	if v == nil {
		return
	}
	v.(*avl.Tree).Iterate("", "", func(_ string, item any) bool {
		cb(item)
		return false
	})
}

func eachPage(all *avl.Tree, offset, count int, cb func(item any)) {
	if offset < 0 || count <= 0 {
		return
	}
	if count > maxPage {
		count = maxPage
	}
	all.IterateByOffset(offset, count, func(_ string, item any) bool {
		cb(item)
		return false
	})
}

func joinRow(out, row string) string {
	if out == "" {
		return row
	}
	return out + ";" + row
}

// OpenPerpCount and LimitCount tell the keeper how many pages to read.
func OpenPerpCount() int { return perps.Size() }

func LimitCount() int { return limits.Size() }
