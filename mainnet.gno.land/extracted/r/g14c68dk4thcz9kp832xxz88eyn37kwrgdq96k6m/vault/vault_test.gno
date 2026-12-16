package vault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

var realmAddr = chain.PackageAddress("gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/vault")

const salt = "00112233445566778899aabbccddeeff"

func mailTime(name string) int64 {
	hs, _ := dkim.ParseHeaders(vecMail[name])
	for _, h := range hs {
		if strings.ToLower(h.Name) == "dkim-signature" {
			s, err := dkim.ParseSignature(h)
			if err != nil {
				panic(err)
			}
			return s.Timestamp
		}
	}
	panic("no signature")
}

func setTime(t int64) { testing.SetContext(testing.Context{Time: time.Unix(t, 0), Height: 100}) }

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot") }

func fund(amount int64) {
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", amount}})
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

func wipe() {
	vaults, byOwner, nextID, stats = avl.Tree{}, avl.Tree{}, 1, Stats{}
	setTime(mailTime("alice") + 3600)
}

// The example.com test key lives in Cachet's registry; seed it once.
func needKey() bool {
	_, _, err := cachet.VerifyHeaders(vecMail["alice"])
	return strings.Contains(err, "no known key")
}

func TestRecoveryLifecycle(cur realm, t *testing.T) {
	wipe()
	if needKey() {
		testing.SetRealm(testing.NewUserRealm(cachet.Admin()))
		cachet.SeedKey(cross(cur), "example.com", "rsa2048", exampleKeyTXT)
	}
	commit := VaultCommitment("Alice@Example.com ", salt)
	uassert.Equal(t, VaultCommitment("alice@example.com", salt), commit)

	// Carol (Alice's old wallet) opens a vault tied to alice@example.com.
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(5_000_000)
	id := CreateVault(cross(cur), commit, 3)
	uassert.Equal(t, uint64(1), id)
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(5_000_000), stats.Held)

	// Alice lost Carol's key. From a new wallet (Bob) she proves her inbox.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	StartRecovery(cross(cur), id, salt, vecMail["alice_names_bob"])
	v := getVault(id)
	uassert.True(t, v.Recovery != nil)
	uassert.Equal(t, vecBob, v.Recovery.NewOwner)
	uassert.Equal(t, "example.com", v.Recovery.Domain)

	// Too early to finish, for anyone.
	uassert.AbortsContains(t, cur, "has not ended", func() { FinishRecovery(cross(cur), id) })

	// After 3 days anyone can finish it; Bob owns the vault.
	setTime(mailTime("alice") + 3600 + 3*day)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	FinishRecovery(cross(cur), id)
	uassert.Equal(t, vecBob, getVault(id).Owner)
	uassert.Equal(t, 1, stats.Completed)

	// The old key is locked out; the new one can withdraw.
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.AbortsContains(t, cur, "only the vault owner", func() { Withdraw(cross(cur), id, 0) })
	testing.SetRealm(testing.NewUserRealm(vecBob))
	before := balance(vecBob)
	Withdraw(cross(cur), id, 0)
	uassert.Equal(t, before+5_000_000, balance(vecBob))
	uassert.Equal(t, int64(0), getVault(id).Balance)
	uassert.Equal(t, `[{"id":1,`, VaultsByOwnerJSON(vecBob)[:9])
	uassert.Equal(t, "[]", VaultsByOwnerJSON(vecCarol))
}

func TestOwnerCanCancel(cur realm, t *testing.T) {
	wipe()
	if needKey() {
		testing.SetRealm(testing.NewUserRealm(cachet.Admin()))
		cachet.SeedKey(cross(cur), "example.com", "rsa2048", exampleKeyTXT)
	}
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(1_000_000)
	id := CreateVault(cross(cur), VaultCommitment("alice@example.com", salt), 1)
	testing.SetOriginSend(nil)

	// Someone with access to the inbox starts a recovery; the owner cancels.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	StartRecovery(cross(cur), id, salt, vecMail["alice_names_bob"])
	uassert.AbortsContains(t, cur, "only the vault owner", func() { CancelRecovery(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	CancelRecovery(cross(cur), id)
	uassert.True(t, getVault(id).Recovery == nil)
	setTime(mailTime("alice") + 3600 + 2*day)
	uassert.AbortsContains(t, cur, "no recovery is pending", func() { FinishRecovery(cross(cur), id) })

	// Changing the email also cancels a pending recovery.
	setTime(mailTime("alice") + 3600)
	testing.SetRealm(testing.NewUserRealm(vecBob))
	StartRecovery(cross(cur), id, salt, vecMail["alice_names_bob"])
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	SetEmail(cross(cur), id, VaultCommitment("carol@example.com", salt))
	uassert.True(t, getVault(id).Recovery == nil)
	uassert.Equal(t, 2, stats.Cancelled)
}

func TestRecoveryAttacks(cur realm, t *testing.T) {
	wipe()
	if needKey() {
		testing.SetRealm(testing.NewUserRealm(cachet.Admin()))
		cachet.SeedKey(cross(cur), "example.com", "rsa2048", exampleKeyTXT)
	}
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(1_000_000)
	id := CreateVault(cross(cur), VaultCommitment("alice@example.com", salt), 2)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(vecBob))
	// Wrong salt.
	uassert.AbortsContains(t, cur, "does not match", func() {
		StartRecovery(cross(cur), id, "ffffffffffffffffffffffffffffffff", vecMail["alice_names_bob"])
	})
	// Malformed salt.
	uassert.AbortsContains(t, cur, "32 hex", func() { StartRecovery(cross(cur), id, "abc", vecMail["alice_names_bob"]) })
	// Right inbox, but the Subject names someone else (Alice's own wallet).
	uassert.AbortsContains(t, cur, "signed Subject must be", func() { StartRecovery(cross(cur), id, salt, vecMail["alice"]) })
	// Bob emails Alice with the subject "cachet:<bob>"; her auto-reply is signed by her
	// provider and contains it, but it is not a recovery email she wrote.
	uassert.AbortsContains(t, cur, "signed Subject must be exactly", func() {
		StartRecovery(cross(cur), id, salt, vecMail["alice_autoreply_bob"])
	})
	// A different mailbox (Bob's own email) does not match the commitment.
	uassert.AbortsContains(t, cur, "does not match", func() { StartRecovery(cross(cur), id, salt, vecMail["bob"]) })
	// A Subject rewritten after signing fails the signature.
	uassert.AbortsContains(t, cur, "email rejected", func() { StartRecovery(cross(cur), id, salt, vecMail["alice_tampered"]) })
	// An unsigned Subject is not accepted.
	unsigned := "Subject: cachet:" + vecBob.String() + "\r\n" + vecMail["alice_no_subject"]
	uassert.AbortsContains(t, cur, "not covered", func() { StartRecovery(cross(cur), id, salt, unsigned) })
	// An extra, unsigned Subject prepended above a signed one is refused.
	injected := "Subject: cachet:" + vecBob.String() + "\r\n" + vecMail["alice"]
	uassert.AbortsContains(t, cur, "exactly one Subject", func() { StartRecovery(cross(cur), id, salt, injected) })
	// A second signature header is refused.
	twoSigs := vecMail["alice_names_bob"] + "DKIM-Signature: v=1; a=rsa-sha256; d=example.com; s=rsa2048; h=from; bh=; b=\r\n"
	uassert.AbortsContains(t, cur, "exactly one DKIM-Signature", func() { StartRecovery(cross(cur), id, salt, twoSigs) })
	// An email older than 7 days is refused.
	setTime(mailTime("alice_names_bob") + 8*day)
	uassert.AbortsContains(t, cur, "more than 7 days old", func() {
		StartRecovery(cross(cur), id, salt, vecMail["alice_names_bob"])
	})
	// The owner cannot "recover" to themselves.
	setTime(mailTime("alice") + 3600)
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.AbortsContains(t, cur, "already own", func() { StartRecovery(cross(cur), id, salt, vecMail["alice_names_bob"]) })
	uassert.True(t, getVault(id).Recovery == nil)
}

func TestValidation(cur realm, t *testing.T) {
	wipe()
	good := VaultCommitment("alice@example.com", salt)
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(5_000)
	uassert.AbortsContains(t, cur, "deposit at least", func() { CreateVault(cross(cur), good, 3) })
	fund(1_000_000)
	uassert.AbortsContains(t, cur, "64 lowercase hex", func() { CreateVault(cross(cur), "ABC", 3) })
	uassert.AbortsContains(t, cur, "between 1 and 30", func() { CreateVault(cross(cur), good, 0) })
	uassert.AbortsContains(t, cur, "between 1 and 30", func() { CreateVault(cross(cur), good, 31) })
	id := CreateVault(cross(cur), good, 30)

	// Deposits from anyone; withdrawals only by the owner, within the balance.
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	fund(250_000)
	Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(1_250_000), getVault(id).Balance)
	uassert.AbortsContains(t, cur, "only the vault owner", func() { Withdraw(cross(cur), id, 1) })
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.AbortsContains(t, cur, "between 1 and the vault balance", func() { Withdraw(cross(cur), id, 2_000_000) })
	Withdraw(cross(cur), id, 250_000)
	uassert.Equal(t, int64(1_000_000), getVault(id).Balance)
	uassert.AbortsContains(t, cur, "no such vault", func() { Withdraw(cross(cur), 99, 1) })

	uassert.Equal(t, "null", VaultJSON(99))
	uassert.True(t, strings.Contains(StatsJSON(), `"vaults":1`))
	uassert.True(t, strings.Contains(Render(""), "Vault #1"))
	uassert.True(t, strings.Contains(Render("1"), "30 days"))
}
