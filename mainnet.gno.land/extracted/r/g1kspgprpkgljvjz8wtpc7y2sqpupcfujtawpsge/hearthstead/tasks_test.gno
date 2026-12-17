package hearthstead

import (
	"testing"
	"time"
)

func TestDailyTasksAreDistinctAndFixedPerDay(t *testing.T) {
	for day := int64(0); day < 50; day++ {
		ts := dailyTasks(day)
		seen := map[int]bool{}
		for _, x := range ts {
			if seen[x.Kind] {
				t.Fatalf("day %d repeats a task kind", day)
			}
			seen[x.Kind] = true
		}
		if dailyTasks(day) != ts {
			t.Fatal("tasks must be the same for the whole day")
		}
	}
}

func TestClaimTaskPaysOnceAndBonusForAll(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	now := time.Now()
	ts := dailyTasks(dayOf(now))

	mustAbort(t, "0 of", func() { ClaimTask(cross(cur), 0) })
	mustAbort(t, "choose task", func() { ClaimTask(cross(cur), 3) })

	gold, rep := v.Res[Gold], v.Rep
	for i, x := range ts {
		taskTick(v, x.Kind, x.Goal, now)
		out := ClaimTask(cross(cur), i)
		mustHave(t, out, x.Text)
		gold += x.Gold
		rep += x.Rep
	}
	gold += TaskBonusGold
	rep += TaskBonusRep
	eq(t, "gold after all tasks", v.Res[Gold], gold)
	eq(t, "rep after all tasks", v.Rep, rep)
	eq(t, "days with all tasks done", v.TaskDaysDone, 1)
	mustAbort(t, "already claimed", func() { ClaimTask(cross(cur), 0) })

	// A new day starts fresh.
	skip(24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	later := time.Now()
	if taskProgress(v, ts[0].Kind, later) != 0 || taskClaimed(v, 0, later) {
		t.Fatal("tasks should reset at the next UTC day")
	}
	noNegatives(t)
}

func TestActionsCountTowardTasks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	Forage(cross(cur))
	Forage(cross(cur))
	eq(t, "forages counted", taskProgress(villagers[alice], TaskForage, time.Now()), 2)

	out := Render("api/live/alice")
	mustHave(t, out, `"tasks":[{"text":`, `"taskGot":[`, `"taskDone":[false,false,false]`, `"leaders":[{"name":"Alice"`, `"ai":false`)
	mustHave(t, Render("v/alice"), "Today's tasks")
}
