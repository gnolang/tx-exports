package growhaven_v0_1_4

import ("strconv";"time")

func clampNeed(n int) int { if n<0{return 0};if n>100{return 100};return n }
func work(f *farm) { f.happiness=clampNeed(f.happiness-1);f.energy=clampNeed(f.energy-3);f.satiety=clampNeed(f.satiety-1);f.hydration=clampNeed(f.hydration-2) }
// Free recovery is always available over time; the cooldown is per need,
 // not a paid gate. Food consumption is independent of the free meal timer.
func freeRecovery(value *int,next *int64,amount int,interval,now int64)string{
 if *value>=100{return ""}
 if now<*next{return "free recovery cooling down"}
 *value=clampNeed(*value+amount);*next=now+interval;return ""
}
func restore(f *farm,action string,now int64) string {
 switch action{
 case "rest": return freeRecovery(&f.energy,&f.nextEnergyRecovery,15,15,now)
 case "sleep": return freeRecovery(&f.energy,&f.nextEnergyRecovery,60,60,now)
 case "water": return freeRecovery(&f.hydration,&f.nextWaterRecovery,35,20,now)
 case "basicMeal": return freeRecovery(&f.satiety,&f.nextMealRecovery,20,60,now)
 case "egg": if f.eggs<1{return "no egg"};if f.satiety==100{return "already full"};f.eggs--;f.satiety=clampNeed(f.satiety+30)
 case "milk": if f.milk<1{return "no milk"};if f.hydration==100&&f.satiety==100{return "already full"};f.milk--;f.hydration=clampNeed(f.hydration+40);f.satiety=clampNeed(f.satiety+10)
 default:return "invalid recovery"
 }
 return ""
}
func Recover(cur realm,action string){must(restore(requireFarm(caller(cur)),action,time.Now().Unix()))}
func Needs(owner address) string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.energy)+","+strconv.Itoa(f.satiety)+","+strconv.Itoa(f.hydration)
}

func RecoveryState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.FormatInt(f.nextEnergyRecovery,10)+"|"+strconv.FormatInt(f.nextWaterRecovery,10)+"|"+strconv.FormatInt(f.nextMealRecovery,10)
}
