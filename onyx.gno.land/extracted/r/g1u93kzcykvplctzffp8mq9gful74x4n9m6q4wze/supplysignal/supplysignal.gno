// Package supplysignal is a public bulletin board. The only state transitions
// are creation by a wallet and one-way fulfillment by that same wallet.
package supplysignal

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	need      = "Need"
	offer     = "Offer"
	open      = "Open"
	fulfilled = "Fulfilled"
)

type post struct {
	ID          int
	Kind        string
	Category    string
	Area        string
	Description string
	ContactLink string
	Owner       address
	Status      string
}

// Only posts holds records. Each ID also belongs to exactly one of the
// three key-only indexes, so even a sparse view takes a bounded page of reads.
var (
	posts      avl.Tree
	openNeeds  avl.Tree
	openOffers avl.Tree
	closed     avl.Tree
)

// CreatePost publishes a Need or Offer as Open and returns its permanent ID.
// Use only a broad area and item details. No names, addresses, phones, sensitive
// information or private links. Pass an empty contact for no group link.
func CreatePost(cur realm, kind, category, area, description, contact string) int {
	owner := wallet(cur)
	if kind != need && kind != offer {
		panic("Choose Need or Offer")
	}

	// No deletes: the count is also the last assigned ID. Validate all fields
	// before writing either the record or its index.
	p := post{
		ID:          posts.Size() + 1,
		Kind:        kind,
		Category:    plainText("Category", category, 32, false),
		Area:        plainText("Area", area, 48, false),
		Description: plainText("Description", description, 180, true),
		ContactLink: groupLink(contact),
		Owner:       owner,
		Status:      open,
	}
	key := postKey(p.ID)
	posts.Set(key, p)
	openIndex(kind).Set(key, true)
	return p.ID
}

// MarkFulfilled closes an open post permanently. Sign with its posting wallet.
func MarkFulfilled(cur realm, id int) {
	caller := wallet(cur)
	p, ok := lookup(id)
	if !ok {
		panic("Post not found")
	}
	if caller != p.Owner {
		panic("Only the posting wallet can mark this post fulfilled")
	}
	if p.Status != open {
		panic("Post already fulfilled")
	}

	p.Status = fulfilled
	key := postKey(id)
	posts.Set(key, p)
	openIndex(p.Kind).Remove(key)
	closed.Set(key, true)
}

// Check the live immediate caller. Never authorize based on a supplied
// address or on the origin of a forwarded call. Reject MsgRun scripts too.
func wallet(cur realm) address {
	caller := cur.Previous()
	if !cur.IsCurrent() || !caller.IsUserCall() || caller.Address() == "" {
		panic("Call directly from a wallet")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("SupplySignal does not accept funds")
	}
	return caller.Address()
}

func openIndex(kind string) *avl.Tree {
	if kind == need {
		return &openNeeds
	}
	return &openOffers
}

// The AVL keys sort lexically. Pad positive IDs so 10 sorts after 9.
func postKey(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 19-len(s)) + s
}

func lookup(id int) (post, bool) {
	if id < 1 || id > posts.Size() {
		return post{}, false
	}
	p, ok := posts.Get(postKey(id)).(post)
	return p, ok
}
