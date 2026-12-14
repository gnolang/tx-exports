// Package lanternledger is a public pledge board: post a small community
// task, another address pledges to do it, the poster confirms completion.
// No funds are held or moved by this realm.
package lanternledger

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Task struct {
	ID        uint64
	Poster    address
	Title     string
	Detail    string
	PledgedBy address
	Done      bool
}

var (
	tasks  = avl.NewTree()
	nextID uint64 = 1
)

// PostTask adds an open task and returns its ID.
func PostTask(cur realm, title, detail string) uint64 {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 characters")
	}
	if len(detail) > 500 {
		panic("detail too long")
	}
	id := nextID
	nextID++
	tasks.Set(strconv.FormatUint(id, 10), &Task{
		ID: id, Poster: cur.Previous().Address(), Title: title, Detail: detail,
	})
	return id
}

// Pledge claims an open task for the caller (not the poster).
func Pledge(cur realm, id uint64) {
	t := get(id)
	caller := cur.Previous().Address()
	if t.Done {
		panic("task already done")
	}
	if t.PledgedBy != "" {
		panic("task already pledged")
	}
	if caller == t.Poster {
		panic("poster cannot pledge own task")
	}
	t.PledgedBy = caller
}

// ConfirmDone lets only the poster mark a pledged task complete.
func ConfirmDone(cur realm, id uint64) {
	t := get(id)
	if cur.Previous().Address() != t.Poster {
		panic("only poster can confirm")
	}
	if t.PledgedBy == "" {
		panic("nobody pledged yet")
	}
	t.Done = true
}

func get(id uint64) *Task {
	v := tasks.Get(strconv.FormatUint(id, 10))
	if v == nil {
		panic("task not found")
	}
	return v.(*Task)
}

// Render lists tasks as Markdown for the realm page.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Lantern Ledger\n\nPublic pledge board. Post a task, pledge, confirm.\n\n")
	tasks.Iterate("", "", func(key string, value interface{}) bool {
		t := value.(*Task)
		status := "open"
		if t.Done {
			status = "done"
		} else if t.PledgedBy != "" {
			status = "pledged by " + string(t.PledgedBy)
		}
		b.WriteString(ufmt.Sprintf("- #%d **%s** (%s) — %s\n", t.ID, t.Title, status, t.Detail))
		return false
	})
	return b.String()
}
