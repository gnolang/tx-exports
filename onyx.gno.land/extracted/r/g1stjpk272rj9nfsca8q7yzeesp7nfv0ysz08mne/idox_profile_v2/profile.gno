package idox_profile_v2

import (
	"chain/runtime"
	"strings"
)

// ClaimMemberPass mints a 1-per-wallet Soulbound identity + Option B relay session key.
func ClaimMemberPass(cur realm, handle, sessionPubKey string) {
	caller := cur.Previous().Address()
	if profiles.Has(caller.String()) {
		panic("member pass already claimed for this wallet")
	}
	h := strings.TrimSpace(handle)
	if len(h) < 2 || len(h) > 24 {
		panic("handle must be 2 to 24 characters")
	}
	low := strings.ToLower(h)
	if handles.Has(low) {
		panic("handle already taken")
	}
	m := &MemberPass{
		Owner:         caller,
		Handle:        h,
		SessionPubKey: strings.TrimSpace(sessionPubKey),
		JoinedBlock:   runtime.ChainHeight(),
	}
	profiles.Set(caller.String(), m)
	handles.Set(low, caller.String())
}

// RotateSessionKey lets a user sign in from a new browser or device.
func RotateSessionKey(cur realm, sessionPubKey string) {
	caller := cur.Previous().Address()
	v := profiles.Get(caller.String())
	if v == nil {
		panic("claim member pass first")
	}
	v.(*MemberPass).SessionPubKey = strings.TrimSpace(sessionPubKey)
}

func SetRelay(cur realm, relay address) {
	if cur.Previous().Address() != admin {
		panic("unauthorized: admin only")
	}
	relayAddr = relay
}

// RecordActivity lets the Option B relay batch-sync chat/milestone stats on-chain.
func RecordActivity(cur realm, member address, postsDelta, threadsDelta, stepsDelta uint64, verified bool) {
	caller := cur.Previous().Address()
	if caller != admin && caller != relayAddr {
		panic("unauthorized: admin or relay only")
	}
	v := profiles.Get(member.String())
	if v == nil {
		panic("member not found")
	}
	m := v.(*MemberPass)
	m.PostsCount += postsDelta
	m.ThreadsStarted += threadsDelta
	m.CompletedSteps += stepsDelta
	if verified {
		m.HasVerified = true
	}
}
