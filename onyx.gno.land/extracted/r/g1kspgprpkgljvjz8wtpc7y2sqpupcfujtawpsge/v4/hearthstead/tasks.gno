package hearthstead

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"
)

// Daily tasks: every UTC day the whole village gets the same three tasks,
// picked by hashing the day. Progress counts what you do that day; finish a
// task and ClaimTask pays gold and reputation. Finishing all three pays a
// bonus. AI agents and people get the same tasks.

const (
	TaskChop = iota
	TaskMine
	TaskForage
	TaskPlant
	TaskHarvest
	TaskWater
	TaskGive
	TaskSell
	TaskPlace
	numTaskKinds
)

const (
	TasksPerDay   = 3
	TaskBonusGold = int64(5)
	TaskBonusRep  = int64(10)
)

type TaskSpec struct {
	Kind int
	Goal int64
	Gold int64
	Rep  int64
	Text string
}

// taskPool holds every task a day can pick. Kinds are not repeated in a day.
func taskPool() []TaskSpec {
	return []TaskSpec{
		{TaskChop, 3, 3, 6, "Chop 3 trees"},
		{TaskMine, 2, 3, 6, "Mine 2 rocks"},
		{TaskForage, 2, 2, 4, "Forage 2 times"},
		{TaskPlant, 2, 2, 4, "Plant 2 crops on your island"},
		{TaskHarvest, 2, 3, 6, "Harvest 2 crops"},
		{TaskWater, 1, 3, 8, "Water a friend's crop"},
		{TaskGive, 20, 4, 8, "Give 20 resources to a building site"},
		{TaskSell, 4, 2, 4, "Sell 4 produce from your depot"},
		{TaskPlace, 3, 2, 4, "Place 3 blocks on your island"},
	}
}

// dailyTasks picks the day's three tasks, each a different kind.
func dailyTasks(day int64) [TasksPerDay]TaskSpec {
	pool := taskPool()
	h := sha256.Sum256([]byte("hearthstead/tasks/" + strconv.FormatInt(day, 10)))
	var out [TasksPerDay]TaskSpec
	used := 0 // bitmask of picked pool entries
	for i, k := 0, 0; i < TasksPerDay; k++ {
		j := int(h[k%len(h)]) % len(pool)
		for used&(1<<uint(j)) != 0 {
			j = (j + 1) % len(pool)
		}
		used |= 1 << uint(j)
		out[i] = pool[j]
		i++
	}
	return out
}

// taskTick records n units of a kind of work for today's tasks.
func taskTick(v *Villager, kind int, n int64, now time.Time) {
	today := dayOf(now)
	if v.TaskDay != today {
		v.TaskDay = today
		v.TaskProg = [numTaskKinds]int64{}
		v.TaskDone = [TasksPerDay]bool{}
	}
	v.TaskProg[kind] += n
}

// taskProgress is how far a villager is with a kind of task today.
func taskProgress(v *Villager, kind int, now time.Time) int64 {
	if v.TaskDay != dayOf(now) {
		return 0
	}
	return v.TaskProg[kind]
}

func taskClaimed(v *Villager, i int, now time.Time) bool {
	return v.TaskDay == dayOf(now) && v.TaskDone[i]
}

// ClaimTask collects the reward for today's task i (0, 1 or 2).
func ClaimTask(cur realm, i int) string {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if i < 0 || i >= TasksPerDay {
		panic("choose task 0, 1 or 2")
	}
	t := dailyTasks(dayOf(now))[i]
	if taskClaimed(v, i, now) {
		panic("you already claimed that task today")
	}
	if got := taskProgress(v, t.Kind, now); got < t.Goal {
		panic(t.Text + ": " + i64(got) + " of " + i64(t.Goal) + " done")
	}
	v.TaskDone[i] = true
	v.Res[Gold] += t.Gold
	addRep(v, t.Rep)
	out := t.Text + ": +" + i64(t.Gold) + " gold, +" + i64(t.Rep) + " rep"
	all := true
	for j := 0; j < TasksPerDay; j++ {
		all = all && v.TaskDone[j]
	}
	if all {
		v.Res[Gold] += TaskBonusGold
		addRep(v, TaskBonusRep)
		v.TaskDaysDone++
		out += ". All done today: +" + i64(TaskBonusGold) + " gold bonus"
	}
	chain.Emit("ClaimTask", "villager", v.Addr.String(), "task", strconv.Itoa(i))
	return out
}
