package world

import "strconv"

func clampNeed(n int) int { if n<0{return 0};if n>100{return 100};return n }
func work(f *farm) { f.energy=clampNeed(f.energy-3);f.satiety=clampNeed(f.satiety-1);f.hydration=clampNeed(f.hydration-2) }
func restore(f *farm,action string) string {
 switch action{
 case "rest": f.energy=clampNeed(f.energy+15)
 case "sleep": f.energy=clampNeed(f.energy+60)
 case "water": f.hydration=clampNeed(f.hydration+35)
 case "basicMeal": f.satiety=clampNeed(f.satiety+20)
 case "egg": if f.eggs<1{return "no egg"};if f.satiety==100{return "already full"};f.eggs--;f.satiety=clampNeed(f.satiety+30)
 case "milk": if f.milk<1{return "no milk"};if f.hydration==100&&f.satiety==100{return "already full"};f.milk--;f.hydration=clampNeed(f.hydration+40);f.satiety=clampNeed(f.satiety+10)
 default:return "invalid recovery"
 }
 return ""
}
func Recover(cur realm,action string){must(restore(requireFarm(caller(cur)),action))}
func Needs(owner address) string{
 f:=farms[owner];if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.energy)+","+strconv.Itoa(f.satiety)+","+strconv.Itoa(f.hydration)
}
