package sentinelaudit_v2

import (
"chain"
"chain/banker"
"chain/runtime"
"crypto/sha256"
"encoding/hex"
"errors"
"strconv"
"strings"
)

const (
StatusCommitted    = "committed"
StatusAcknowledged = "acknowledged"
StatusResolved     = "resolved"
StatusRefunded     = "refunded"
)

type Finding struct {
ID         uint64
TargetPkg  string
Severity   string
Summary    string
CommitHex  string
Disclosure string
Reporter   address
Sponsor    address
Escrow     int64
Status     string
Height     int64
}

var (
nextID       uint64
findings     []*Finding
totalEscrow  int64
totalPaidOut int64
)

func validSeverity(sev string) bool {
switch sev {
case "critical", "high", "medium", "low", "informational":
return true
default:
return false
}
}

func hashHex(s string) string {
sum := sha256.Sum256([]byte(s))
return hex.EncodeToString(sum[:])
}

func findByID(id uint64) *Finding {
for _, f := range findings {
if f.ID == id {
return f
}
}
return nil
}

// unallocatedUgnot returns coins currently held by the realm that are not yet
// assigned to an active escrowed finding.
func unallocatedUgnot(realmAddr address) int64 {
roBank := banker.NewReadonlyBanker()
bal := roBank.GetCoins(realmAddr).AmountOf("ugnot")
unallocated := bal - totalEscrow
if unallocated < 0 {
return 0
}
return unallocated
}

func sendUgnot(cur realm, to address, amount int64) {
if amount <= 0 {
return
}
realmBank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
realmBank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func SubmitCommitment(cur realm, targetPkg, severity, commitHex, summary string) uint64 {
caller := cur.Previous().Address()
targetPkg = strings.TrimSpace(targetPkg)
severity = strings.ToLower(strings.TrimSpace(severity))
commitHex = strings.ToLower(strings.TrimSpace(commitHex))
summary = strings.TrimSpace(summary)

if targetPkg == "" {
panic(errors.New("target package path cannot be empty"))
}
if !validSeverity(severity) {
panic(errors.New("invalid severity"))
}
if len(commitHex) != 64 {
panic(errors.New("commitHex must be a 64-char sha256 hex digest"))
}
if summary == "" {
panic(errors.New("summary cannot be empty"))
}

bounty := unallocatedUgnot(cur.Address())
totalEscrow += bounty

nextID++
f := &Finding{
ID:        nextID,
TargetPkg: targetPkg,
Severity:  severity,
Summary:   summary,
CommitHex: commitHex,
Reporter:  caller,
Sponsor:   caller,
Escrow:    bounty,
Status:    StatusCommitted,
Height:    runtime.ChainHeight(),
}
if bounty > 0 {
f.Sponsor = caller
}
findings = append(findings, f)

chain.Emit(
"CommitmentSubmitted",
"id", strconv.FormatUint(f.ID, 10),
"target", targetPkg,
"severity", severity,
"reporter", caller.String(),
"escrow_ugnot", strconv.FormatInt(bounty, 10),
)
return f.ID
}

// FundFinding locks any newly sent unallocated ugnot in the realm into finding `id`.
func FundFinding(cur realm, id uint64) int64 {
f := findByID(id)
if f == nil {
panic(errors.New("finding not found"))
}
if f.Status == StatusResolved || f.Status == StatusRefunded {
panic(errors.New("cannot fund finalized finding"))
}

added := unallocatedUgnot(cur.Address())
if added <= 0 {
panic(errors.New("no unallocated ugnot sent to realm"))
}

f.Escrow += added
f.Sponsor = cur.Previous().Address()
totalEscrow += added

chain.Emit(
"FindingFunded",
"id", strconv.FormatUint(id, 10),
"funder", f.Sponsor.String(),
"added_ugnot", strconv.FormatInt(added, 10),
"total_escrow_ugnot", strconv.FormatInt(f.Escrow, 10),
)
return f.Escrow
}

func AcknowledgeFinding(cur realm, id uint64, note string) {
f := findByID(id)
if f == nil {
panic(errors.New("finding not found"))
}
if f.Status != StatusCommitted {
panic(errors.New("finding is not in committed state"))
}
f.Status = StatusAcknowledged
chain.Emit(
"FindingAcknowledged",
"id", strconv.FormatUint(id, 10),
"by", cur.Previous().Address().String(),
"note", strings.TrimSpace(note),
)
}

func RevealAndResolve(cur realm, id uint64, preimage string) {
f := findByID(id)
if f == nil {
panic(errors.New("finding not found"))
}
if f.Status != StatusCommitted && f.Status != StatusAcknowledged {
panic(errors.New("finding cannot be resolved in current state"))
}
if hashHex(preimage) != f.CommitHex {
panic(errors.New("preimage hash does not match commitment"))
}

f.Disclosure = preimage
f.Status = StatusResolved

payout := f.Escrow
f.Escrow = 0
if payout > 0 {
totalEscrow -= payout
if totalEscrow < 0 {
totalEscrow = 0
}
totalPaidOut += payout
sendUgnot(cur, f.Reporter, payout)
}

chain.Emit(
"FindingResolved",
"id", strconv.FormatUint(id, 10),
"target", f.TargetPkg,
"reporter", f.Reporter.String(),
"payout_ugnot", strconv.FormatInt(payout, 10),
)
}

func RefundEscrow(cur realm, id uint64) {
f := findByID(id)
if f == nil {
panic(errors.New("finding not found"))
}
caller := cur.Previous().Address()
if caller != f.Reporter && caller != f.Sponsor {
panic(errors.New("only reporter or sponsor can request refund"))
}
if f.Status == StatusResolved || f.Status == StatusRefunded {
panic(errors.New("finding already finalized"))
}

refund := f.Escrow
f.Escrow = 0
f.Status = StatusRefunded
if refund > 0 {
totalEscrow -= refund
if totalEscrow < 0 {
totalEscrow = 0
}
sendUgnot(cur, f.Sponsor, refund)
}

chain.Emit(
"EscrowRefunded",
"id", strconv.FormatUint(id, 10),
"recipient", f.Sponsor.String(),
"refund_ugnot", strconv.FormatInt(refund, 10),
)
}
