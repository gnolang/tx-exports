package tavernboard

import (
	"strings"
	"testing"
)

func TestFormatGnot(t *testing.T) {
	cases := [][2]string{
		{"1000000", "1"},
		{"1500000", "1.5"},
		{"100000", "0.1"},
		{"0", "0"},
		{"2500000", "2.5"},
		{"1000001", "1.000001"},
	}
	for _, c := range cases {
		var v int64
		for _, ch := range c[0] {
			v = v*10 + int64(ch-'0')
		}
		if got := formatGnot(v); got != c[1] {
			panic("formatGnot(" + c[0] + ") = " + got + ", want " + c[1])
		}
	}
}

func TestEscrowBalance(t *testing.T) {
	tasks = nil
	nextID = 0
	tasks = append(tasks, Task{ID: 0, Title: "a", Reward: 1000000, Status: StatusOpen})
	tasks = append(tasks, Task{ID: 1, Title: "b", Reward: 500000, Status: StatusClaimed})
	tasks = append(tasks, Task{ID: 2, Title: "c", Reward: 2000000, Status: StatusDone})
	tasks = append(tasks, Task{ID: 3, Title: "d", Reward: 300000, Status: StatusCancelled})
	// Only open + claimed + submitted count: 1000000 + 500000.
	if got := EscrowBalance(); got != 1500000 {
		panic("EscrowBalance = wrong value")
	}
	tasks = nil
	nextID = 0
}

func TestRenderAndGetters(t *testing.T) {
	tasks = nil
	nextID = 0
	if got := ListTasks(); got != "No tasks yet. Be the first to post one!" {
		panic("ListTasks empty case wrong: " + got)
	}
	if got := TaskCount(); got != 0 {
		panic("TaskCount should be 0")
	}
	tasks = append(tasks, Task{ID: 0, Title: "Paint the sign", Description: "Repaint it red", Reward: 1000000, Status: StatusOpen})
	tasks = append(tasks, Task{ID: 1, Title: "Sweep the floor", Reward: 500000, Status: StatusDone})
	nextID = 2
	if got := TaskCount(); got != 2 {
		panic("TaskCount should be 2")
	}
	if got := NextID(); got != 2 {
		panic("NextID should be 2")
	}
	if got := GetTask(0); !strings.Contains(got, "Paint the sign") || !strings.Contains(got, "1000000 ugnot") {
		panic("GetTask(0) wrong: " + got)
	}
	r := Render("")
	if !strings.Contains(r, "Tavern Board") || !strings.Contains(r, "Paint the sign") || !strings.Contains(r, "Sweep the floor") {
		panic("Render missing tasks")
	}
	if !strings.Contains(r, "Escrow locked: 1000000 ugnot") {
		panic("Render escrow line wrong")
	}
	tasks = nil
	nextID = 0
}
