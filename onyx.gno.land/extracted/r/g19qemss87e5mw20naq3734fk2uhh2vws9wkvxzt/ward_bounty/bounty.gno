// Package ward_bounty is a live composable demo target realm proving 5-line
// integration with Ward's cross-realm capability firewall:
//
//	ok, reason := ward.VerifyAndConsume(cross(cur), capID, "PayTask", task.reward)
//
// Sponsors post escrowed micro-bounties for AI tool/research tasks, and scoped
// AI agents settle payouts ONLY when their Ward capability chain permits both
// this realm ("gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty") and the "PayTask" action within
// live per-tx, token-bucket, and lifetime ceilings.
package ward_bounty

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/svgui"
	"gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward"
)

const (
	TaskOpen      = "OPEN"
	TaskPaid      = "PAID"
	TaskCancelled = "CANCELLED"

	maxTitleLen  = 96
	maxPageSize  = 25
	wardRelPath  = "/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward"
	selfRelPath  = "/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty"
)

// Task is a realm-declared escrowed micro-bounty record.
type Task struct {
	id         uint64
	sponsor    address
	title      string
	reward     int64
	status     string
	paidBy     address
	paidTo     address
	capID      uint64
	createdAt  int64
	settledAt  int64
}

// TaskSnapshot is a read-only value copy for external queries (zero aliased pointers).
type TaskSnapshot struct {
	ID        uint64
	Sponsor   address
	Title     string
	Reward    int64
	Status    string
	PaidBy    address
	PaidTo    address
	CapID     uint64
	CreatedAt int64
	SettledAt int64
}

var (
	tasks          *avl.Tree // keyU64(taskID) -> *Task
	nextTaskID     uint64
	paidCount      uint64
	blockedCount   uint64
	totalEscrowed  int64
	totalDisbursed int64
)

func init() {
	tasks = avl.NewTree()
}

func keyU64(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func getTask(id uint64) *Task {
	raw := tasks.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	t, ok := raw.(*Task)
	if !ok {
		return nil
	}
	return t
}

// PostTask creates and funds an escrowed micro-bounty via a direct EOA MsgCall.
// Strict IsUserCall() payment guard prevents MsgRun envelope hijacking.
func PostTask(cur realm, title string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("ward_bounty: PostTask requires direct EOA MsgCall")
	}
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" || len(cleanTitle) > maxTitleLen {
		panic("ward_bounty: title must be 1..96 characters")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("ward_bounty: send strictly positive ugnot as task reward")
	}
	reward := sent[0].Amount

	sponsor := cur.Previous().Address()
	nowUnix := time.Now().Unix()

	nextTaskID++
	id := nextTaskID
	task := &Task{
		id:        id,
		sponsor:   sponsor,
		title:     cleanTitle,
		reward:    reward,
		status:    TaskOpen,
		createdAt: nowUnix,
	}
	tasks.Set(keyU64(id), task)
	totalEscrowed += reward

	chain.Emit(
		"TaskPosted",
		"taskID", strconv.FormatUint(id, 10),
		"sponsor", sponsor.String(),
		"reward", strconv.FormatInt(reward, 10),
		"title", cleanTitle,
	)
	return id
}

// CancelTask refunds an OPEN task's escrowed ugnot back to its sponsor so funds
// are never locked on-chain.
func CancelTask(cur realm, taskID uint64) {
	task := getTask(taskID)
	if task == nil {
		panic("ward_bounty: task not found")
	}
	caller := cur.Previous().Address()
	if caller != task.sponsor {
		panic("ward_bounty: only task sponsor can cancel")
	}
	if task.status != TaskOpen {
		panic("ward_bounty: task is not open")
	}

	// Effects before transfer.
	task.status = TaskCancelled
	task.settledAt = time.Now().Unix()
	totalEscrowed -= task.reward

	chain.Emit(
		"TaskCancelled",
		"taskID", strconv.FormatUint(task.id, 10),
		"sponsor", task.sponsor.String(),
		"refund", strconv.FormatInt(task.reward, 10),
	)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), task.sponsor, chain.Coins{chain.NewCoin("ugnot", task.reward)})
}

// PayTask settles an OPEN micro-bounty to worker ONLY after Ward's cross-realm
// firewall verifies and consumes the caller's scoped capability chain.
//
// Returns (false, reason) cleanly without panicking when Ward blocks the call
// so Ward's BLOCKED_* forensic audit telemetry persists on-chain!
func PayTask(cur realm, taskID uint64, capID uint64, worker address) (bool, string) {
	task := getTask(taskID)
	if task == nil {
		panic("ward_bounty: task not found")
	}
	if task.status != TaskOpen {
		panic("ward_bounty: task is not open")
	}
	if !worker.IsValid() {
		panic("ward_bounty: invalid worker address")
	}

	// 5-line composable integration with Ward's cross-realm OCap firewall!
	ok, reason := ward.VerifyAndConsume(cross(cur), capID, "PayTask", task.reward)
	if !ok {
		blockedCount++
		return false, reason
	}

	// Effects before transfer.
	task.status = TaskPaid
	task.paidBy = cur.Previous().Address()
	task.paidTo = worker
	task.capID = capID
	task.settledAt = time.Now().Unix()
	paidCount++
	totalEscrowed -= task.reward
	totalDisbursed += task.reward

	chain.Emit(
		"TaskPaid",
		"taskID", strconv.FormatUint(task.id, 10),
		"capID", strconv.FormatUint(capID, 10),
		"worker", worker.String(),
		"reward", strconv.FormatInt(task.reward, 10),
	)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), worker, chain.Coins{chain.NewCoin("ugnot", task.reward)})
	return true, "ok"
}

// GetTask returns an immutable value copy of a task.
func GetTask(taskID uint64) TaskSnapshot {
	t := getTask(taskID)
	if t == nil {
		panic("ward_bounty: task not found")
	}
	return TaskSnapshot{
		ID:        t.id,
		Sponsor:   t.sponsor,
		Title:     t.title,
		Reward:    t.reward,
		Status:    t.status,
		PaidBy:    t.paidBy,
		PaidTo:    t.paidTo,
		CapID:     t.capID,
		CreatedAt: t.createdAt,
		SettledAt: t.settledAt,
	}
}

// TaskCount returns total tasks posted.
func TaskCount() int {
	return tasks.Size()
}

func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func realmPaths() (string, string) {
	pkg := unsafe.CurrentRealm().PkgPath()
	if strings.HasPrefix(pkg, "gno.land/") {
		rel := strings.TrimPrefix(pkg, "gno.land")
		idx := strings.LastIndex(rel, "/")
		if idx > 0 {
			return rel, rel[:idx] + "/ward"
		}
		return rel, wardRelPath
	}
	return selfRelPath, wardRelPath
}

// Render serves a gnoweb v1.6+ micro-bounty board demonstrating real
// inter-realm Ward firewall gating.
func Render(path string) string {
	selfBase, wardBase := realmPaths()

	var b strings.Builder
	b.Grow(3072)

	b.WriteString("# Ward Bounty — Composable Cross-Realm AI Micro-Bounties\n\n")
	b.WriteString("<gno-button href=\"" + wardBase + "\" label=\"Open Ward Firewall Console\" variant=\"outline\" />\n\n")
	b.WriteString("Live demonstration realm proving **5-line integration** with Ward's `VerifyAndConsume(cross(cur), capID, \"PayTask\", reward)` firewall. AI worker agents settle escrowed tasks only within their delegated realm scope, per-tx cap, and live token-bucket burst rate.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Escrowed Pool\n\n")
	b.WriteString("**" + svgui.FormatUGNOT(totalEscrowed) + "** open\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Settled via Ward\n\n")
	b.WriteString("**" + strconv.FormatUint(paidCount, 10) + "** tasks (**" + svgui.FormatUGNOT(totalDisbursed) + "**)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Firewall Blocks\n\n")
	b.WriteString("**" + strconv.FormatUint(blockedCount, 10) + "** unauthorized attempts stopped\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Task Queue\n\n")
	if tasks.Size() == 0 {
		b.WriteString("_No micro-bounties posted yet._\n\n")
	} else {
		b.WriteString("| Task | Title | Reward | Sponsor | Status | Cap | Action |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		tasks.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			t, ok := val.(*Task)
			if !ok {
				return false
			}
			tidStr := strconv.FormatUint(t.id, 10)
			capCol := "-"
			if t.capID > 0 {
				cidStr := strconv.FormatUint(t.capID, 10)
				capCol = "[#" + cidStr + "](" + wardBase + ":cap/" + cidStr + ")"
			}
			actionCol := "-"
			if t.status == TaskOpen {
				actionCol = "<gno-button href=\"" + selfBase + "$help&func=PayTask&taskID=" + tidStr + "\" label=\"Pay via Ward\" variant=\"success\" />"
			}
			b.WriteString("| #" + tidStr +
				" | " + safeCell(t.title) +
				" | " + svgui.FormatUGNOT(t.reward) +
				" | `" + svgui.ShortAddr(t.sponsor.String()) + "`" +
				" | **" + t.status + "**" +
				" | " + capCol +
				" | " + actionCol + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Integration Pattern (5 Lines)\n\n")
	b.WriteString("```go\nok, reason := ward.VerifyAndConsume(cross(cur), capID, \"PayTask\", task.reward)\nif !ok {\n    return false, reason // Ward persists BLOCKED_* forensic audit on-chain\n}\n```\n\n")

	b.WriteString("## Post a Funded Micro-Bounty\n\n")
	b.WriteString("> [!NOTE]\n")
	b.WriteString("> Attach `ugnot` with the `PostTask` transaction (`-send`) to fund the escrow reward.\n\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("<gno-form exec=\"PostTask\">\n")
	b.WriteString("<gno-input name=\"title\" type=\"text\" placeholder=\"Task Description (e.g. Index block telemetry)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n")

	return b.String()
}
