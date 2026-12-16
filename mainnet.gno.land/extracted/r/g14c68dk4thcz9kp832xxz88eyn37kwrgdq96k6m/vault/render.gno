package vault

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

// ---------------------------------------------------------------- JSON

// StatsJSON returns the public counters.
func StatsJSON() string {
	return "{" + jint("vaults", int64(stats.Vaults)) + "," + jint("held", stats.Held) + "," +
		jint("recoveries", int64(stats.Recoveries)) + "," + jint("completed", int64(stats.Completed)) + "," +
		jint("cancelled", int64(stats.Cancelled)) + "}"
}

// VaultJSON returns one vault, or "null".
func VaultJSON(id uint64) string {
	v := getVault(id)
	if v == nil {
		return "null"
	}
	return vaultJSON(v)
}

// VaultsByOwnerJSON returns the vaults an address owns, newest first.
func VaultsByOwnerJSON(owner address) string {
	var items []string
	prefix := owner.String() + "/"
	byOwner.ReverseIterate(prefix, prefix+"~", func(k string, _ any) bool {
		id, _ := strconv.ParseUint(k[len(prefix):], 10, 64)
		if v := getVault(id); v != nil {
			items = append(items, vaultJSON(v))
		}
		return len(items) >= 100
	})
	return "[" + strings.Join(items, ",") + "]"
}

func vaultJSON(v *Vault) string {
	rec := "null"
	if r := v.Recovery; r != nil {
		rec = "{" + jstr("newOwner", r.NewOwner.String()) + "," + jstr("domain", r.Domain) + "," +
			jint("startedAt", r.StartedAt) + "," + jint("readyAt", r.ReadyAt) + "}"
	}
	return "{" + jint("id", int64(v.ID)) + "," + jstr("owner", v.Owner.String()) + "," +
		jstr("commitment", v.Commitment) + "," + jint("balance", v.Balance) + "," +
		jint("delay", v.Delay) + "," + jint("createdAt", v.CreatedAt) + "," +
		jint("recovered", int64(v.Recovered)) + `,"recovery":` + rec + "}"
}

func jstr(k, v string) string { return strconv.Quote(k) + ":" + strconv.Quote(v) }
func jint(k string, v int64) string {
	return strconv.Quote(k) + ":" + strconv.FormatInt(v, 10)
}

// ---------------------------------------------------------------- gnoweb

// Render shows the vault overview at "" and one vault at "<id>".
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil {
		return "# Not found\n\n[Back](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/vault)\n"
	}
	return renderVault(id)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Cachet Vault\n\n")
	b.WriteString("**GNOT you can recover with your email.** Deposit, register a salted hash of your email address, and pick a ")
	b.WriteString("recovery delay. Lose your wallet? Send one email from the recovery address with the subject `cachet:<new wallet>` and the vault moves to the new wallet when ")
	b.WriteString("the delay ends, unless the current owner cancels. DKIM signatures are checked on chain against ")
	b.WriteString("[Cachet's key registry](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet:keys).\n\n")
	b.WriteString("| Vaults | Held | Recoveries started | Completed | Cancelled |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(stats.Vaults) + " | " + gnot(stats.Held) + " | " + strconv.Itoa(stats.Recoveries) +
		" | " + strconv.Itoa(stats.Completed) + " | " + strconv.Itoa(stats.Cancelled) + " |\n\n")
	b.WriteString("## How it stays safe\n\n")
	b.WriteString("- Only `sha256(\"cachet-vault:v1:\" + email + \":\" + salt)` is stored. The salt is in your recovery kit.\n")
	b.WriteString("- The proving email must be signed by your provider, sent in the last 7 days, and name the new wallet in its signed Subject.\n")
	b.WriteString("- During the delay the owner can cancel, withdraw or change the email, so a hacked inbox alone gets nothing.\n\n")
	b.WriteString("## Recent vaults\n\n")
	n := 0
	vaults.ReverseIterate("", "", func(_ string, x any) bool {
		v := x.(*Vault)
		status := "held"
		if v.Recovery != nil {
			status = "recovery pending"
		}
		b.WriteString("- [Vault #" + u64(v.ID) + "](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/vault:" + u64(v.ID) + "): " +
			gnot(v.Balance) + ", " + status + "\n")
		n++
		return n >= 20
	})
	if n == 0 {
		b.WriteString("No vaults yet.\n")
	}
	b.WriteString("\n[Open the app](" + cachet.WebApp + "/vault)\n")
	return b.String()
}

func renderVault(id uint64) string {
	v := getVault(id)
	if v == nil {
		return "# Vault #" + u64(id) + "\n\nNo such vault.\n"
	}
	var b strings.Builder
	b.WriteString("# Vault #" + u64(id) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Owner | `" + v.Owner.String() + "` |\n")
	b.WriteString("| Balance | " + gnot(v.Balance) + " |\n")
	b.WriteString("| Recovery delay | " + strconv.FormatInt(v.Delay/day, 10) + " days |\n")
	b.WriteString("| Created | " + date(v.CreatedAt) + " |\n")
	b.WriteString("| Email commitment | `" + v.Commitment[:16] + "…` |\n")
	b.WriteString("| Completed recoveries | " + strconv.Itoa(v.Recovered) + " |\n\n")
	if r := v.Recovery; r != nil {
		b.WriteString("## Recovery pending\n\n")
		b.WriteString("An email from **@" + r.Domain + "** started moving this vault to `" + r.NewOwner.String() + "` on " +
			date(r.StartedAt) + ".\n\n")
		if now() < r.ReadyAt {
			b.WriteString("It can be finished after **" + date(r.ReadyAt) + "**. Until then the owner can " +
				"[cancel it](" + txlink.Call("CancelRecovery", "id", u64(id)) + ").\n")
		} else {
			b.WriteString("The countdown has ended: anyone can [finish it](" + txlink.Call("FinishRecovery", "id", u64(id)) + ").\n")
		}
	} else {
		b.WriteString("No recovery is pending.\n")
	}
	return b.String()
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func date(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC") }
