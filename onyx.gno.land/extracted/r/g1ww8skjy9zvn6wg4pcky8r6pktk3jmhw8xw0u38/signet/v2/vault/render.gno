package vault

import (
	"strconv"
	"strings"
)

func escJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c >= 0x20 {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func algLabel(alg int) string {
	if alg == -7 {
		return "ES256 (NIST P-256)"
	}
	if alg == -8 {
		return "EdDSA (Ed25519)"
	}
	return "Unknown"
}

func formatGNOT(ugnot int64) string {
	if ugnot <= 0 {
		return "0 GNOT"
	}
	w := ugnot / 1000000
	f := ugnot % 1000000
	if f == 0 {
		return strconv.FormatInt(w, 10) + " GNOT"
	}
	fs := strconv.FormatInt(f, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(w, 10) + "." + fs + " GNOT"
}

func GetStatsJSON() string {
	return `{"accounts":` + strconv.Itoa(len(accountOrder)) +
		`,"transactions":` + strconv.FormatUint(totalTxCount, 10) +
		`,"totalVolumeUgnot":` + strconv.FormatInt(totalVolUgnot, 10) + `}`
}

func accountJSON(a *Account) string {
	var b strings.Builder
	b.WriteString(`{"id":"` + escJSON(a.ID) + `"`)
	b.WriteString(`,"rpId":"` + escJSON(a.RPID) + `"`)
	b.WriteString(`,"origin":"` + escJSON(a.Origin) + `"`)
	b.WriteString(`,"alg":` + strconv.Itoa(a.Alg))
	b.WriteString(`,"algName":"` + algLabel(a.Alg) + `"`)
	b.WriteString(`,"pubKeyHex":"` + a.PubKeyHex + `"`)
	b.WriteString(`,"requireUV":` + strconv.FormatBool(a.RequireUV))
	b.WriteString(`,"nonce":` + strconv.FormatUint(a.Nonce, 10))
	b.WriteString(`,"lastSignCount":` + strconv.FormatUint(uint64(a.LastSignCount), 10))
	b.WriteString(`,"balanceUgnot":` + strconv.FormatInt(a.BalanceUgnot, 10))
	b.WriteString(`,"txCount":` + strconv.FormatUint(a.TxCount, 10))
	b.WriteString(`,"guardianCount":` + strconv.Itoa(len(a.Guardians)))
	b.WriteString(`,"sessionCount":` + strconv.Itoa(len(a.SessionOrder)))
	b.WriteString(`,"domainPrefix":"` + escJSON(domainPrefix()) + `"`)
	b.WriteString(`,"audit":[`)
	for i := len(a.Audit) - 1; i >= 0; i-- {
		if i < len(a.Audit)-1 {
			b.WriteByte(',')
		}
		e := a.Audit[i]
		b.WriteString(`{"action":"` + escJSON(e.Action) +
			`","detail":"` + escJSON(e.Detail) +
			`","height":` + strconv.FormatInt(e.Height, 10) +
			`,"signer":"` + escJSON(e.Signer) + `"}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func GetAccountJSON(accountID string) string {
	a, ok := accounts[strings.ToLower(strings.TrimSpace(accountID))]
	if !ok {
		return "null"
	}
	return accountJSON(a)
}

func ListAccountsJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	for i := len(accountOrder) - 1; i >= 0; i-- {
		if i < len(accountOrder)-1 {
			b.WriteByte(',')
		}
		b.WriteString(accountJSON(accounts[accountOrder[i]]))
	}
	b.WriteByte(']')
	return b.String()
}

func Render(path string) string {
	path = strings.TrimSpace(path)
	if path != "" {
		a, ok := accounts[strings.ToLower(path)]
		if !ok {
			return "# Signet Account Not Found\n"
		}
		var b strings.Builder
		b.WriteString("# Signet Smart Account: `" + a.ID + "`\n\n")
		b.WriteString("- **Curve / Alg:** `" + algLabel(a.Alg) + "`\n")
		b.WriteString("- **Balance:** **" + formatGNOT(a.BalanceUgnot) + "**\n")
		b.WriteString("- **Nonce:** `" + strconv.FormatUint(a.Nonce, 10) + "` | **SignCount:** `" + strconv.FormatUint(uint64(a.LastSignCount), 10) + "`\n")
		b.WriteString("- **RP ID / Origin:** `" + a.RPID + "` / `" + a.Origin + "`\n")
		b.WriteString("- **Session Keys:** `" + strconv.Itoa(len(a.SessionOrder)) + "` | **Guardians:** `" + strconv.Itoa(len(a.Guardians)) + "`\n\n")
		b.WriteString("## Verified Activity Log\n\n")
		for i := len(a.Audit) - 1; i >= 0; i-- {
			e := a.Audit[i]
			b.WriteString("- **Block #" + strconv.FormatInt(e.Height, 10) + "** `" + e.Action + "` (" + e.Signer + "): " + e.Detail + "\n")
		}
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# Signet: Native Passkey Smart Accounts on Gno.land\n\n")
	b.WriteString("Pure-Gno **NIST P-256 (`secp256r1`)** & **Ed25519** W3C WebAuthn / FIDO2 Smart Accounts, Scoped Session Keys, and 2-of-N Guardian Recovery.\n\n")
	b.WriteString("| Passkey Accounts | Verified Transfers | Total Volume |\n")
	b.WriteString("| :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(len(accountOrder)) + " | " + strconv.FormatUint(totalTxCount, 10) + " | " + formatGNOT(totalVolUgnot) + " |\n\n")

	b.WriteString("## Registered Smart Accounts\n\n")
	if len(accountOrder) == 0 {
		b.WriteString("_No Passkey accounts registered yet._\n")
		return b.String()
	}
	for i := len(accountOrder) - 1; i >= 0; i-- {
		a := accounts[accountOrder[i]]
		b.WriteString("- **[`" + a.ID + "`](:" + a.ID + ")** · `" + algLabel(a.Alg) + "` · Balance: **" + formatGNOT(a.BalanceUgnot) + "** · Nonce: `" + strconv.FormatUint(a.Nonce, 10) + "`\n")
	}
	return b.String()
}
