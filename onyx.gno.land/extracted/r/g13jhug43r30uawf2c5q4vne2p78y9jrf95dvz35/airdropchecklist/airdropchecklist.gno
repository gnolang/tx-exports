// Package airdropchecklist is a per-user airdrop task checklist.
//
// Each user keeps their own list of tasks on-chain: add a task, mark it
// done, delete it, and read the list back. Lists live in realm state,
// keyed by the caller's address, so one user's tasks never leak into
// another user's list.
//
// Functions that change state ("crossing" functions) take a realm as
// their first parameter and read the caller with cur.Previous().Address().
// Read-only getters take no realm parameter and can be queried for free.
package airdropchecklist

import "strconv"

// Task is one checklist item.
type Task struct {
	ID    int
	Title string
	Done  bool
}

// tasks holds every user's list, keyed by address string.
// nextID holds the next task ID per user, so IDs are never reused
// even after a task is deleted.
var (
	tasks  map[string][]Task
	nextID map[string]int
)

// cleanTitle removes characters that would break the line format
// ("|" separates fields, newlines separate tasks) and trims spaces.
func cleanTitle(title string) string {
	out := make([]byte, 0, len(title))
	for i := 0; i < len(title); i++ {
		c := title[i]
		if c == '|' || c == '\n' || c == '\r' || c == '\t' {
			c = ' '
		}
		out = append(out, c)
	}
	start := 0
	for start < len(out) && out[start] == ' ' {
		start++
	}
	end := len(out)
	for end > start && out[end-1] == ' ' {
		end--
	}
	return string(out[start:end])
}

func myList(addr address) []Task {
	if tasks == nil {
		tasks = make(map[string][]Task)
	}
	return tasks[addr.String()]
}

func myNextID(addr address) int {
	if nextID == nil {
		nextID = make(map[string]int)
	}
	id := nextID[addr.String()] + 1
	nextID[addr.String()] = id
	return id
}

// AddTask adds a task to the caller's own list and returns its ID.
// Returns -1 if the title is empty after cleaning.
func AddTask(cur realm, title string) int {
	title = cleanTitle(title)
	if title == "" {
		return -1
	}
	caller := cur.Previous().Address()
	id := myNextID(caller)
	key := caller.String()
	// NB: call myList first — it initializes the tasks map. Assigning to
	// tasks[key] before that would capture the nil map and panic.
	list := myList(caller)
	tasks[key] = append(list, Task{ID: id, Title: title})
	return id
}

// ToggleTask flips a task between done and not done.
// Returns the new done state, or false if the task does not exist.
func ToggleTask(cur realm, id int) bool {
	caller := cur.Previous().Address()
	key := caller.String()
	list := myList(caller)
	for i := range list {
		if list[i].ID == id {
			list[i].Done = !list[i].Done
			tasks[key] = list
			return list[i].Done
		}
	}
	return false
}

// DeleteTask removes a task from the caller's list.
// Returns true if a task was removed.
func DeleteTask(cur realm, id int) bool {
	caller := cur.Previous().Address()
	key := caller.String()
	list := myList(caller)
	for i := range list {
		if list[i].ID == id {
			tasks[key] = append(list[:i], list[i+1:]...)
			return true
		}
	}
	return false
}

// GetTasks returns one user's list as one task per line:
// "id|title|done" with done as 0 or 1. Empty string when no tasks.
// Read-only: free to query, no transaction needed.
func GetTasks(addr address) string {
	list := myList(addr)
	out := ""
	for _, t := range list {
		done := "0"
		if t.Done {
			done = "1"
		}
		out += strconv.Itoa(t.ID) + "|" + t.Title + "|" + done + "\n"
	}
	return out
}

// TaskCount returns how many tasks an address has.
func TaskCount(addr address) int {
	return len(myList(addr))
}

// Stats returns totals across all lists as "users|tasks|done".
func Stats() string {
	users := 0
	total := 0
	done := 0
	for _, list := range tasks {
		users++
		for _, t := range list {
			total++
			if t.Done {
				done++
			}
		}
	}
	return strconv.Itoa(users) + "|" + strconv.Itoa(total) + "|" + strconv.Itoa(done)
}

// Render shows a short summary for gnoweb.
func Render(_ string) string {
	users := 0
	total := 0
	done := 0
	for _, list := range tasks {
		users++
		for _, t := range list {
			total++
			if t.Done {
				done++
			}
		}
	}
	return "# Airdrop Checklist\n\n" +
		"Your airdrop tasks, saved on-chain. Add a task, tick it off when it is done.\n\n" +
		"Tracking **" + strconv.Itoa(total) + "** tasks for **" + strconv.Itoa(users) + "** users — **" + strconv.Itoa(done) + "** done.\n\n" +
		"Use `AddTask`, `ToggleTask` and `DeleteTask` (Actions tab), or read your list with `GetTasks(\"g1…\")`.\n"
}
