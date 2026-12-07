// Package phaigodemo shows another realm building on Phaigo. A sponsor funds a
// public red packet with any registered GRC20 through this realm; this realm
// owns the packet on Phaigo and, once it expires, anyone can trigger the
// return of what is left, which always goes back to the sponsor.
package phaigodemo

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/nt/grc20reg/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
	"gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

const (
	phaigoPath = "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
	expiry     = 86400
)

type sponsorship struct {
	Sponsor  address
	TokenKey string
	Amount   int64
	Returned bool
}

var sponsored = avl.NewTree() // packet id -> *sponsorship

// SponsorPacket pulls amount of tokenKey from the caller (who must have
// approved this realm's address), and opens a public random-split packet on
// Phaigo with `slots` shares that expires in 24 hours.
func SponsorPacket(cur realm, tokenKey string, amount int64, slots int64, memo string) uint64 {
	tok := grc20reg.Get(tokenKey)
	if tok == nil {
		panic("token not registered: " + tokenKey)
	}
	sponsor := cur.Previous().Address()
	teller := tok.RealmTeller(0, cur)
	if err := teller.TransferFrom(0, cur, sponsor, cur.Address(), amount); err != nil {
		panic(err)
	}
	if err := teller.Approve(0, cur, chain.PackageAddress(phaigoPath), amount); err != nil {
		panic(err)
	}
	id := phaigo.CreateRedPacketGRC20(cross(cur), tokenKey, amount, slots, true, 1, "", memo, expiry, false)
	sponsored.Set(strconv.FormatUint(id, 10), &sponsorship{Sponsor: sponsor, TokenKey: tokenKey, Amount: amount})
	return id
}

// ReturnLeftover reclaims an expired sponsored packet from Phaigo and forwards
// the remainder to its sponsor. Anyone may call it.
func ReturnLeftover(cur realm, packetID uint64) int64 {
	v := sponsored.Get(strconv.FormatUint(packetID, 10))
	if v == nil {
		panic("not a sponsored packet")
	}
	s := v.(*sponsorship)
	if s.Returned {
		panic("already returned")
	}
	amount := phaigo.ReclaimRedPacket(cross(cur), packetID) // panics unless expired
	s.Returned = true
	if err := grc20reg.MustGet(s.TokenKey).RealmTeller(0, cur).Transfer(0, cur, s.Sponsor, amount); err != nil {
		panic(err)
	}
	return amount
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Phaigo demo: sponsored red packets\n\n")
	b.WriteString("Packets opened through this realm on [Phaigo](" + strings.TrimPrefix(phaigoPath, "gno.land") + "). ")
	b.WriteString("Leftovers go back to the sponsor after expiry.\n\n")
	if sponsored.Size() == 0 {
		b.WriteString("No sponsored packets yet.\n")
		return b.String()
	}
	b.WriteString("| Packet | Sponsor | Amount | Progress | Shares left |\n|---|---|---|---|---|\n")
	sponsored.ReverseIterate("", "", func(k string, v any) bool {
		s := v.(*sponsorship)
		id, _ := strconv.ParseUint(k, 10, 64)
		remAmount, remSlots, _ := phaigo.PacketState(id)
		paid := s.Amount - remAmount
		if s.Returned {
			paid = s.Amount
		}
		b.WriteString("| [#" + k + "](" + strings.TrimPrefix(phaigoPath, "gno.land") + ":packet/" + k + ") | " +
			string(s.Sponsor) + " | " + strconv.FormatInt(s.Amount, 10) + " " + sanitize.InlineText(s.TokenKey) + " | " +
			p.ProgressBarImage("paid out", paid, s.Amount, 100, 10, "#2b8a3e") + " | " + strconv.FormatInt(remSlots, 10) + " |\n")
		return false
	})
	return b.String()
}
