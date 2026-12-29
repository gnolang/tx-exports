package oracle

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/council/v1"
)

const (
	KeyAddPoster    = "add_poster"
	KeyRemovePoster = "remove_poster"
	KeySpeedLimit   = "speed_limit_bps_per_hour"
	KeyAddSigner    = "add_signer"
	KeyRemoveSigner = "remove_signer"
	KeyThreshold    = "threshold"
)

func CouncilSigners() []address { return board.Signers() }
func GetProposal(id uint64) (council.Proposal, bool) { return board.Get(id) }

func requireSigner(who address) {
	if !board.IsSigner(who) {
		panic(ErrNotSigner)
	}
}

func ProposeChange(cur realm, key string, value uint64, addr address) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	validate(key, value, addr)
	id := board.Propose(who, key, value, addr, runtime.ChainHeight())
	chain.Emit("oracle_council_propose", "id", uitoa(id), "by", string(who), "key", key, "value", uitoa(value), "addr", string(addr))
	return id
}

func ApproveChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	board.Approve(who, id, runtime.ChainHeight())
	chain.Emit("oracle_council_approve", "id", uitoa(id), "by", string(who))
}

func CancelChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	board.Cancel(who, id, runtime.ChainHeight())
	chain.Emit("oracle_council_cancel_vote", "id", uitoa(id), "by", string(who))
}

func ExecuteChange(cur realm, id uint64) {
	noSend(cur)
	requireSigner(cur.Previous().Address())
	p, ok := board.Get(id)
	if !ok {
		panic(ErrNoProposal)
	}
	validate(p.Key, p.Value, p.Addr)
	p = board.Take(id, runtime.ChainHeight(), delayFor(p.Key, p.Addr), ExecutionWindowBlocks)
	apply(p.Key, p.Value, p.Addr)
	chain.Emit("oracle_council_execute", "id", uitoa(id), "key", p.Key, "value", uitoa(p.Value), "addr", string(p.Addr))
}

// Removing a signer applies at once, and so does removing a poster (like
// changing a lock after a lost key) unless that would leave posters added in
// the last 14 days as a strict majority: then it waits 48 hours too, so the council
// cannot add its own posters and remove the honest ones to steer the price.
func delayFor(key string, addr address) int64 {
	if key == KeyRemoveSigner {
		return 0
	}
	if key == KeyRemovePoster && !recentMajorityAfterRemoving(addr) {
		return 0
	}
	return ChangeDelayBlocks
}

func recentMajorityAfterRemoving(addr address) bool {
	now := runtime.ChainHeight()
	old, recent := 0, 0
	for _, p := range posters {
		if p.addr == addr {
			continue
		}
		if p.addedAt > 0 && now-p.addedAt < RecentPosterBlocks {
			recent++
		} else {
			old++
		}
	}
	return recent > old
}

func validate(key string, value uint64, addr address) {
	switch key {
	case KeyAddPoster:
		if addr == "" || !addr.IsValid() || posterIndex(addr) >= 0 || len(posters) >= MaxPosters {
			panic(ErrBadSetting)
		}
	case KeyRemovePoster:
		// Keep at least two posters, the fewest that can give a price.
		if posterIndex(addr) < 0 || len(posters) <= 2 {
			panic(ErrBadSetting)
		}
	case KeySpeedLimit:
		if value < uint64(MinSpeedLimitBps) || value > uint64(MaxSpeedLimitBps) {
			panic(ErrBadSetting)
		}
	case KeyAddSigner:
		if addr == "" || !addr.IsValid() {
			panic(ErrBadSetting)
		}
	case KeyRemoveSigner:
		requireSigner(addr)
	case KeyThreshold:
		if value < CouncilThreshold || value > uint64(len(board.Signers())) {
			panic(ErrBadSetting)
		}
	default:
		panic(ErrBadSetting)
	}
}

func apply(key string, value uint64, addr address) {
	switch key {
	case KeyAddPoster:
		posters = append(posters, poster{addr: addr, addedAt: runtime.ChainHeight()})
	case KeyRemovePoster:
		i := posterIndex(addr)
		posters = append(posters[:i:i], posters[i+1:]...)
	case KeySpeedLimit:
		speedLimitBps = int64(value)
	case KeyAddSigner:
		board.AddSigner(addr, runtime.ChainHeight())
	case KeyRemoveSigner:
		board.RemoveSigner(addr, runtime.ChainHeight())
	case KeyThreshold:
		board.SetThreshold(int(value), runtime.ChainHeight())
	}
}

func uitoa(v uint64) string {
	if v == 0 {
		return "0"
	}
	s := ""
	for v > 0 {
		s = string(rune('0'+v%10)) + s
		v /= 10
	}
	return s
}

func noSend(cur realm) {
	if len(unsafe.OriginSend()) != 0 {
		panic(ErrBadSend)
	}
}
