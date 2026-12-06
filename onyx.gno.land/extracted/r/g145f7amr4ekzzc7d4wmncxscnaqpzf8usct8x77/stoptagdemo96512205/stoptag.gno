package stoptagdemo96512205

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

const (
	statusAvailable = iota + 1
	statusCheckedOut
	statusHeld
	statusRepairRecorded
)

const (
	maxAssets     = 32
	maxHistory    = 8
	minAssetIDLen = 3
	maxAssetIDLen = 24
	minActionCode = 1
	maxActionCode = 99
)

var (
	admin        address
	desk         address
	maintainer   address
	inspector    address
	deployedPath string

	assets []Asset
)

type Asset struct {
	ID              string
	Status          int
	Revision        int
	Borrower        address
	FaultCode       int
	RepairCode      int
	RepairRevision  int
	Repairer        address
	ClearedRevision int
	ClearedBy       address
	UpdatedHeight   int64
	UpdatedUnix     int64
	History         []HistoryEntry
}

type HistoryEntry struct {
	Revision   int
	Transition string
	Actor      address
	Height     int64
	Unix       int64
	FaultCode  int
	RepairCode int
}

func Initialize(cur realm, deskAddr, maintainerAddr, inspectorAddr address) {
	caller := directUser(0, cur)
	if caller != namespaceAdmin(cur) {
		panic("unauthorized admin")
	}
	initializeCore(caller, deskAddr, maintainerAddr, inspectorAddr, cur.PkgPath())
}

func initializeCore(caller address, deskAddr, maintainerAddr, inspectorAddr address, pkgPath string) {
	if admin != "" {
		panic("already initialized")
	}
	requireValidAddress(deskAddr, "invalid desk address")
	requireValidAddress(maintainerAddr, "invalid maintainer address")
	requireValidAddress(inspectorAddr, "invalid inspector address")

	admin = caller
	desk = deskAddr
	maintainer = maintainerAddr
	inspector = inspectorAddr
	deployedPath = pkgPath

	chain.Emit("StopTagInitialized", "admin", admin.String(), "desk", desk.String(), "maintainer", maintainer.String(), "inspector", inspector.String())
}

func ConfigureRoles(cur realm, deskAddr, maintainerAddr, inspectorAddr address) {
	configureRolesCore(directUser(0, cur), deskAddr, maintainerAddr, inspectorAddr)
}

func configureRolesCore(caller address, deskAddr, maintainerAddr, inspectorAddr address) {
	requireInitialized()
	if caller != admin {
		panic("unauthorized admin")
	}
	requireValidAddress(deskAddr, "invalid desk address")
	requireValidAddress(maintainerAddr, "invalid maintainer address")
	requireValidAddress(inspectorAddr, "invalid inspector address")

	desk = deskAddr
	maintainer = maintainerAddr
	inspector = inspectorAddr

	chain.Emit("StopTagRolesConfigured", "admin", admin.String(), "desk", desk.String(), "maintainer", maintainer.String(), "inspector", inspector.String())
}

func RegisterAsset(cur realm, assetID string) {
	registerAssetCore(directUser(0, cur), assetID)
}

func registerAssetCore(caller address, assetID string) {
	requireInitialized()
	if caller != admin {
		panic("unauthorized admin")
	}
	validateAssetID(assetID)
	if len(assets) >= maxAssets {
		panic("asset limit reached")
	}
	if findAsset(assetID) != nil {
		panic("asset already registered")
	}

	now := time.Now().Unix()
	a := Asset{
		ID:            assetID,
		Status:        statusAvailable,
		Revision:      1,
		UpdatedHeight: runtime.ChainHeight(),
		UpdatedUnix:   now,
	}
	assets = append(assets, a)
	appendHistory(&assets[len(assets)-1], "registered", caller, 0, 0)
}

func IssueAsset(cur realm, assetID string, borrower address, expectedRevision int) {
	issueAssetCore(directUser(0, cur), assetID, borrower, expectedRevision)
}

func issueAssetCore(caller address, assetID string, borrower address, expectedRevision int) {
	requireInitialized()
	if caller != desk {
		panic("unauthorized desk")
	}
	requireValidAddress(borrower, "invalid borrower address")
	a := requireAsset(assetID)
	requireRevision(a, expectedRevision)
	if a.Status != statusAvailable {
		panic("asset is not available")
	}

	a.Status = statusCheckedOut
	a.Borrower = borrower
	a.FaultCode = 0
	a.RepairCode = 0
	a.RepairRevision = 0
	a.Repairer = ""
	advance(a, caller, "issued", 0, 0)
}

func ReturnAsset(cur realm, assetID string, expectedRevision int, faultCode int) {
	returnAssetCore(directUser(0, cur), assetID, expectedRevision, faultCode)
}

func returnAssetCore(caller address, assetID string, expectedRevision int, faultCode int) {
	requireInitialized()
	a := requireAsset(assetID)
	requireRevision(a, expectedRevision)
	if a.Status != statusCheckedOut {
		panic("asset is not checked out")
	}
	if caller != a.Borrower {
		panic("only recorded borrower can return")
	}
	if faultCode != 0 {
		validateActionCode(faultCode, "invalid fault code")
	}

	a.Borrower = ""
	if faultCode == 0 {
		a.Status = statusAvailable
		advance(a, caller, "returned", 0, 0)
		return
	}
	a.Status = statusHeld
	a.FaultCode = faultCode
	a.RepairCode = 0
	a.RepairRevision = 0
	a.Repairer = ""
	a.ClearedRevision = 0
	a.ClearedBy = ""
	advance(a, caller, "fault-returned", faultCode, 0)
}

func PlaceHold(cur realm, assetID string, expectedRevision int, faultCode int) {
	placeHoldCore(directUser(0, cur), assetID, expectedRevision, faultCode)
}

func placeHoldCore(caller address, assetID string, expectedRevision int, faultCode int) {
	requireInitialized()
	if caller != desk {
		panic("unauthorized desk")
	}
	validateActionCode(faultCode, "invalid fault code")
	a := requireAsset(assetID)
	requireRevision(a, expectedRevision)
	if a.Status != statusAvailable {
		panic("asset is not available")
	}

	a.Status = statusHeld
	a.FaultCode = faultCode
	a.RepairCode = 0
	a.RepairRevision = 0
	a.Repairer = ""
	a.ClearedRevision = 0
	a.ClearedBy = ""
	advance(a, caller, "held", faultCode, 0)
}

func ReportFault(cur realm, assetID string, expectedRevision int, faultCode int) {
	reportFaultCore(directUser(0, cur), assetID, expectedRevision, faultCode)
}

func reportFaultCore(caller address, assetID string, expectedRevision int, faultCode int) {
	requireInitialized()
	if caller != desk && caller != maintainer {
		panic("unauthorized fault reporter")
	}
	validateActionCode(faultCode, "invalid fault code")
	a := requireAsset(assetID)
	requireRevision(a, expectedRevision)
	if a.Status != statusHeld && a.Status != statusRepairRecorded {
		panic("asset cannot receive a fault report")
	}

	a.Status = statusHeld
	a.FaultCode = faultCode
	a.RepairCode = 0
	a.RepairRevision = 0
	a.Repairer = ""
	a.ClearedRevision = 0
	a.ClearedBy = ""
	advance(a, caller, "fault-reported", faultCode, 0)
}

func RecordRepair(cur realm, assetID string, expectedRevision int, repairCode int) {
	recordRepairCore(directUser(0, cur), assetID, expectedRevision, repairCode)
}

func recordRepairCore(caller address, assetID string, expectedRevision int, repairCode int) {
	requireInitialized()
	if caller != maintainer {
		panic("unauthorized maintainer")
	}
	validateActionCode(repairCode, "invalid repair code")
	a := requireAsset(assetID)
	requireRevision(a, expectedRevision)
	if a.Status != statusHeld {
		panic("asset is not held")
	}

	a.Status = statusRepairRecorded
	a.RepairCode = repairCode
	a.ClearedRevision = 0
	a.ClearedBy = ""
	advance(a, caller, "repair-recorded", 0, repairCode)
	a.RepairRevision = a.Revision
	a.Repairer = caller
}

func ClearRepair(cur realm, assetID string, repairRevision int) {
	clearRepairCore(directUser(0, cur), assetID, repairRevision)
}

func clearRepairCore(caller address, assetID string, repairRevision int) {
	requireInitialized()
	if caller != inspector {
		panic("unauthorized inspector")
	}
	a := requireAsset(assetID)
	if a.Status != statusRepairRecorded {
		panic("no repair is pending clearance")
	}
	if repairRevision != a.RepairRevision || repairRevision != a.Revision {
		panic("stale repair revision")
	}
	if caller == a.Repairer {
		panic("repairer cannot clear own repair")
	}

	a.Status = statusAvailable
	a.ClearedRevision = repairRevision
	a.ClearedBy = caller
	advance(a, caller, "repair-cleared", 0, a.RepairCode)
}

func GetAssetStatus(assetID string) string {
	a := findAsset(assetID)
	if a == nil {
		return "unregistered"
	}
	return statusName(a.Status)
}

func GetAssetRevision(assetID string) int {
	a := findAsset(assetID)
	if a == nil {
		return 0
	}
	return a.Revision
}

func Render(path string) string {
	if path == "" || path == "/" {
		return renderIndex()
	}
	if strings.HasPrefix(path, "asset/") {
		return renderAsset(strings.TrimPrefix(path, "asset/"))
	}
	return "# StopTag\n\nUnknown status path. Use `asset/<asset-id>`.\n"
}

func renderIndex() string {
	out := "# StopTag equipment desk\n\n"
	out += "Shared-equipment checkout state. A fault hold blocks reissue until a different authorized inspector clears the exact repair revision.\n\n"
	out += "| Asset | Status | Revision | QR status path |\n|---|---:|---:|---|\n"
	webPath := strings.TrimPrefix(deployedPath, "gno.land/")
	for i := range assets {
		a := &assets[i]
		out += "| `" + a.ID + "` | " + statusName(a.Status) + " | " + strconv.Itoa(a.Revision) + " | [status](/" + webPath + ":asset/" + a.ID + ") |\n"
	}
	out += "\n## Roles\n\n"
	out += "- Admin: `" + admin.String() + "`\n"
	out += "- Desk: `" + desk.String() + "`\n"
	out += "- Maintainer: `" + maintainer.String() + "`\n"
	out += "- Inspector: `" + inspector.String() + "`\n"
	return out
}

func renderAsset(assetID string) string {
	a := findAsset(assetID)
	if a == nil {
		return "# StopTag asset not found\n\nNo registered asset exists at this status path.\n"
	}

	out := "# StopTag asset `" + a.ID + "`\n\n"
	out += "- Status: **" + statusName(a.Status) + "**\n"
	out += "- Revision: `" + strconv.Itoa(a.Revision) + "`\n"
	out += "- Updated: `" + formatUnix(a.UpdatedUnix) + "` at height `" + strconv.FormatInt(a.UpdatedHeight, 10) + "`\n"
	if a.Borrower != "" {
		out += "- Recorded borrower: `" + a.Borrower.String() + "`\n"
	}
	if a.FaultCode != 0 {
		out += "- Fault code: `" + strconv.Itoa(a.FaultCode) + "`\n"
	}
	if a.RepairRevision != 0 {
		out += "- Repair revision: `" + strconv.Itoa(a.RepairRevision) + "`\n"
		out += "- Repair code: `" + strconv.Itoa(a.RepairCode) + "`\n"
		out += "- Repair attested by: `" + a.Repairer.String() + "`\n"
	}
	if a.ClearedRevision != 0 {
		out += "- Cleared repair revision: `" + strconv.Itoa(a.ClearedRevision) + "`\n"
		out += "- Clearance attested by: `" + a.ClearedBy.String() + "`\n"
	}
	out += "\n## Recent transitions\n\n"
	out += "| Revision | Transition | Actor | Height | Timestamp | Fault | Repair |\n|---:|---|---|---:|---|---:|---:|\n"
	for i := len(a.History) - 1; i >= 0; i-- {
		h := a.History[i]
		out += "| " + strconv.Itoa(h.Revision) + " | " + h.Transition + " | `" + h.Actor.String() + "` | " + strconv.FormatInt(h.Height, 10) + " | " + formatUnix(h.Unix) + " | " + strconv.Itoa(h.FaultCode) + " | " + strconv.Itoa(h.RepairCode) + " |\n"
	}
	return out
}

func directUser(_ int, rlm realm) address {
	caller := rlm.Previous()
	if !caller.IsUserCall() {
		panic("direct user call required")
	}
	return caller.Address()
}

func namespaceAdmin(cur realm) address {
	parts := strings.Split(cur.PkgPath(), "/")
	if len(parts) != 4 || parts[0] != "gno.land" || parts[1] != "r" {
		panic("unsupported realm namespace")
	}
	adminAddr := address(parts[2])
	if !adminAddr.IsValid() {
		panic("address namespace required")
	}
	return adminAddr
}

func requireInitialized() {
	if admin == "" {
		panic("not initialized")
	}
}

func requireValidAddress(addr address, message string) {
	if !addr.IsValid() || addr.String() != strings.ToLower(addr.String()) {
		panic(message)
	}
}

func requireAsset(assetID string) *Asset {
	a := findAsset(assetID)
	if a == nil {
		panic("asset not registered")
	}
	return a
}

func requireRevision(a *Asset, expectedRevision int) {
	if expectedRevision != a.Revision {
		panic("stale asset revision")
	}
}

func findAsset(assetID string) *Asset {
	for i := range assets {
		if assets[i].ID == assetID {
			return &assets[i]
		}
	}
	return nil
}

func validateAssetID(assetID string) {
	if len(assetID) < minAssetIDLen || len(assetID) > maxAssetIDLen {
		panic("invalid asset id length")
	}
	for i := 0; i < len(assetID); i++ {
		c := assetID[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		panic("invalid asset id character")
	}
	if assetID[0] == '-' || assetID[len(assetID)-1] == '-' {
		panic("invalid asset id boundary")
	}
}

func validateActionCode(code int, message string) {
	if code < minActionCode || code > maxActionCode {
		panic(message)
	}
}

func advance(a *Asset, actor address, transition string, faultCode int, repairCode int) {
	a.Revision++
	a.UpdatedHeight = runtime.ChainHeight()
	a.UpdatedUnix = time.Now().Unix()
	appendHistory(a, transition, actor, faultCode, repairCode)
	chain.Emit(
		"StopTagTransition",
		"asset", a.ID,
		"revision", strconv.Itoa(a.Revision),
		"transition", transition,
		"actor", actor.String(),
	)
}

func appendHistory(a *Asset, transition string, actor address, faultCode int, repairCode int) {
	a.History = append(a.History, HistoryEntry{
		Revision:   a.Revision,
		Transition: transition,
		Actor:      actor,
		Height:     runtime.ChainHeight(),
		Unix:       time.Now().Unix(),
		FaultCode:  faultCode,
		RepairCode: repairCode,
	})
	if len(a.History) > maxHistory {
		a.History = a.History[len(a.History)-maxHistory:]
	}
}

func statusName(status int) string {
	switch status {
	case statusAvailable:
		return "AVAILABLE"
	case statusCheckedOut:
		return "CHECKED_OUT"
	case statusHeld:
		return "HELD"
	case statusRepairRecorded:
		return "REPAIR_RECORDED"
	default:
		return "UNKNOWN"
	}
}

func formatUnix(unix int64) string {
	return time.Unix(unix, 0).UTC().Format(time.RFC3339)
}
