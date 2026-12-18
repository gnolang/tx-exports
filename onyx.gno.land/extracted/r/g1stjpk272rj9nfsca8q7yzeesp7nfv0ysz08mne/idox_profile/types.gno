package idox_profile

import "gno.land/p/nt/avl/v0"

type MemberPass struct {
	Owner          address
	Handle         string
	SessionPubKey  string // Authorized Option B relay key (sign once, chat zero-gas)
	JoinedBlock    int64
	PostsCount     uint64
	ThreadsStarted uint64
	CompletedSteps uint64
	HasVerified    bool
}

var (
	admin     address
	relayAddr address
	profiles  *avl.Tree // address string -> *MemberPass
	handles   *avl.Tree // lowercase handle -> address string
)

func init(cur realm) {
	admin = cur.Previous().Address()
	if admin == "" {
		admin = cur.Address()
	}
	relayAddr = admin
	profiles = avl.NewTree()
	handles = avl.NewTree()
}

func stageOf(m *MemberPass) (int, string) {
	if m.CompletedSteps > 0 || m.PostsCount >= 30 {
		return 4, "Steward"
	}
	if m.HasVerified || m.PostsCount >= 15 {
		return 3, "Verified"
	}
	if m.PostsCount >= 5 || m.ThreadsStarted > 0 {
		return 2, "Active Voice"
	}
	return 1, "Newcomer"
}
