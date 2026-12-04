// Package stampbook is a non-custodial loyalty-stamp realm for small
// merchants and food stalls: buy N, get a reward voucher. The realm holds
// no funds and issues no token; it is only the tamper-evident record of
// stamp codes, customer progress, and vouchers.
//
// Stamp codes are one-time secrets. The merchant registers only
// sha256("stampbook:<programID>:<secret>") hashes on-chain and hands the
// secret to the customer (e.g. printed on a receipt or shown as a QR code).
// The customer claims the stamp by presenting the secret; the realm marks
// that code used exactly once.
package stampbook

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

const (
	maxNameLen    = 64
	maxRewardLen  = 128
	maxSecretLen  = 128
	minThreshold  = 2
	maxThreshold  = 50
	maxBatchCodes = 50
	maxDays       = 3650
	secondsPerDay = 86400
)

type program struct {
	id          int64
	merchant    address
	name        string
	rewardDesc  string
	threshold   int64
	dailyCap    int64
	voucherDays int64
	createdAt   int64
	expiresAt   int64
	paused      bool
	codesTotal  int64
	codesUsed   int64
	vouchers    int64
}

type stampCode struct {
	programID int64
	expiresAt int64
	used      bool
	usedBy    address
	usedAt    int64
}

type voucher struct {
	id         int64
	programID  int64
	owner      address
	issuedAt   int64
	expiresAt  int64
	redeemed   bool
	redeemedAt int64
}

var (
	programs            = map[int64]*program{}
	codes               = map[string]*stampCode{} // "<programID>|<hashHex>"
	progress            = map[string]int64{}      // "<programID>|<customer>"
	dailyClaims         = map[string]int64{}      // "<programID>|<customer>|<utcDay>"
	vouchers            = map[int64]*voucher{}
	nextProgram   int64 = 1
	nextVoucher   int64 = 1
	totalStamps   int64
	totalVouchers int64
	totalRedeemed int64
)

func nowUnix() int64 { return time.Now().Unix() }

// caller returns the immediate caller's address. No IsUserCall guard is
// needed here: the realm accepts no coins, so there is no origin-send
// envelope to protect; merchant actions are address-checked and stamp
// claims are authorized by possession of the one-time secret.
func caller(cur realm) address {
	return cur.Previous().Address()
}

func getProgram(id int64) *program {
	p, ok := programs[id]
	if !ok {
		panic("stampbook: program not found")
	}
	return p
}

func requireMerchant(cur realm, p *program) address {
	who := caller(cur)
	if who != p.merchant {
		panic("stampbook: merchant only")
	}
	return who
}

func requireLive(p *program) {
	if p.paused {
		panic("stampbook: program paused")
	}
	if nowUnix() >= p.expiresAt {
		panic("stampbook: program expired")
	}
}

func checkText(field, s string, maxLen int) {
	if len(strings.TrimSpace(s)) == 0 {
		panic("stampbook: " + field + " required")
	}
	if len(s) > maxLen {
		panic("stampbook: " + field + " too long")
	}
}

func checkDays(field string, days int64) {
	if days < 1 || days > maxDays {
		panic("stampbook: " + field + " out of range")
	}
}

// HashSecret returns the on-chain hash for a stamp secret. Merchants use
// scripts/generate_codes.py, which implements exactly this formula.
func HashSecret(programID int64, secret string) string {
	sum := sha256.Sum256([]byte("stampbook:" + strconv.FormatInt(programID, 10) + ":" + secret))
	return hex.EncodeToString(sum[:])
}

func validHashHex(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// CreateProgram opens a loyalty program; the caller is the merchant.
func CreateProgram(cur realm, name, rewardDesc string, threshold, dailyCap, programDays, voucherDays int64) int64 {
	merchant := caller(cur)
	checkText("name", name, maxNameLen)
	checkText("rewardDesc", rewardDesc, maxRewardLen)
	if threshold < minThreshold || threshold > maxThreshold {
		panic("stampbook: threshold out of range")
	}
	if dailyCap < 1 || dailyCap > threshold {
		panic("stampbook: dailyCap out of range")
	}
	checkDays("programDays", programDays)
	checkDays("voucherDays", voucherDays)
	now := nowUnix()
	id := nextProgram
	nextProgram++
	programs[id] = &program{
		id: id, merchant: merchant, name: name, rewardDesc: rewardDesc,
		threshold: threshold, dailyCap: dailyCap, voucherDays: voucherDays,
		createdAt: now, expiresAt: now + programDays*secondsPerDay,
	}
	chain.Emit("ProgramCreated", "programID", strconv.FormatInt(id, 10), "merchant", merchant.String())
	return id
}

// PauseProgram stops new code registration and stamp claims. Merchant only.
func PauseProgram(cur realm, programID int64) {
	p := getProgram(programID)
	requireMerchant(cur, p)
	p.paused = true
	chain.Emit("ProgramPaused", "programID", strconv.FormatInt(programID, 10))
}

// ResumeProgram reopens a paused program. Merchant only.
func ResumeProgram(cur realm, programID int64) {
	p := getProgram(programID)
	requireMerchant(cur, p)
	if nowUnix() >= p.expiresAt {
		panic("stampbook: program expired")
	}
	p.paused = false
	chain.Emit("ProgramResumed", "programID", strconv.FormatInt(programID, 10))
}

// RegisterCodes registers a comma-separated batch of stamp-code hashes.
// Merchant only. The whole batch is rejected if any hash is malformed,
// duplicated within the batch, or already registered.
func RegisterCodes(cur realm, programID int64, hashesCSV string, codeDays int64) int64 {
	p := getProgram(programID)
	requireMerchant(cur, p)
	requireLive(p)
	checkDays("codeDays", codeDays)
	parts := strings.Split(hashesCSV, ",")
	if len(parts) == 0 || len(parts) > maxBatchCodes {
		panic("stampbook: batch size out of range")
	}
	seen := map[string]bool{}
	for _, h := range parts {
		h = strings.TrimSpace(h)
		if !validHashHex(h) {
			panic("stampbook: malformed code hash")
		}
		if seen[h] {
			panic("stampbook: duplicate hash in batch")
		}
		seen[h] = true
		if _, exists := codes[codeKey(programID, h)]; exists {
			panic("stampbook: code hash already registered")
		}
	}
	expiresAt := nowUnix() + codeDays*secondsPerDay
	for h := range seen {
		codes[codeKey(programID, h)] = &stampCode{programID: programID, expiresAt: expiresAt}
	}
	p.codesTotal += int64(len(seen))
	chain.Emit("CodesRegistered", "programID", strconv.FormatInt(programID, 10), "count", strconv.Itoa(len(seen)))
	return int64(len(seen))
}

func codeKey(programID int64, hash string) string {
	return strconv.FormatInt(programID, 10) + "|" + hash
}

func progressKey(programID int64, customer address) string {
	return strconv.FormatInt(programID, 10) + "|" + customer.String()
}

// ClaimStamp redeems one stamp secret for the caller. Returns the caller's
// new progress and the issued voucher ID (0 if no voucher was issued).
func ClaimStamp(cur realm, programID int64, secret string) (int64, int64) {
	customer := caller(cur)
	p := getProgram(programID)
	requireLive(p)
	if customer == p.merchant {
		panic("stampbook: merchant cannot claim own stamps")
	}
	if len(secret) == 0 || len(secret) > maxSecretLen {
		panic("stampbook: invalid secret")
	}
	code, ok := codes[codeKey(programID, HashSecret(programID, secret))]
	if !ok {
		panic("stampbook: unknown stamp code")
	}
	if code.used {
		panic("stampbook: stamp code already used")
	}
	now := nowUnix()
	if now >= code.expiresAt {
		panic("stampbook: stamp code expired")
	}
	dayKey := progressKey(programID, customer) + "|" + strconv.FormatInt(now/secondsPerDay, 10)
	if dailyClaims[dayKey] >= p.dailyCap {
		panic("stampbook: daily stamp cap reached")
	}
	// All checks passed; consume the code exactly once.
	code.used = true
	code.usedBy = customer
	code.usedAt = now
	dailyClaims[dayKey]++
	p.codesUsed++
	totalStamps++
	key := progressKey(programID, customer)
	progress[key]++
	var voucherID int64
	if progress[key] >= p.threshold {
		progress[key] -= p.threshold
		voucherID = nextVoucher
		nextVoucher++
		vouchers[voucherID] = &voucher{
			id: voucherID, programID: programID, owner: customer,
			issuedAt: now, expiresAt: now + p.voucherDays*secondsPerDay,
		}
		p.vouchers++
		totalVouchers++
		chain.Emit("VoucherIssued", "voucherID", strconv.FormatInt(voucherID, 10), "programID", strconv.FormatInt(programID, 10), "owner", customer.String())
	}
	chain.Emit("StampClaimed", "programID", strconv.FormatInt(programID, 10), "customer", customer.String())
	return progress[key], voucherID
}

// RedeemVoucher marks a voucher redeemed. Program merchant only, once.
func RedeemVoucher(cur realm, voucherID int64) {
	v, ok := vouchers[voucherID]
	if !ok {
		panic("stampbook: voucher not found")
	}
	p := getProgram(v.programID)
	requireMerchant(cur, p)
	if v.redeemed {
		panic("stampbook: voucher already redeemed")
	}
	if nowUnix() >= v.expiresAt {
		panic("stampbook: voucher expired")
	}
	v.redeemed = true
	v.redeemedAt = nowUnix()
	totalRedeemed++
	chain.Emit("VoucherRedeemed", "voucherID", strconv.FormatInt(voucherID, 10), "programID", strconv.FormatInt(v.programID, 10))
}

// GetProgram returns a pipe-delimited program summary:
// id|merchant|name|rewardDesc|threshold|dailyCap|paused|expiresAt|codesTotal|codesUsed|vouchers
func GetProgram(programID int64) string {
	p := getProgram(programID)
	return strings.Join([]string{
		strconv.FormatInt(p.id, 10), p.merchant.String(), p.name, p.rewardDesc,
		strconv.FormatInt(p.threshold, 10), strconv.FormatInt(p.dailyCap, 10),
		strconv.FormatBool(p.paused), strconv.FormatInt(p.expiresAt, 10),
		strconv.FormatInt(p.codesTotal, 10), strconv.FormatInt(p.codesUsed, 10),
		strconv.FormatInt(p.vouchers, 10),
	}, "|")
}

// GetProgress returns the customer's current stamp count in a program.
func GetProgress(programID int64, customer address) int64 {
	getProgram(programID)
	return progress[progressKey(programID, customer)]
}

// GetVoucher returns: id|programID|owner|expiresAt|redeemed
func GetVoucher(voucherID int64) string {
	v, ok := vouchers[voucherID]
	if !ok {
		panic("stampbook: voucher not found")
	}
	return strings.Join([]string{
		strconv.FormatInt(v.id, 10), strconv.FormatInt(v.programID, 10),
		v.owner.String(), strconv.FormatInt(v.expiresAt, 10),
		strconv.FormatBool(v.redeemed),
	}, "|")
}

// Stats returns: programs|stampsClaimed|vouchersIssued|vouchersRedeemed
func Stats() string {
	return strings.Join([]string{
		strconv.FormatInt(nextProgram-1, 10), strconv.FormatInt(totalStamps, 10),
		strconv.FormatInt(totalVouchers, 10), strconv.FormatInt(totalRedeemed, 10),
	}, "|")
}

var mdEscaper = strings.NewReplacer(
	"\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_",
	"[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)",
	"#", "\\#", "|", "\\|", "<", "&lt;", ">", "&gt;",
)

func esc(s string) string { return mdEscaper.Replace(s) }

func programLine(p *program) string {
	status := "open"
	if p.paused {
		status = "paused"
	} else if nowUnix() >= p.expiresAt {
		status = "expired"
	}
	return "- **#" + strconv.FormatInt(p.id, 10) + " " + esc(p.name) + "** — collect " +
		strconv.FormatInt(p.threshold, 10) + " stamps: " + esc(p.rewardDesc) +
		" (" + status + ", " + strconv.FormatInt(p.codesUsed, 10) + "/" +
		strconv.FormatInt(p.codesTotal, 10) + " codes used)\n"
}

// Render serves public gnoweb pages: "" (index), "program/<id>",
// "customer/<address>", "voucher/<id>".
func Render(path string) string {
	if path == "" {
		out := "# Stampbook\n\nLoyalty stamp cards for small merchants, recorded on-chain. No token, no custody — just tamper-evident stamps and vouchers.\n\n## Programs\n\n"
		if nextProgram == 1 {
			return out + "_No programs yet._\n"
		}
		for id := int64(1); id < nextProgram; id++ {
			out += programLine(programs[id])
		}
		return out
	}
	parts := strings.SplitN(path, "/", 2)
	if len(parts) != 2 {
		return "# Stampbook\n\nUnknown page.\n"
	}
	switch parts[0] {
	case "program":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Stampbook\n\nUnknown program.\n"
		}
		p, ok := programs[id]
		if !ok {
			return "# Stampbook\n\nUnknown program.\n"
		}
		return "# " + esc(p.name) + "\n\n" + programLine(p) +
			"\n- Merchant: `" + p.merchant.String() + "`\n" +
			"- Daily cap per customer: " + strconv.FormatInt(p.dailyCap, 10) + "\n" +
			"- Vouchers issued: " + strconv.FormatInt(p.vouchers, 10) + "\n"
	case "customer":
		customer := address(parts[1])
		out := "# Stamp card\n\nCustomer: `" + esc(parts[1]) + "`\n\n"
		found := false
		for id := int64(1); id < nextProgram; id++ {
			if n := progress[progressKey(id, customer)]; n > 0 {
				found = true
				out += "- " + esc(programs[id].name) + ": " + strconv.FormatInt(n, 10) +
					"/" + strconv.FormatInt(programs[id].threshold, 10) + " stamps\n"
			}
		}
		if !found {
			out += "_No stamps yet._\n"
		}
		return out
	case "voucher":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Stampbook\n\nUnknown voucher.\n"
		}
		v, ok := vouchers[id]
		if !ok {
			return "# Stampbook\n\nUnknown voucher.\n"
		}
		status := "active"
		if v.redeemed {
			status = "redeemed"
		} else if nowUnix() >= v.expiresAt {
			status = "expired"
		}
		return "# Voucher #" + strconv.FormatInt(v.id, 10) + "\n\n" +
			"- Program: " + esc(programs[v.programID].name) + "\n" +
			"- Reward: " + esc(programs[v.programID].rewardDesc) + "\n" +
			"- Owner: `" + v.owner.String() + "`\n" +
			"- Status: " + status + "\n"
	}
	return "# Stampbook\n\nUnknown page.\n"
}
