package pulse_badges

import (
	"chain/runtime"
	"strconv"
	"strings"
)

func normalizeKind(kind string) string {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "gnome":
		return "gnome"
	case "atone":
		return "atone"
	case "badger":
		return "badger"
	default:
		panic("invalid badge choice: must be gnome, atone, or badger")
	}
}

// MintPulseBadge locks in a wallet's one-time lifetime Pulse Badge NFT.
func MintPulseBadge(cur realm, kind string) uint64 {
	caller := cur.Previous().Address()
	if mintedByAddr.Has(caller.String()) {
		panic("wallet has already minted its lifetime Pulse Badge")
	}

	k := normalizeKind(kind)
	nextTokenID++
	id := nextTokenID

	b := &PulseBadge{
		TokenID:     id,
		Kind:        k,
		Seed:        caller.String(),
		Owner:       caller,
		MintedBlock: runtime.ChainHeight(),
	}
	tokens.Set(strconv.FormatUint(id, 10), b)
	mintedByAddr.Set(caller.String(), id)
	addOwnerToken(caller, id)
	return id
}

func OwnerOf(tokenID uint64) address {
	raw := tokens.Get(strconv.FormatUint(tokenID, 10))
	if raw == nil {
		panic("token not found")
	}
	return raw.(*PulseBadge).Owner
}

func BalanceOf(owner address) uint64 {
	raw := ownerTokens.Get(owner.String())
	if raw == nil {
		return 0
	}
	return uint64(len(raw.([]uint64)))
}

func TokenURI(tokenID uint64) string {
	return ":svg/" + strconv.FormatUint(tokenID, 10)
}

func SetTransfersEnabled(cur realm, enabled bool) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	transfersEnabled = enabled
}

func SetAdmin(cur realm, newAdmin address) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	if newAdmin == "" {
		panic("invalid admin address")
	}
	adminAddr = newAdmin
}

func TransferFrom(cur realm, from, to address, tokenID uint64) {
	if !transfersEnabled {
		panic("soulbound: Pulse Badge transfers are locked until marketplace opens")
	}
	if to == "" {
		panic("invalid recipient address")
	}
	caller := cur.Previous().Address()
	raw := tokens.Get(strconv.FormatUint(tokenID, 10))
	if raw == nil {
		panic("token not found")
	}
	b := raw.(*PulseBadge)
	if b.Owner != from || caller != from {
		panic("unauthorized: caller does not own token")
	}
	removeOwnerToken(from, tokenID)
	b.Owner = to
	addOwnerToken(to, tokenID)
}

func SafeTransferFrom(cur realm, from, to address, tokenID uint64) {
	TransferFrom(cur, from, to, tokenID)
}

func addOwnerToken(owner address, id uint64) {
	var list []uint64
	if raw := ownerTokens.Get(owner.String()); raw != nil {
		list = raw.([]uint64)
	}
	ownerTokens.Set(owner.String(), append(list, id))
}

func removeOwnerToken(owner address, id uint64) {
	raw := ownerTokens.Get(owner.String())
	if raw == nil {
		return
	}
	list := raw.([]uint64)
	out := make([]uint64, 0, len(list))
	for _, x := range list {
		if x != id {
			out = append(out, x)
		}
	}
	ownerTokens.Set(owner.String(), out)
}

func activeBadgeFor(addr string) (*PulseBadge, bool) {
	raw := ownerTokens.Get(addr)
	if raw == nil {
		return nil, false
	}
	list := raw.([]uint64)
	if len(list) == 0 {
		return nil, false
	}
	tok := tokens.Get(strconv.FormatUint(list[0], 10))
	if tok == nil {
		return nil, false
	}
	return tok.(*PulseBadge), true
}
