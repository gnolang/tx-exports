package idox_profile_v2

import "gno.land/p/nt/avl/v0"

const MaxGnomeMints uint64 = 420

type MemberPass struct {
	Owner          address
	Handle         string
	SessionPubKey  string
	JoinedBlock    int64
	PostsCount     uint64
	ThreadsStarted uint64
	CompletedSteps uint64
	HasVerified    bool

	// Voluntary Doxxing & GnoMail 420-Cap Gnome Bonus
	Doxxed      bool
	DisplayName string
	OrgName     string
	XHandle     string
	EmailHash   string // SHA-256 hash only (no plaintext email on-chain)
	HasGnoMail  bool
	GnomeMintID uint64 // 1..420 if verified with GnoMail
}

var (
	admin          address
	relayAddr      address
	profiles       *avl.Tree // address string -> *MemberPass
	handles        *avl.Tree // lowercase handle -> address string
	gnomeMintCount uint64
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
	if m.HasVerified || m.Doxxed || m.PostsCount >= 15 {
		return 3, "Verified"
	}
	if m.PostsCount >= 5 || m.ThreadsStarted > 0 {
		return 2, "Active Voice"
	}
	return 1, "Newcomer"
}
