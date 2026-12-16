package crossguard_hub

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestHubRegistrationAndTelemetry(cur realm, t *testing.T) {
	vaultPath := "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_vault"

	// EOA cannot spoof CodeRealm registration
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	err := RegisterRealm(cross(cur), "Fake", "spoof", 100, 1000, 3600)
	uassert.ErrorIs(t, err, ErrCodeRealmRequired)
	uassert.Equal(t, RegisteredCount(), 0)

	// Deployed CodeRealm registers itself unforgeably via cross(cur)
	testing.SetRealm(testing.NewCodeRealm(vaultPath))
	urequire.NoError(t, RegisterRealm(cross(cur), "Agent Treasury Vault", "Live ugnot vault guarded by CrossGuard", 250_000, 1_000_000, 3600))
	uassert.Equal(t, RegisteredCount(), 1)

	urequire.NoError(t, RecordTelemetry(cross(cur), true, "ALLOWED", "CODE_REALM", 100_000, false, "routine ops"))
	urequire.NoError(t, RecordTelemetry(cross(cur), false, "ERR_PER_TX_CAP_EXCEEDED", "CODE_REALM", 900_000, false, "runaway drain"))

	prof, ok := GetRealmProfile(vaultPath)
	uassert.True(t, ok)
	uassert.Equal(t, prof.AllowedCount, uint64(1))
	uassert.Equal(t, prof.BlockedCount, uint64(1))
	uassert.Equal(t, prof.VolumeAllowed, int64(100_000))
	uassert.Equal(t, prof.VolumeBlocked, int64(900_000))

	// Pause state sync
	urequire.NoError(t, SetRealmPaused(cross(cur), true))
	prof, _ = GetRealmProfile(vaultPath)
	uassert.True(t, prof.Paused)

	// JSON snapshot & Render output
	js := GetSnapshotJSON()
	uassert.True(t, strings.Contains(js, `"registered_count":1`))
	uassert.True(t, strings.Contains(js, `"ERR_PER_TX_CAP_EXCEEDED"`))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Agent Treasury Vault"))
	uassert.True(t, strings.Contains(home, "ERR_PER_TX_CAP_EXCEEDED"))

	integ := Render("integrate")
	uassert.True(t, strings.Contains(integ, "Integrate CrossGuard in 5 Lines"))

	sec := Render("security")
	uassert.True(t, strings.Contains(sec, "runtime.GetSessionInfo()"))
}
