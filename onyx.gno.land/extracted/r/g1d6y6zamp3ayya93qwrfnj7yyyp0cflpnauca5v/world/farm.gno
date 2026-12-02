package world

// Unexported operations are shared by the crossing entry points and deterministic
// VM tests. Only the crossing entry points obtain the caller and network time.
func claimFarm(owner address) {
	if farms[owner] != nil { panic("already claimed") }
	if total >= maxBalance { panic("farm limit reached") }
	farms[owner] = &farm{coins:20,seeds:6,cornSeeds:2,energy:100,satiety:100,hydration:100}
	total++
}

func requireFarm(owner address) *farm {
	f:=farms[owner]
	if f==nil { panic("claim a farm first") }
	return f
}

func checkPlot(i int) {
	if i<0 || i>=plotCount { panic("invalid plot") }
}

func plantCrop(f *farm, i int, now int64) {
	checkPlot(i)
	if f.seeds<1 || f.plots[i].ready!=0 { panic("plant unavailable") }
	f.seeds--
	f.plots[i]=plot{ready:now+45}
}

func waterCrop(f *farm, i int, now int64) {
	checkPlot(i)
	p:=&f.plots[i]
	if p.ready<=now || p.watered { panic("watering unavailable") }
	p.watered=true
	p.ready-=15
	if p.ready<now { p.ready=now }
}

func harvestCrop(f *farm, i int, now int64) {
	checkPlot(i)
	p:=f.plots[i]
	if p.ready==0 || p.ready>now { panic("not ready") }
	if f.wheat>maxBalance-2 { panic("inventory limit exceeded") }
	f.plots[i]=plot{}
	f.wheat+=2
}

func buySeed(f *farm) {
	if f.coins<4 { panic("not enough coin") }
	if f.seeds>=maxBalance { panic("inventory limit exceeded") }
	f.coins-=4
	f.seeds++
}

func sellWheat(f *farm) {
	if f.wheat<=0 { panic("no wheat") }
	if f.wheat>(maxBalance-f.coins-f.locked)/6 { panic("coin limit exceeded") }
	f.coins+=f.wheat*6
	f.wheat=0
}
