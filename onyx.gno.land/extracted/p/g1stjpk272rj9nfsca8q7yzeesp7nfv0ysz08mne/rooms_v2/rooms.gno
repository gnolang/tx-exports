package rooms_v2

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

type RoomMode uint8

const (
	ModePublicBoard  RoomMode = 1
	ModePrivateVault RoomMode = 2
)

// Gate decides whether a caller can access or write to a room.
type Gate interface {
	CanAccess(room *Room, caller address) bool
}

// OpenGate allows any address (for public forums/boards).
type OpenGate struct{}

func (OpenGate) CanAccess(_ *Room, _ address) bool { return true }

// AllowlistGate restricts access to explicitly approved addresses.
type AllowlistGate struct {
	Allowed *avl.Tree // address string -> bool
}

func NewAllowlistGate(addrs ...address) *AllowlistGate {
	t := avl.NewTree()
	for _, a := range addrs {
		t.Set(a.String(), true)
	}
	return &AllowlistGate{Allowed: t}
}

func (g *AllowlistGate) CanAccess(_ *Room, caller address) bool {
	return g.Allowed.Has(caller.String())
}

type PublicPost struct {
	Sender      address
	BodyOrCID   string
	BlockHeight int64
}

type Room struct {
	ID          string
	Mode        RoomMode
	GateRule    string // opaque rule interpreted by the realm's Gate
	ContextRef  string // optional external reference (vault ID, proposal ID, etc.)
	WrappedKeys *avl.Tree
	HeadCID     string
	Posts       []PublicPost
	Archived    bool
	Creator     address
}

type Hub struct {
	Title      string
	Gate       Gate
	Rooms      *avl.Tree // roomID -> *Room
	EncPubKeys *avl.Tree // addr string -> pubkey string
}

func NewHub(title string, gate Gate) *Hub {
	if gate == nil {
		gate = OpenGate{}
	}
	return &Hub{
		Title:      title,
		Gate:       gate,
		Rooms:      avl.NewTree(),
		EncPubKeys: avl.NewTree(),
	}
}

func (h *Hub) RegisterEncryptionKey(caller address, pubKey string) {
	if pubKey == "" {
		panic("empty encryption public key")
	}
	h.EncPubKeys.Set(caller.String(), pubKey)
}

func (h *Hub) CreateRoom(caller address, roomID string, mode uint8, gateRule, contextRef string) {
	if roomID == "" {
		panic("empty room id")
	}
	if h.Rooms.Has(roomID) {
		panic("room already exists")
	}
	r := &Room{
		ID:          roomID,
		Mode:        RoomMode(mode),
		GateRule:    gateRule,
		ContextRef:  contextRef,
		WrappedKeys: avl.NewTree(),
		Creator:     caller,
	}
	if !h.Gate.CanAccess(r, caller) {
		panic("unauthorized: gate check failed")
	}
	h.Rooms.Set(roomID, r)
}

func (h *Hub) mustAuthorizeWrite(caller address, roomID string) *Room {
	v := h.Rooms.Get(roomID)
	if v == nil {
		panic("room not found")
	}
	r := v.(*Room)
	if r.Archived {
		panic("room is archived")
	}
	if !h.Gate.CanAccess(r, caller) {
		panic("unauthorized: gate check failed")
	}
	return r
}

func (h *Hub) PostPublic(caller address, roomID, bodyOrCID string) {
	r := h.mustAuthorizeWrite(caller, roomID)
	if r.Mode != ModePublicBoard {
		panic("room is private; use SyncEncryptedHead")
	}
	r.Posts = append(r.Posts, PublicPost{
		Sender:      caller,
		BodyOrCID:   bodyOrCID,
		BlockHeight: runtime.ChainHeight(),
	})
}

func (h *Hub) SetWrappedKey(caller address, roomID string, member address, wrappedKey string) {
	r := h.mustAuthorizeWrite(caller, roomID)
	if r.Mode != ModePrivateVault {
		panic("wrapped keys only apply to private vaults")
	}
	r.WrappedKeys.Set(member.String(), wrappedKey)
}

func (h *Hub) SyncEncryptedHead(caller address, roomID, headCID string) {
	r := h.mustAuthorizeWrite(caller, roomID)
	if r.Mode != ModePrivateVault {
		panic("room is public; use PostPublic")
	}
	r.HeadCID = headCID
}

func (h *Hub) CanAccess(roomID string, user address) bool {
	v := h.Rooms.Get(roomID)
	if v == nil {
		return false
	}
	return h.Gate.CanAccess(v.(*Room), user)
}
