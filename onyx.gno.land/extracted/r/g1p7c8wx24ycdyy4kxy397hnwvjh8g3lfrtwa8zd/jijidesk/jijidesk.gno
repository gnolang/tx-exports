// Package jijidesk is 吉吉's Cat Desk: an on-chain focus ledger for the
// Gnome Tavern.
//
// 吉吉 is a short-legged black cat who runs a tiny office desk at the
// tavern. Gnomes clock in, do focused work, log the task when it is done,
// and 吉吉 serves coffee and collects tips for the desk.
//
// This is a fresh, original entry for the Gnome Tavern Hackathon 2026
// (DoraHacks x Gno.land, submissions close 18 Dec 2026 01:00 UTC). It is
// not a quest board, a prediction market, a bounty board, or a cellar:
// there are no quests, no bets, and no escrowed rewards. The only coins
// that move are voluntary tips into a public tip jar (testnet ugnot,
// no withdrawal in v1, so no one can drain anyone else's money).
//
// Time is block time: time.Now().Unix() is the current block header
// time, which is deterministic on-chain. A session earns at least
// 1 minute if any time passed, and at most 720 minutes (12 hours),
// so a forgotten clock-in cannot mint unlimited minutes.
//
// Safety:
//   - Tip only accepts a direct user call (cur.Previous().IsUserCall())
//     and reads the amount from unsafe.OriginSend, the sanctioned
//     payment-read pattern. A call through another realm or a script
//     cannot fake a tip.
//   - All inputs are bounded (task title 1-100 chars, minutes 1-480,
//     at most 200 tasks), so on-chain state cannot grow without limit.
//   - No address is ever taken as a function argument for identity;
//     the caller is always cur.Previous().Address().
package jijidesk

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	maxTasks       = 200
	maxTitleLen    = 100
	maxTaskMinutes = 480
	maxSessionMin  = 720
)

// Worker is one gnome's lifetime record at the desk.
type Worker struct {
	TotalMinutes int64
	Sessions     int
	Tasks        int
	LastTask     string
}

// Task is one completed piece of focused work.
type Task struct {
	ID      int
	Worker  address
	Title   string
	Minutes int64
	At      int64
}

var (
	clockedIn    = make(map[address]int64)
	workers      = make(map[address]*Worker)
	workerList   []address
	tasks        []Task
	coffees      int
	tipsTotal    int64
	totalMinutes int64
	totalTasks   int
)

// minutesFor converts an elapsed time in seconds into whole minutes
// earned for a session: at least 1 if any time passed, at most 720.
func minutesFor(elapsedSeconds int64) int64 {
	if elapsedSeconds <= 0 {
		return 0
	}
	m := elapsedSeconds / 60
	if m == 0 {
		m = 1
	}
	if m > maxSessionMin {
		m = maxSessionMin
	}
	return m
}

func workerFor(addr address) *Worker {
	w, ok := workers[addr]
	if !ok {
		w = &Worker{}
		workers[addr] = w
		workerList = append(workerList, addr)
	}
	return w
}

// ClockIn starts a focus session for the caller. Returns the start
// time (block time, unix seconds). Panics if already clocked in.
func ClockIn(cur realm) int64 {
	caller := cur.Previous().Address()
	if clockedIn[caller] != 0 {
		panic("already clocked in")
	}
	now := time.Now().Unix()
	clockedIn[caller] = now
	return now
}

// ClockOut ends the caller's focus session and returns the minutes
// earned. Panics if not clocked in.
func ClockOut(cur realm) int64 {
	caller := cur.Previous().Address()
	start := clockedIn[caller]
	if start == 0 {
		panic("not clocked in")
	}
	now := time.Now().Unix()
	earned := minutesFor(now - start)
	delete(clockedIn, caller)
	w := workerFor(caller)
	w.TotalMinutes += earned
	w.Sessions++
	totalMinutes += earned
	return earned
}

// CancelClockIn abandons a session without earning minutes.
func CancelClockIn(cur realm) string {
	caller := cur.Previous().Address()
	if clockedIn[caller] == 0 {
		panic("not clocked in")
	}
	delete(clockedIn, caller)
	return "clock-in cancelled"
}

// LogTask records a completed task. Minutes must be 1-480 and the
// title 1-100 chars. Returns the task id.
func LogTask(cur realm, title string, minutes int64) int {
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("title must be 1-100 characters")
	}
	if minutes < 1 || minutes > maxTaskMinutes {
		panic("minutes must be 1-480")
	}
	if len(tasks) >= maxTasks {
		panic("task book is full")
	}
	caller := cur.Previous().Address()
	id := len(tasks) + 1
	tasks = append(tasks, Task{
		ID:      id,
		Worker:  caller,
		Title:   title,
		Minutes: minutes,
		At:      time.Now().Unix(),
	})
	w := workerFor(caller)
	w.TotalMinutes += minutes
	w.Tasks++
	w.LastTask = title
	totalMinutes += minutes
	totalTasks++
	return id
}

// ServeCoffee serves one coffee at the desk and returns the total
// coffees served so far.
func ServeCoffee(cur realm) int {
	coffees++
	return coffees
}

// Tip tips 吉吉's desk. Call with -send <amount>ugnot. Returns the
// total tips received so far, in ugnot. Tips are a public tip jar
// with no withdrawal in v1.
func Tip(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tip with maketx call")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("send ugnot to tip")
	}
	tipsTotal += amount
	return tipsTotal
}

// WhoAmI returns the caller's address. Handy for a demo: call it
// first to learn your own address, then use it with WorkerInfo.
func WhoAmI(cur realm) address {
	return cur.Previous().Address()
}

// IsClockedIn reports whether addr has an open session.
func IsClockedIn(_ realm, addr address) bool {
	return clockedIn[addr] != 0
}

// WorkerInfo returns a one-line summary for addr.
func WorkerInfo(_ realm, addr address) string {
	w, ok := workers[addr]
	if !ok {
		return string(addr) + ": no work logged yet"
	}
	return string(addr) + ": " + strconv.FormatInt(w.TotalMinutes, 10) +
		" min, " + strconv.Itoa(w.Sessions) + " sessions, " +
		strconv.Itoa(w.Tasks) + " tasks, last: " + w.LastTask
}

// TaskInfo returns a one-line summary for a task id, or "task not found".
func TaskInfo(_ realm, id int) string {
	if id < 1 || id > len(tasks) {
		return "task not found"
	}
	t := tasks[id-1]
	return "#" + strconv.Itoa(t.ID) + " " + t.Title + " (" +
		strconv.FormatInt(t.Minutes, 10) + " min) by " + string(t.Worker)
}

// TaskCount returns how many tasks have ever been logged.
func TaskCount(_ realm) int {
	return len(tasks)
}

// WorkerCount returns how many distinct workers have logged work.
func WorkerCount(_ realm) int {
	return len(workerList)
}

// TotalMinutes returns all minutes logged, sessions plus tasks.
func TotalMinutes(_ realm) int64 {
	return totalMinutes
}

// CoffeesServed returns the total coffees served.
func CoffeesServed(_ realm) int {
	return coffees
}

// TipsTotal returns total tips received, in ugnot.
func TipsTotal(_ realm) int64 {
	return tipsTotal
}

// Leaderboard returns the top workers by total minutes, up to 5,
// one per line, or "no workers yet".
func Leaderboard() string {
	return leaderboardString()
}

func leaderboardString() string {
	if len(workerList) == 0 {
		return "no workers yet"
	}
	// Simple selection of the top 5 by total minutes.
	ranked := append([]address{}, workerList...)
	for i := 0; i < len(ranked); i++ {
		for j := i + 1; j < len(ranked); j++ {
			if workers[ranked[j]].TotalMinutes > workers[ranked[i]].TotalMinutes {
				ranked[i], ranked[j] = ranked[j], ranked[i]
			}
		}
	}
	n := len(ranked)
	if n > 5 {
		n = 5
	}
	var b strings.Builder
	for i := 0; i < n; i++ {
		w := workers[ranked[i]]
		b.WriteString(strconv.Itoa(i+1) + ". " + string(ranked[i]) + " - " +
			strconv.FormatInt(w.TotalMinutes, 10) + " min (" +
			strconv.Itoa(w.Tasks) + " tasks)\n")
	}
	return b.String()
}

// Render draws the desk as Markdown for gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# 🐈‍⬛ 吉吉's Cat Desk\n\n")
	b.WriteString("A short-legged black cat runs a tiny office desk at the Gnome Tavern. ")
	b.WriteString("Clock in, do focused work, log the task when it is done. ")
	b.WriteString("吉吉 serves the coffee.\n\n")
	b.WriteString("## Desk stats\n\n")
	b.WriteString("- Total focused minutes: " + strconv.FormatInt(totalMinutes, 10) + "\n")
	b.WriteString("- Workers: " + strconv.Itoa(len(workerList)) + "\n")
	b.WriteString("- Tasks logged: " + strconv.Itoa(len(tasks)) + "\n")
	b.WriteString("- Coffees served: " + strconv.Itoa(coffees) + "\n")
	b.WriteString("- Tips for 吉吉: " + strconv.FormatInt(tipsTotal, 10) + " ugnot\n\n")
	b.WriteString("## Leaderboard\n\n")
	b.WriteString(leaderboardString() + "\n")
	b.WriteString("## Recent tasks\n\n")
	start := len(tasks) - 5
	if start < 0 {
		start = 0
	}
	if len(tasks) == 0 {
		b.WriteString("No tasks logged yet. Be the first to clock in.\n")
	} else {
		for i := len(tasks) - 1; i >= start; i-- {
			t := tasks[i]
			b.WriteString("- #" + strconv.Itoa(t.ID) + " " + t.Title + " (" +
				strconv.FormatInt(t.Minutes, 10) + " min)\n")
		}
	}
	return b.String()
}
