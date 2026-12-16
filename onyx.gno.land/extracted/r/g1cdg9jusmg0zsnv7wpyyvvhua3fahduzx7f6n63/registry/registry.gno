package registry

import (
	"chain"
	"strconv"
	"strings"
)

const maxID int64 = 999999999999999999
const maxVersion int = 2147483647

type project struct {
	owner address
	name string
	nextMonitorID int64
	monitors map[int64]*monitor
}

type monitor struct {
	target string
	eventType string
	version int
	status string
}

var projects = make(map[int64]*project)
var nextProjectID int64

// Only direct wallet calls can mutate the registry. Never use the transaction
// origin to authorize a call forwarded by another contract.
func wallet(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("invalid wallet")
	}
	return caller
}

func validName(name string) bool {
	if len(name) < 1 || len(name) > 80 {
		return false
	}
	for _, c := range name {
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == ' ' || c == '_' || c == '.' || c == '-') {
			return false
		}
	}
	return strings.TrimSpace(name) != ""
}

func validTarget(target string) bool {
	const prefix = "gno.land/r/"
	if len(target) > 200 || !strings.HasPrefix(target, prefix) {
		return false
	}
	parts := strings.Split(target[len(prefix):], "/")
	if len(parts) < 2 {
		return false
	}
	for _, part := range parts {
		if len(part) == 0 {
			return false
		}
		for _, c := range part {
			if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
				return false
			}
		}
	}
	return true
}

func validEventType(value string) bool {
	if len(value) < 1 || len(value) > 64 {
		return false
	}
	for i, c := range value {
		letter := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
		if !letter && (i == 0 || !((c >= '0' && c <= '9') || c == '_')) {
			return false
		}
	}
	return true
}

func owned(caller address, projectID int64) *project {
	p := projects[projectID]
	if p == nil || p.owner != caller {
		panic("project not owned by caller")
	}
	return p
}

func editable(p *project, monitorID int64) *monitor {
	m := p.monitors[monitorID]
	if m == nil || m.status == "DELETED" {
		panic("monitor not editable")
	}
	if m.version >= maxVersion {
		panic("monitor version limit reached")
	}
	return m
}

func register(caller address, name string) int64 {
	if !validName(name) || nextProjectID >= maxID {
		panic("invalid project name or exhausted project IDs")
	}
	nextProjectID++
	projects[nextProjectID] = &project{owner: caller, name: name, monitors: make(map[int64]*monitor)}
	return nextProjectID
}

func addMonitor(caller address, projectID int64, target, eventType string) int64 {
	p := owned(caller, projectID)
	if !validTarget(target) || !validEventType(eventType) || p.nextMonitorID >= maxID {
		panic("invalid monitor configuration or exhausted monitor IDs")
	}
	p.nextMonitorID++
	p.monitors[p.nextMonitorID] = &monitor{target: target, eventType: eventType, version: 1, status: "ACTIVE"}
	return p.nextMonitorID
}

func changeMonitor(caller address, projectID, monitorID int64, target, eventType string) {
	m := editable(owned(caller, projectID), monitorID)
	if !validTarget(target) || !validEventType(eventType) {
		panic("invalid monitor configuration")
	}
	m.target = target
	m.eventType = eventType
	m.version++
}

func changeStatus(caller address, projectID, monitorID int64, status string) {
	m := editable(owned(caller, projectID), monitorID)
	if status != "ACTIVE" && status != "PAUSED" && status != "DELETED" {
		panic("invalid monitor status")
	}
	if m.status == status {
		panic("monitor status unchanged")
	}
	m.status = status
	m.version++
}

func emitMonitor(projectID, monitorID int64) {
	p := projects[projectID]
	m := p.monitors[monitorID]
	chain.Emit("MonitorUpdated",
		"projectId", strconv.FormatInt(projectID, 10),
		"monitorId", strconv.FormatInt(monitorID, 10),
		"owner", p.owner.String(),
		"realmPath", m.target,
		"eventType", m.eventType,
		"version", strconv.Itoa(m.version),
		"status", m.status,
	)
}

func RegisterProject(cur realm, name string) int64 {
	caller := wallet(cur)
	id := register(caller, name)
	chain.Emit("ProjectRegistered", "projectId", strconv.FormatInt(id, 10), "owner", caller.String(), "name", name)
	return id
}

func CreateMonitor(cur realm, projectID int64, target, eventType string) int64 {
	id := addMonitor(wallet(cur), projectID, target, eventType)
	emitMonitor(projectID, id)
	return id
}

func UpdateMonitor(cur realm, projectID, monitorID int64, target, eventType string) {
	changeMonitor(wallet(cur), projectID, monitorID, target, eventType)
	emitMonitor(projectID, monitorID)
}

func PauseMonitor(cur realm, projectID, monitorID int64) {
	changeStatus(wallet(cur), projectID, monitorID, "PAUSED")
	emitMonitor(projectID, monitorID)
}

func ResumeMonitor(cur realm, projectID, monitorID int64) {
	changeStatus(wallet(cur), projectID, monitorID, "ACTIVE")
	emitMonitor(projectID, monitorID)
}

func DeleteMonitor(cur realm, projectID, monitorID int64) {
	changeStatus(wallet(cur), projectID, monitorID, "DELETED")
	emitMonitor(projectID, monitorID)
}

func parseID(value string) (int64, bool) {
	id, err := strconv.ParseInt(value, 10, 64)
	return id, err == nil && id > 0 && id <= maxID && strconv.FormatInt(id, 10) == value
}

func Render(path string) string {
	if path == "" {
		return "# Relaybase Registry\n\nPublic Gno event monitor configuration.\n\nProjects: " + strconv.FormatInt(nextProjectID, 10)
	}
	parts := strings.Split(path, "/")
	if len(parts) != 4 || parts[0] != "api" || parts[1] != "monitor" {
		return "RB1|NOT_FOUND"
	}
	projectID, ok := parseID(parts[2])
	if !ok {
		return "RB1|NOT_FOUND"
	}
	monitorID, ok := parseID(parts[3])
	if !ok {
		return "RB1|NOT_FOUND"
	}
	p := projects[projectID]
	if p == nil {
		return "RB1|NOT_FOUND"
	}
	m := p.monitors[monitorID]
	if m == nil {
		return "RB1|NOT_FOUND"
	}
	return "RB1|" + p.owner.String() + "|" + strconv.Itoa(m.version) + "|" + m.target + "|" + m.eventType + "|" + m.status + "|true"
}
