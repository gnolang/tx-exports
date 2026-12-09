package vault

import (
	"strconv"
	"strings"
)

const MaxPageSize = 50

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

func escMD(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '`' || c == '\n' || c == '\r' || c == '<' || c == '>' || c == '[' || c == ']' {
			continue
		}
		b.WriteByte(c)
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
	b.WriteString(`,"hasPendingRecovery":` + strconv.FormatBool(a.PendingRecovery != nil))
	if a.PendingRecovery != nil {
		b.WriteString(`,"recoveryExecutableHeight":` + strconv.FormatInt(a.PendingRecovery.ExecutableHeight, 10))
	}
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

// ListAccountsPaginatedJSON returns up to MaxPageSize (50) accounts in reverse-registration order.
func ListAccountsPaginatedJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	total := len(accountOrder)
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	for i := total - 1 - offset; i >= 0 && written < limit; i-- {
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(accountJSON(accounts[accountOrder[i]]))
		written++
	}
	b.WriteByte(']')
	return b.String()
}

// ListAccountsJSON returns the latest 50 accounts (bounded for query gas safety).
func ListAccountsJSON() string {
	return ListAccountsPaginatedJSON(0, MaxPageSize)
}

func Render(path string) string {
	path = strings.TrimSpace(path)
	if path != "" {
		a, ok := accounts[strings.ToLower(path)]
		if !ok {
			return "# Lockr Account Not Found\n"
		}
		var b strings.Builder
		b.WriteString("# Lockr Smart Account: `" + escMD(a.ID) + "`\n\n")
		b.WriteString("- **Curve / Alg:** `" + algLabel(a.Alg) + "`\n")
		b.WriteString("- **Balance:** **" + formatGNOT(a.BalanceUgnot) + "**\n")
		b.WriteString("- **Nonce:** `" + strconv.FormatUint(a.Nonce, 10) + "` | **SignCount:** `" + strconv.FormatUint(uint64(a.LastSignCount), 10) + "`\n")
		b.WriteString("- **RP ID / Origin:** `" + escMD(a.RPID) + "` / `" + escMD(a.Origin) + "`\n")
		b.WriteString("- **Session Keys:** `" + strconv.Itoa(len(a.SessionOrder)) + "` | **Guardians:** `" + strconv.Itoa(len(a.Guardians)) + "`\n\n")
		b.WriteString("## Verified Activity Log\n\n")
		for i := len(a.Audit) - 1; i >= 0; i-- {
			e := a.Audit[i]
			b.WriteString("- **Block #" + strconv.FormatInt(e.Height, 10) + "** `" + escMD(e.Action) + "` (" + escMD(e.Signer) + "): " + escMD(e.Detail) + "\n")
		}
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# Lockr v4: Native Passkey Smart Accounts on Gno.land\n\n")
	b.WriteString("Pure-Gno **NIST P-256 (`secp256r1`)** & **Ed25519** W3C WebAuthn / FIDO2 Smart Accounts, Atomic Batch Transfers, Scoped Revocable Session Keys, and Timelocked 2-of-N Guardian Recovery.\n\n")
	b.WriteString("| Passkey Accounts | Verified Transfers | Total Volume |\n")
	b.WriteString("| :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(len(accountOrder)) + " | " + strconv.FormatUint(totalTxCount, 10) + " | " + formatGNOT(totalVolUgnot) + " |\n\n")

	b.WriteString("## Registered Smart Accounts (Latest 50)\n\n")
	if len(accountOrder) == 0 {
		b.WriteString("_No Passkey accounts registered yet._\n")
		return b.String()
	}
	shown := 0
	for i := len(accountOrder) - 1; i >= 0 && shown < MaxPageSize; i-- {
		a := accounts[accountOrder[i]]
		b.WriteString("- **[`" + escMD(a.ID) + "`](:" + escMD(a.ID) + ")** Â· `" + algLabel(a.Alg) + "` Â· Balance: **" + formatGNOT(a.BalanceUgnot) + "** Â· Nonce: `" + strconv.FormatUint(a.Nonce, 10) + "`\n")
		shown++
	}
	return b.String()
}
