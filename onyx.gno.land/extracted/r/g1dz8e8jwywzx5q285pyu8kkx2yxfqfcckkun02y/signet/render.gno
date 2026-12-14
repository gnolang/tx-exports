package signet

import (
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"
)

// Render provides the native gnoweb Markdown explorer for Signet:
//   - ""              -> Protocol overview, live telemetry, architecture, gas table, SDK snippets
//   - "account/<id>"  -> Per-account dashboard with inline pure-Gno SVG Key-Ring & assertion telemetry
//   - "dkim"          -> Auditable on-chain DKIM selector key anchor registry
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "dkim" {
		return renderDKIMRegistry()
	}
	if strings.HasPrefix(path, "account/") {
		id := strings.TrimPrefix(path, "account/")
		return renderAccount(id)
	}
	return "# Signet — Not Found\n\nUnknown route: `" + path + "`\n\n[Back to Signet Overview](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet)"
}

func renderHome() string {
	var sb strings.Builder
	sb.Grow(4096)

	sb.WriteString("# Signet — Seedless Passkey Smart Accounts on Gno.land\n\n")
	sb.WriteString("> **Sign with TouchID, FaceID, Windows Hello, or YubiKey — recover with DKIM Email — zero extensions, zero seed phrases.**\n\n")

	if paused {
		sb.WriteString("> **PROTOCOL PAUSED** — ")
		if successorPath != "" {
			sb.WriteString("Successor: `" + successorPath + "`\n\n")
		} else {
			sb.WriteString("Emergency pause active.\n\n")
		}
	}

	sb.WriteString("<gno-columns>\n")
	sb.WriteString("### Smart Accounts\n**" + strconv.Itoa(len(accountOrder)) + "** active `cur.Sub()` vaults\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Verified Assertions\n**" + strconv.FormatUint(totalVerifiedTxs, 10) + "** hardware P-256 txs\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### DKIM Anchors\n**" + strconv.Itoa(len(dkimOrder)) + "** live DNS selector keys\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Sponsor Pool\n**" + formatGNOT(SponsorPoolBalance()) + "** available\n\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("---\n\n")
	sb.WriteString("## Protocol Architecture (`Gno v1.8.1`)\n\n")
	sb.WriteString("- **Isolated Native Custody (`cur.Sub()`):** Every Passkey Smart Account owns a real native `g1...` address (`chain.DerivePkgSubAddr`) holding native `ugnot` directly and presenting its isolated identity across realms via `cross(cur.Sub(id))`.\n")
	sb.WriteString("- **4-Slice Joint Comb NIST P-256 (`p/p256` + `p/webauthn`):** Pure-Gno unrolled Solinas arithmetic + native `crypto/modexp` squaring/inversion cuts on-chain P-256 WebAuthn verification from `1.84B` to **`441M` gas** (14.7% of block limit), enforcing strict canonical low-S anti-malleability.\n")
	sb.WriteString("- **Trustless RSA-2048 DKIM Email Recovery (`p/rsa` + `p/dkim`):** Native `crypto/modexp` verifies real RFC 6376 `.eml` signatures in `~1.0M` RSA gas (`~35M` full email). Guardian emails are stored only as salted SHA-256 commitments, protected by a timelock and instant Passkey veto.\n\n")

	// Live Accounts Table
	sb.WriteString("## Active Passkey Smart Accounts\n\n")
	if len(accountOrder) == 0 {
		sb.WriteString("_No Passkey Smart Accounts created yet. Call `CreateAccount` or use the live web client to mint your first TouchID vault._\n\n")
	} else {
		sb.WriteString("| Account ID | Isolated `cur.Sub()` Address | Balance | Keys | Policy | Nonce |\n")
		sb.WriteString("|---|---|---|---|---|---|\n")
		limit := len(accountOrder)
		if limit > 25 {
			limit = 25
		}
		for i := 0; i < limit; i++ {
			acct := accounts[accountOrder[i]]
			bal := AccountBalance(acct.ID)
			sb.WriteString("| [" + acct.ID + "](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet:account/" + acct.ID + ") ")
			sb.WriteString("| `" + acct.Address.String() + "` ")
			sb.WriteString("| " + formatGNOT(bal) + " ")
			sb.WriteString("| " + strconv.Itoa(countActiveKeys(acct)) + " ")
			sb.WriteString("| " + strconv.Itoa(acct.Policy.Threshold) + "-of-" + strconv.Itoa(countActiveKeys(acct)) + " ")
			sb.WriteString("| " + strconv.FormatUint(acct.Nonce, 10) + " |\n")
		}
		sb.WriteString("\n")
	}

	// Registered Composable ActionTargets
	sb.WriteString("## Registered Cross-Realm Targets (`ActionTarget`)\n\n")
	if len(targetOrder) == 0 {
		sb.WriteString("_No external realms registered yet._\n\n")
	} else {
		sb.WriteString("| Target | Realm Path | Description |\n")
		sb.WriteString("|---|---|---|\n")
		for _, name := range targetOrder {
			t := targets[name]
			sb.WriteString("| `" + t.Name + "` | `" + t.PkgPath + "` | " + t.Description + " |\n")
		}
		sb.WriteString("\n")
	}

	// Measured Gas Benchmarks
	sb.WriteString("## Measured GnoVM `v1.8.1` Gas Benchmarks\n\n")
	sb.WriteString("| Operation | Measured Gas | % of 3.0B Limit | Mainnet Fee (`1ugnot/1k`) |\n")
	sb.WriteString("|---|---:|---:|---:|\n")
	sb.WriteString("| P-256 WebAuthn Verify (4-Slice Joint Comb) | `441M` | 14.7% | `0.44 GNOT` |\n")
	sb.WriteString("| P-256 Stateless Verify (Joint wNAF) | `778M` | 25.9% | `0.78 GNOT` |\n")
	sb.WriteString("| RSA-2048 PKCS#1 v1.5 (`crypto/modexp`) | `1.02M` | 0.03% | `0.001 GNOT` |\n")
	sb.WriteString("| Full RFC 6376 DKIM `.eml` Verify | `~35M` | 1.2% | `0.035 GNOT` |\n")
	sb.WriteString("| `cur.Sub()` Custody + Cross-Realm Call | `1.47M` | 0.05% | `0.0015 GNOT` |\n\n")

	// Developer SDK Snippets
	sb.WriteString("<gno-details>\n<summary>Developer Integration Snippets (Import Signet Libraries in 3 Lines)</summary>\n\n")
	sb.WriteString("```go\n")
	sb.WriteString("// 1. Verify any W3C WebAuthn Passkey signature in your realm:\n")
	sb.WriteString(`import "gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/webauthn"` + "\n")
	sb.WriteString("res, err := webauthn.VerifyAssertion(pubX, pubY, rpIDHash, origin, challenge, true, authData, clientDataJSON, sig)\n\n")
	sb.WriteString("// 2. Verify any RSA-2048 DKIM email on-chain via crypto/modexp:\n")
	sb.WriteString(`import "gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/dkim"` + "\n")
	sb.WriteString("email, err := dkim.VerifyEmail(rawEML, \"proton.me\", \"protonmail\", pubKey)\n\n")
	sb.WriteString("// 3. Accept 1-tap TouchID calls from Signet accounts in your realm:\n")
	sb.WriteString("func (b *MyBoard) OnSignetAction(cur realm, action, payload string) string {\n")
	sb.WriteString("    passkeyUserAddr := cur.Previous().Address() // isolated cur.Sub() g1... identity\n")
	sb.WriteString("    ...\n")
	sb.WriteString("}\n")
	sb.WriteString("```\n")
	sb.WriteString("</gno-details>\n\n")

	sb.WriteString("[Inspect Auditable DKIM Selector Key Registry ->](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet:dkim)\n")
	return sb.String()
}

func renderAccount(id string) string {
	acct, ok := accounts[id]
	if !ok {
		return "# Account Not Found\n\nNo Signet Smart Account with ID `" + id + "`.\n\n[Back to Signet](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet)"
	}

	bal := AccountBalance(acct.ID)
	var sb strings.Builder
	sb.Grow(3072)

	sb.WriteString("# Signet Vault: `" + acct.ID + "`\n\n")
	sb.WriteString("![Signet Hardware Key-Ring Telemetry](" + RenderKeyRingSVGDataURI(acct, bal) + ")\n\n")

	sb.WriteString("<gno-columns>\n")
	sb.WriteString("### Isolated `cur.Sub()` Address\n`" + acct.Address.String() + "`\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Native Balance\n**" + formatGNOT(bal) + "** (`" + strconv.FormatInt(bal, 10) + " ugnot`)\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Nonce / Verified Txs\nNonce `" + strconv.FormatUint(acct.Nonce, 10) + "` / `" + strconv.FormatUint(acct.TxCount, 10) + "` txs\n\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("## Hardware Passkey Key Ring\n\n")
	sb.WriteString("| Key ID | Label | Status | P-256 PubKey X (prefix) | Origin | SignCount |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	for _, k := range acct.Keys {
		status := "Active"
		if k.Revoked {
			status = "Revoked"
		}
		sb.WriteString("| `" + k.KeyID + "` | " + k.Label + " | " + status + " | `" + hex.EncodeToString(k.PubX[:8]) + "...` | `" + k.Origin + "` | " + strconv.FormatUint(uint64(k.SignCount), 10) + " |\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## Policy & Last Verified Hardware Assertion\n\n")
	sb.WriteString("- **Threshold:** `" + strconv.Itoa(acct.Policy.Threshold) + "` of `" + strconv.Itoa(countActiveKeys(acct)) + "` Passkeys\n")
	sb.WriteString("- **Per-Tx Single-Key Cap:** `" + strconv.FormatInt(acct.Policy.PerTxCapUgnot, 10) + " ugnot`\n")
	sb.WriteString("- **Rolling Window Cap:** `" + strconv.FormatInt(acct.WindowSpentUgnot, 10) + "` / `" + strconv.FormatInt(acct.Policy.WindowCapUgnot, 10) + " ugnot` (`" + strconv.FormatInt(acct.Policy.WindowBlocks, 10) + "` blocks)\n")
	sb.WriteString("- **Hardware Biometric UV Required:** `" + strconv.FormatBool(acct.Policy.RequireUV) + "`\n")
	if acct.TxCount > 0 {
		lt := acct.LastTelemetry
		sb.WriteString("- **Last Verified Assertion:** action=`" + lt.Action + "` key=`" + lt.KeyID + "` UP=`" + strconv.FormatBool(lt.UP) + "` UV=`" + strconv.FormatBool(lt.UV) + "` signCount=`" + strconv.FormatUint(uint64(lt.SignCount), 10) + "` block=`" + strconv.FormatInt(lt.Height, 10) + "`\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## DKIM Email Recovery Status\n\n")
	var zeroHash [32]byte
	if acct.Recovery.GuardianHash == zeroHash {
		sb.WriteString("_No DKIM email guardian configured._\n\n")
	} else {
		sb.WriteString("- **Guardian Commitment (salted SHA-256):** `" + hex.EncodeToString(acct.Recovery.GuardianHash[:12]) + "...`\n")
		sb.WriteString("- **Timelock:** `" + strconv.FormatInt(acct.Recovery.TimelockBlocks, 10) + "` blocks\n")
		if acct.Recovery.Pending {
			rem := acct.Recovery.UnlockHeight - runtime.ChainHeight()
			if rem < 0 {
				rem = 0
			}
			sb.WriteString("- **RECOVERY PENDING:** verified via `" + acct.Recovery.InitiatedByDomain + "/" + acct.Recovery.InitiatedBySelector + "`, unlocks at block `" + strconv.FormatInt(acct.Recovery.UnlockHeight, 10) + "` (`" + strconv.FormatInt(rem, 10) + "` blocks remaining). Any active Passkey can call `CancelRecovery` to veto immediately.\n")
		} else {
			sb.WriteString("- **Status:** Armed (no pending recovery)\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("[<- Back to Signet Overview](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet)\n")
	return sb.String()
}

func renderDKIMRegistry() string {
	var sb strings.Builder
	sb.Grow(2048)

	sb.WriteString("# Signet — Auditable DKIM Selector Key Registry\n\n")
	sb.WriteString("> Each DKIM anchor below holds a DNS-sourced RSA-2048 or Ed25519 public key used on-chain by `p/dkim` & `p/rsa` (`crypto/modexp`) to verify recovery emails without centralized oracles.\n\n")
	sb.WriteString("| Domain | Selector | Algorithm | Key Bits | Status | Provenance Note |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	for _, k := range dkimOrder {
		a := dkimAnchors[k]
		bits := len(a.Modulus) * 8
		if a.Algorithm == "ed25519-sha256" {
			bits = 256
		}
		st := "Active"
		if !a.Active {
			st = "Inactive"
		}
		sb.WriteString("| `" + a.Domain + "` | `" + a.Selector + "` | `" + a.Algorithm + "` | " + strconv.Itoa(bits) + " | " + st + " | " + a.DNSNote + " |\n")
	}
	sb.WriteString("\n[<- Back to Signet Overview](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet)\n")
	return sb.String()
}

// GetAccountJSON returns a compact JSON snapshot of a Smart Account for direct ABCI vm/qeval reads
// by the Signet web frontend and gasless relayer (chain is the single source of truth).
func GetAccountJSON(accountID string) string {
	acct, ok := accounts[accountID]
	if !ok {
		return `{"exists":false}`
	}
	bal := AccountBalance(acct.ID)
	var zeroHash [32]byte
	hasGuardian := acct.Recovery.GuardianHash != zeroHash

	var sb strings.Builder
	sb.Grow(1024)
	sb.WriteString(`{"exists":true,"id":"` + jsonEsc(acct.ID) + `"`)
	sb.WriteString(`,"address":"` + acct.Address.String() + `"`)
	sb.WriteString(`,"balanceUgnot":` + strconv.FormatInt(bal, 10))
	sb.WriteString(`,"nonce":` + strconv.FormatUint(acct.Nonce, 10))
	sb.WriteString(`,"txCount":` + strconv.FormatUint(acct.TxCount, 10))
	sb.WriteString(`,"createdHeight":` + strconv.FormatInt(acct.CreatedHeight, 10))
	sb.WriteString(`,"grantClaimed":` + strconv.FormatBool(acct.GrantClaimed))
	sb.WriteString(`,"policy":{"threshold":` + strconv.Itoa(acct.Policy.Threshold))
	sb.WriteString(`,"perTxCapUgnot":` + strconv.FormatInt(acct.Policy.PerTxCapUgnot, 10))
	sb.WriteString(`,"windowBlocks":` + strconv.FormatInt(acct.Policy.WindowBlocks, 10))
	sb.WriteString(`,"windowCapUgnot":` + strconv.FormatInt(acct.Policy.WindowCapUgnot, 10))
	sb.WriteString(`,"windowSpentUgnot":` + strconv.FormatInt(acct.WindowSpentUgnot, 10))
	sb.WriteString(`,"requireUV":` + strconv.FormatBool(acct.Policy.RequireUV) + `}`)
	sb.WriteString(`,"recovery":{"configured":` + strconv.FormatBool(hasGuardian))
	sb.WriteString(`,"guardianSalt":"` + jsonEsc(acct.Recovery.GuardianSalt) + `"`)
	sb.WriteString(`,"timelockBlocks":` + strconv.FormatInt(acct.Recovery.TimelockBlocks, 10))
	sb.WriteString(`,"pending":` + strconv.FormatBool(acct.Recovery.Pending))
	sb.WriteString(`,"unlockHeight":` + strconv.FormatInt(acct.Recovery.UnlockHeight, 10))
	sb.WriteString(`,"domain":"` + jsonEsc(acct.Recovery.InitiatedByDomain) + `"`)
	sb.WriteString(`,"selector":"` + jsonEsc(acct.Recovery.InitiatedBySelector) + `"}`)
	sb.WriteString(`,"keys":[`)
	for i, k := range acct.Keys {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"keyId":"` + jsonEsc(k.KeyID) + `"`)
		sb.WriteString(`,"credIdHex":"` + jsonEsc(k.CredIDHex) + `"`)
		sb.WriteString(`,"pubXHex":"` + hex.EncodeToString(k.PubX) + `"`)
		sb.WriteString(`,"pubYHex":"` + hex.EncodeToString(k.PubY) + `"`)
		sb.WriteString(`,"origin":"` + jsonEsc(k.Origin) + `"`)
		sb.WriteString(`,"label":"` + jsonEsc(k.Label) + `"`)
		sb.WriteString(`,"signCount":` + strconv.FormatUint(uint64(k.SignCount), 10))
		sb.WriteString(`,"revoked":` + strconv.FormatBool(k.Revoked) + `}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetProtocolStatsJSON returns live protocol metrics for the web client.
func GetProtocolStatsJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"version":"` + ProtocolVersion + `"`)
	sb.WriteString(`,"paused":` + strconv.FormatBool(paused))
	sb.WriteString(`,"accounts":` + strconv.Itoa(len(accountOrder)))
	sb.WriteString(`,"verifiedTxs":` + strconv.FormatUint(totalVerifiedTxs, 10))
	sb.WriteString(`,"dkimAnchors":` + strconv.Itoa(len(dkimOrder)))
	sb.WriteString(`,"dkimRecoveries":` + strconv.FormatUint(totalDKIMRecoveries, 10))
	sb.WriteString(`,"dkimVetos":` + strconv.FormatUint(totalDKIMVetos, 10))
	sb.WriteString(`,"sponsorPoolUgnot":` + strconv.FormatInt(SponsorPoolBalance(), 10))
	sb.WriteString(`,"sponsorGrantUgnot":` + strconv.FormatInt(sponsorGrantUgnot, 10))
	sb.WriteString(`,"chainHeight":` + strconv.FormatInt(runtime.ChainHeight(), 10) + `}`)
	return sb.String()
}

func jsonEsc(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", `\r`)
	return s
}
