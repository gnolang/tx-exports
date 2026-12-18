package idox_profile_v2

import "strings"

// VerifyDox marks a member as voluntarily doxxed (unlocking the glowing rim)
// and issues a numbered Gnome PFP (#1..#420) if verified via GnoMail.
func VerifyDox(cur realm, member address, displayName, orgName, xHandle, emailHash string, isGnoMail bool) uint64 {
	caller := cur.Previous().Address()
	if caller != admin && caller != relayAddr {
		panic("unauthorized: admin or verifier relay only")
	}
	v := profiles.Get(member.String())
	if v == nil {
		panic("member pass not found")
	}
	m := v.(*MemberPass)
	m.Doxxed = true
	m.DisplayName = strings.TrimSpace(displayName)
	m.OrgName = strings.TrimSpace(orgName)
	m.XHandle = strings.TrimPrefix(strings.TrimSpace(xHandle), "@")
	m.EmailHash = strings.TrimSpace(emailHash)

	if isGnoMail && !m.HasGnoMail {
		m.HasGnoMail = true
		if m.GnomeMintID == 0 && gnomeMintCount < MaxGnomeMints {
			gnomeMintCount++
			m.GnomeMintID = gnomeMintCount
		}
	}
	return m.GnomeMintID
}

func GnomeMintsRemaining() uint64 {
	if gnomeMintCount >= MaxGnomeMints {
		return 0
	}
	return MaxGnomeMints - gnomeMintCount
}
