package sentinelaudit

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
Escrow     int64
Status     string
Height     int64
}

var (
nextID   uint64
findings []*Finding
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

roBank := banker.NewReadonlyBanker()
bounty := roBank.GetCoins(cur.Address()).AmountOf("ugnot")
if bounty < 0 {
bounty = 0
}

nextID++
f := &Finding{
ID:        nextID,
TargetPkg: targetPkg,
Severity:  severity,
Summary:   summary,
CommitHex: commitHex,
Reporter:  caller,
Escrow:    bounty,
Status:    StatusCommitted,
Height:    runtime.ChainHeight(),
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
realmBank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
realmBank.SendCoins(cur.Address(), f.Reporter, chain.NewCoins(chain.NewCoin("ugnot", payout)))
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
if cur.Previous().Address() != f.Reporter {
panic(errors.New("only reporter can request refund"))
}
if f.Status == StatusResolved || f.Status == StatusRefunded {
panic(errors.New("finding already finalized"))
}

refund := f.Escrow
f.Escrow = 0
f.Status = StatusRefunded
if refund > 0 {
realmBank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
realmBank.SendCoins(cur.Address(), f.Reporter, chain.NewCoins(chain.NewCoin("ugnot", refund)))
}

chain.Emit(
"EscrowRefunded",
"id", strconv.FormatUint(id, 10),
"reporter", f.Reporter.String(),
"refund_ugnot", strconv.FormatInt(refund, 10),
)
}
