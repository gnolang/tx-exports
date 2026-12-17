package hearthstead

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

var StartBundle = Bundle{Wood: 30, Stone: 15, Food: 30, Gold: 5}

const (
	UgnotPerGold  int64 = 20000 // 1 GNOT = 50 gold
	MaxGoldBuy    int64 = 5000
	TravelPerTile       = 2 * time.Minute
	MaxTravel           = 40 // tiles per trip
	MaxEnergy           = staminaMax // stamina before upgrades
)

type Villager struct {
	Addr          address
	Name          string
	Look          Look
	X, Y          int // where the villager stands (or is walking to)
	FromX         int // where the last trip started, for drawing the walk
	FromY         int
	ArriveAt      time.Time
	Res           Bundle
	Iron          int64
	Parts         [numParts]int64
	Tools         [numToolKinds]int // 0=none, 1=wooden, 2=stone, 3=iron, 4=golden
	ExtraPlots    int               // 0..2 (+2 max crop plots each)
	ExtraEnergy   int               // 0..2 (+1 daily energy each)
	TreesChopped  int64
	Saplings      int64 // saplings in your bag, ready to plant
	Skill         [numSkills]int64 // experience in strength, endurance, agility
	FedDay        int64            // UTC day Kcal and Protein count
	Kcal          int64
	Protein       int64
	Gear          int64          // clothes and armour you own, one bit per gearSpecs entry
	Worn          [numSlots]int  // gear worn on head, body, feet (index+1, 0 = nothing)
	SparDay       int64
	Spars         int
	SparWins      int64
	RocksMined    int64
	Rep           int64 // reputation from helping the town
	Given         Bundle
	Job           int // current job, or noJob
	JobStart      time.Time
	JobEnd        time.Time
	JobHungry     bool // the job started on a hungry day
	JobFestival   bool // the job started during an active festival
	Joined        time.Time
	JoinedIdx     int   // index in joinOrder, for O(1) tie-breaking
	Carved        []int // building IDs where this villager's name is carved
	EnergyDay     int64 // UTC day of last Forage
	EnergyUsed    int   // Forage calls used on EnergyDay
	Forages       int64 // instant forages completed
	WaterDay      int64 // UTC day of last rewarded neighbor watering
	WaterRewarded int   // rewarded neighbor waterings used on WaterDay
	Harvests      int64 // crop plots harvested
	LastSaid      string
	LastSaidAt    time.Time
	LastMove      time.Time // when Walk last moved this villager
	OnIsle        address   // whose island you stand on; empty in the valley
	IX, IY        int       // where you stand on that island
	ChestDay      int64     // UTC day the daily chest was last opened
	ChestStreak   int       // consecutive days opened (1..7, then again)
	LastChest     string    // what the last chest gave
	Stamina       int       // stamina at StaminaAt
	StaminaAt     time.Time // zero means full
	SleptAt       time.Time // last Sleep at camp
	DrankAt       time.Time // last Drink at water or a well
	MerchantSeen  int64     // season index of last Wandering Merchant deal (-1 = none)
	Jobs          int64     // jobs completed
	TavernDays    int64
	TaskDay       int64               // UTC day TaskProg counts
	TaskProg      [numTaskKinds]int64 // work done today, per task kind
	TaskDone      [TasksPerDay]bool   // today's tasks already claimed
	TaskDaysDone  int64               // days with all tasks finished
	Agent         bool                // played by an AI agent
}

const noJob = -1

const (
	chunkShift = 4
	chunkSize  = 1 << chunkShift
	chunkCols  = Span >> chunkShift
	numChunks  = chunkCols * (Span >> chunkShift)
	maxLeaders = 10
)

func chunkOf(x, y int) int {
	return (y>>chunkShift)*chunkCols + (x >> chunkShift)
}

var (
	villagers      = map[address]*Villager{}
	byName         = map[string]address{} // lower-case name -> address
	joinOrder      []address
	chunkVillagers = map[int][]address{}
	walkers        []address
	topBoard       []address // cached top maxLeaders villagers by reputation
	ugnotIn        int64
)

func addVillagerToChunk(a address, c int) {
	chunkVillagers[c] = append(chunkVillagers[c], a)
}

func removeVillagerFromChunk(a address, c int) {
	list := chunkVillagers[c]
	for i, x := range list {
		if x == a {
			list[i] = list[len(list)-1]
			if len(list) == 1 {
				delete(chunkVillagers, c)
			} else {
				chunkVillagers[c] = list[:len(list)-1]
			}
			return
		}
	}
}

func trackWalker(a address) {
	for _, x := range walkers {
		if x == a {
			return
		}
	}
	walkers = append(walkers, a)
}

func pruneWalkers(now time.Time) {
	keep := walkers[:0]
	for _, a := range walkers {
		if v, ok := villagers[a]; ok && v.walking(now) {
			keep = append(keep, a)
		}
	}
	walkers = keep
}

func beats(a, b *Villager) bool {
	if a.Rep != b.Rep {
		return a.Rep > b.Rep
	}
	return a.JoinedIdx < b.JoinedIdx
}

func updateTopBoard(v *Villager) {
	idx := -1
	for i, a := range topBoard {
		if a == v.Addr {
			idx = i
			break
		}
	}
	if idx < 0 {
		if len(topBoard) < maxLeaders {
			topBoard = append(topBoard, v.Addr)
			idx = len(topBoard) - 1
		} else {
			last := villagers[topBoard[maxLeaders-1]]
			if !beats(v, last) {
				return
			}
			topBoard[maxLeaders-1] = v.Addr
			idx = maxLeaders - 1
		}
	}
	for idx > 0 && beats(v, villagers[topBoard[idx-1]]) {
		topBoard[idx], topBoard[idx-1] = topBoard[idx-1], topBoard[idx]
		idx--
	}
}

func addRep(v *Villager, amount int64) {
	if amount <= 0 {
		return
	}
	v.Rep += amount
	updateTopBoard(v)
}

// indexVillager registers a villager in all spatial and leaderboard indices.
func indexVillager(v *Villager) {
	v.JoinedIdx = len(joinOrder)
	villagers[v.Addr] = v
	byName[lowerStr(v.Name)] = v.Addr
	joinOrder = append(joinOrder, v.Addr)
	addVillagerToChunk(v.Addr, chunkOf(v.X, v.Y))
	updateTopBoard(v)
}

func mustVillager(a address) *Villager {
	v, ok := villagers[a]
	if !ok {
		panic("you are not a villager yet: call Join first")
	}
	return v
}

func (v *Villager) walking(now time.Time) bool { return now.Before(v.ArriveAt) }

func (v *Villager) maxEnergy() int { return v.staminaCap() }

func (v *Villager) energyLeft(now time.Time) int { return v.staminaNow(now) }

// Ranks by reputation.
var rankNames = []string{"Peasant", "Builder", "Mason", "Elder"}
var rankRep = []int64{0, 50, 200, 600}

func rankOf(rep int64) string {
	r := 0
	for i, need := range rankRep {
		if rep >= need {
			r = i
		}
	}
	return rankNames[r]
}

// validName accepts 3-16 characters: letters, digits, '_' and '-'.
func validName(s string) bool {
	if len(s) < 3 || len(s) > 16 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z') || ('0' <= c && c <= '9') || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// Join makes the caller a villager under a unique name, standing on a free
// patch of grass near the middle of the world.
func Join(cur realm, name string) {
	notPaused()
	who := realCaller()
	if _, isVillager := villagers[who]; !isVillager {
		releaseKey(who) // signing a Join proves this address is a person, not someone's key
	}
	now := time.Now()
	rollDay(now)
	if _, ok := villagers[who]; ok {
		panic("you already live in Hearthstead")
	}
	if !validName(name) {
		panic("name must be 3-16 letters, digits, _ or -")
	}
	k := lowerStr(name)
	if _, taken := byName[k]; taken {
		panic("that name is taken")
	}
	x, y := spawnPoint(len(joinOrder))
	v := &Villager{Addr: who, Name: name, Look: defaultLook(len(joinOrder)), X: x, Y: y, FromX: x, FromY: y, Res: StartBundle, Job: noJob, Joined: now, MerchantSeen: -1, LastMove: now}
	indexVillager(v)
	logEvent(name + " arrived at " + coordName(x, y))
	chain.Emit("Join", "villager", who.String(), "name", name)
}

// Travel walks to (x, y). It takes TravelPerTile per tile, and you cannot
// work or travel again until you arrive.
func Travel(cur realm, x, y int) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	pruneWalkers(now)
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	t := terrainAt(x, y)
	_, bridge := builtAt[key(x, y)]
	if worldSolidAt(x, y) {
		panic("a block stands in the way")
	}
	if !walkable(t) && !(bridge && buildingAt(x, y).Kind == Bridge) && !worldBridgeAt(x, y) {
		panic("you cannot stand on " + terrainNames[t])
	}
	d := dist(v.X, v.Y, x, y)
	if d == 0 {
		panic("you are already there")
	}
	if d > MaxTravel {
		panic("too far: at most " + strconv.Itoa(MaxTravel) + " tiles per trip")
	}
	oldC, newC := chunkOf(v.X, v.Y), chunkOf(x, y)
	v.FromX, v.FromY = v.X, v.Y
	v.X, v.Y = x, y
	v.ArriveAt = now.Add(time.Duration(d) * TravelPerTile)
	if oldC != newC {
		removeVillagerFromChunk(v.Addr, oldC)
		addVillagerToChunk(v.Addr, newC)
	}
	trackWalker(v.Addr)
	chain.Emit("Travel", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

func buildingAt(x, y int) *Building {
	id, ok := builtAt[key(x, y)]
	if !ok {
		return nil
	}
	return buildings[id-1]
}

// BuyGold turns the GNOT sent with the call into gold at 1 GNOT = 50 gold.
func BuyGold(cur realm) {
	runtime.AssertOriginCall()
	buyGold(mustVillager(payer()), unsafe.OriginSend())
}

func buyGold(v *Villager, sent chain.Coins) {
	for _, c := range sent {
		if c.Denom != "ugnot" {
			panic("only ugnot is accepted")
		}
	}
	amount := sent.AmountOf("ugnot")
	if amount <= 0 {
		panic("send some ugnot with the call")
	}
	if amount%UgnotPerGold != 0 {
		panic("send a multiple of " + i64(UgnotPerGold) + "ugnot")
	}
	n := amount / UgnotPerGold
	if n > MaxGoldBuy {
		panic("at most " + i64(MaxGoldBuy) + " gold per purchase")
	}
	ugnotIn += amount
	v.Res[Gold] += n
	chain.Emit("BuyGold", "villager", v.Addr.String(), "gold", i64(n))
}

// StartJob sends the caller to work where they stand: "woodcutting" by a
// forest, "quarrying" by a mountain, "farming" on open land, "fishing" by the
// water, or "trading" anywhere.
func StartJob(cur realm, job string) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	j, ok := jobByName(job)
	if !ok {
		panic("unknown job: choose woodcutting, quarrying, farming, fishing or trading")
	}
	if v.Job != noJob {
		panic("you are already " + jobs[v.Job].Verb + "; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if why := cannotWorkHere(j, v.X, v.Y); why != "" {
		panic(why)
	}
	v.Job, v.JobStart, v.JobEnd = j.ID, now, now.Add(j.Time)
	v.JobHungry = isHungry(now)
	v.JobFestival = festivalActive(now)
	chain.Emit("StartJob", "villager", v.Addr.String(), "job", j.Name)
}

// Collect gathers the result of a finished job.
func Collect(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	collectJob(v, now)
}

func collectJob(v *Villager, now time.Time) {
	if v.Job == noJob {
		panic("you have no job running")
	}
	if now.Before(v.JobEnd) {
		panic("not done yet: " + dur(v.JobEnd.Sub(now)) + " left")
	}
	j := jobs[v.Job]
	_, _, lm := scan3x3(v.X, v.Y)
	bp := boostPctWithLM(j.ID, v.X, v.Y, lm) + toolBoostForJob(v, j.ID)
	n := j.Base * (100 + bp) / 100
	n = n * seasonPct(j.ID, v.JobStart) / 100
	if v.JobFestival {
		n = n * 125 / 100
	}
	if v.JobHungry {
		n = n * 80 / 100
	}
	if n < 1 {
		n = 1
	}
	v.Res[j.Gives] += n
	if j.ID == Quarrying {
		ironGain := int64(4 + 2*v.Tools[ToolPickaxe])
		if lm&(1<<uint(LGoldVein)) != 0 {
			ironGain += 2
			v.Res[Gold] += 2
		}
		v.Iron += ironGain
	}
	v.Jobs++
	v.Job = noJob
	v.JobFestival = false
	chain.Emit("Collect", "villager", v.Addr.String(), "job", j.Name, "amount", strconv.FormatInt(n, 10))
}

// CollectAndStart collects a finished job and immediately starts the next job
// in a single transaction, cutting player gas fees in half.
func CollectAndStart(cur realm, job string) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	collectJob(v, now)
	j, ok := jobByName(job)
	if !ok {
		panic("unknown job: choose woodcutting, quarrying, farming, fishing or trading")
	}
	if why := cannotWorkHere(j, v.X, v.Y); why != "" {
		panic(why)
	}
	v.Job, v.JobStart, v.JobEnd = j.ID, now, now.Add(j.Time)
	v.JobHungry = isHungry(now)
	v.JobFestival = festivalActive(now)
	chain.Emit("StartJob", "villager", v.Addr.String(), "job", j.Name)
}

// Forage gathers a quick instant yield from the land where you stand, spending
// 1 of your MaxEnergy daily actions. Uses a single 3x3 scan for minimal gas.
func Forage(cur realm) (string, int64) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	spendStamina(v, ForageStamina, now)
	jid, r, n, lm := forageInfo(v.X, v.Y, now, isHungry(now))
	v.Res[r] += n
	if jid == Quarrying && lm&(1<<uint(LGoldVein)) != 0 {
		v.Res[Gold]++
	}
	v.Forages++
	gainXP(v, SkillAgi, 2)
	taskTick(v, TaskForage, 1, now)
	chain.Emit("Forage", "villager", v.Addr.String(), "resource", resNames[r], "amount", i64(n))
	return resNames[r], n
}

// GetVillager returns a copy of a villager, for other realms and tests.
func GetVillager(a address) (Villager, bool) {
	v, ok := villagers[a]
	if !ok {
		return Villager{}, false
	}
	return *v, true
}
