package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
)

// Typed products reuse canonical stock, jobs, capacity and market settlement.
// Fixed catalog prevents unbounded item keys. No new NPC Coin minting until
// recipe input costs and demand are balanced.
var kitchenItems = [22]string{"water","pancake","omelette","tomatoSoup","cabbageRolls","carrotSoup","gardenSalad","stuffedPepper","pumpkinPie","cornSoup","pizza","sandwich","mineralWater","freshMilk","carrotJuice","tomatoJuice","vegetableSmoothie","pumpkinMilkshake","cornMilk","herbalTea","coffeeDrink","honeyDrink"}

type kitchenRecipe struct {
 duration int64
 inputs [4]string
 satiety,hydration,energy,happiness int
}
func kitchenItemIndex(item string) int {
 for i:=0;i<len(kitchenItems);i++ {if kitchenItems[i]==item{return i}}
 return -1
}
func kitchenRecipeFor(item string) kitchenRecipe {
 switch item {
 case "pancake":return kitchenRecipe{60,[4]string{"wheat","eggs","milk"},35,5,10,3}
 case "omelette":return kitchenRecipe{55,[4]string{"eggs","bellPepper"},30,0,8,2}
 case "tomatoSoup":return kitchenRecipe{65,[4]string{"tomato","milk"},30,25,5,2}
 case "cabbageRolls":return kitchenRecipe{65,[4]string{"cabbage","wheat"},35,0,8,2}
 case "carrotSoup":return kitchenRecipe{65,[4]string{"carrot","milk"},30,25,5,2}
 case "gardenSalad":return kitchenRecipe{45,[4]string{"lettuce","tomato","carrot"},30,10,5,2}
 case "stuffedPepper":return kitchenRecipe{65,[4]string{"bellPepper","corn"},35,0,8,2}
 case "pumpkinPie":return kitchenRecipe{80,[4]string{"pumpkin","wheat","eggs"},40,0,12,4}
 case "cornSoup":return kitchenRecipe{65,[4]string{"corn","milk"},30,25,5,2}
 case "pizza":return kitchenRecipe{90,[4]string{"wheat","tomato","bellPepper","milk"},45,0,12,4}
 case "sandwich":return kitchenRecipe{45,[4]string{"bread","lettuce","eggs"},40,0,10,2}
 case "mineralWater":return kitchenRecipe{20,[4]string{"water"},0,35,0,0}
 case "freshMilk":return kitchenRecipe{20,[4]string{"milk"},10,35,5,1}
 case "carrotJuice":return kitchenRecipe{35,[4]string{"carrot","water"},5,35,5,2}
 case "tomatoJuice":return kitchenRecipe{35,[4]string{"tomato","water"},5,35,5,2}
 case "vegetableSmoothie":return kitchenRecipe{45,[4]string{"lettuce","carrot","tomato"},15,30,8,2}
 case "pumpkinMilkshake":return kitchenRecipe{45,[4]string{"pumpkin","milk"},15,30,10,3}
 case "cornMilk":return kitchenRecipe{40,[4]string{"corn","milk"},15,30,8,2}
 case "herbalTea":return kitchenRecipe{35,[4]string{"herbal","water"},0,35,5,5}
 case "coffeeDrink":return kitchenRecipe{45,[4]string{"coffee","water"},0,20,20,3}
 case "honeyDrink":return kitchenRecipe{35,[4]string{"honey","water"},8,35,10,5}
 }
 return kitchenRecipe{}
}
func kitchenInputsAvailable(f *farm,r kitchenRecipe,count int) bool {
 if r.duration<=0||count<1||count>maxBusinessBatch{return false}
 for i:=0;i<len(r.inputs);i++ {
  item:=r.inputs[i]
  if item==""{continue}
  n:=stock(f,item)
  if n==nil||*n<count{return false}
 }
 return true
}
func startKitchenRecipe(f *farm,slot int,item string,r kitchenRecipe,now int64) string {
 if !licensed(f,"Chef")||slot<0||slot>=facility(f,"Chef")||f.chefJobs[slot]!=0||!kitchenInputsAvailable(f,r,1){return "meal unavailable"}
 if e:=secondaryFee(f,"Chef",slot);e!=""{return e}
 for i:=0;i<len(r.inputs);i++ {
  if r.inputs[i]!=""{n:=stock(f,r.inputs[i]);*n--}
 }
 f.chefRecipes[slot]=item
 f.chefJobs[slot]=now+estateSlotDuration(f,"Chef",slot,chefWorkDuration(f,item,r.duration))
 work(f)
 return ""
}
// The same needs effects are used by inventory consumption and Cafe dine-in.
func applyMealNeeds(f *farm,item string)string{
 r:=kitchenRecipeFor(item)
 switch item{
 case "breakfast":r=kitchenRecipe{duration:1,satiety:35,hydration:15}
 case "bread":r=kitchenRecipe{duration:1,satiety:30}
 case "soup":r=kitchenRecipe{duration:1,satiety:40,hydration:30}
 }
 if r.duration==0{return "invalid food"}
 if (r.satiety==0||f.satiety>=100)&&(r.hydration==0||f.hydration>=100)&&(r.energy==0||f.energy>=100)&&(r.happiness==0||f.happiness>=100){return "needs already full"}
 f.satiety=clampNeed(f.satiety+r.satiety)
 f.hydration=clampNeed(f.hydration+r.hydration)
 f.energy=clampNeed(f.energy+r.energy)
 f.happiness=clampNeed(f.happiness+r.happiness)
 return ""
}
func consumeKitchenProduct(f *farm,item string)string{
 if kitchenRecipeFor(item).duration==0{return "invalid food"}
 return consumeFood(f,item)
}

// Water for recipes is distinct from the player's free hydration recovery and
// the watering can. A bounded gather action, no NPC sale or automatic accrual.
func gatherKitchenWater(f *farm,now int64) string {
 if now<f.nextKitchenWater||!canStore(f,1){return "water unavailable"}
 f.kitchenGoods[0]++
 f.nextKitchenWater=now+60
 return ""
}
func GatherKitchenWater(cur realm){must(gatherKitchenWater(requireFarm(caller(cur)),time.Now().Unix()))}

// Additive versioned reads; the legacy ItemCatalog and FarmOverview stay stable.
// v2|item|Chef|true|seconds|ingredient,qty;...|outputQty|satiety,hydration,energy,happiness
func KitchenRecipeTerms(item string) string {
 r:=kitchenRecipeFor(item)
 if r.duration==0{return "invalid"}
 inputs:=""
 for i:=0;i<len(r.inputs);i++ {
  if r.inputs[i]==""{continue}
  if inputs!=""{inputs+=";"}
  inputs+=r.inputs[i]+",1"
 }
 return "v2|"+item+"|Chef|true|"+strconv.FormatInt(r.duration,10)+"|"+inputs+"|1|"+strconv.Itoa(r.satiety)+","+strconv.Itoa(r.hydration)+","+strconv.Itoa(r.energy)+","+strconv.Itoa(r.happiness)
}
func KitchenCatalog() string {
 out:="v1"
 for i:=0;i<len(kitchenItems);i++{out+="|"+kitchenItems[i]+",0,0,true"}
 return out
}
func KitchenInventory(owner address) string {
 f:=farms.get(owner)
 if f==nil{return "unclaimed"}
 out:="v1|"+strconv.FormatInt(f.nextKitchenWater,10)
 for i:=0;i<len(kitchenItems);i++{out+="|"+kitchenItems[i]+","+strconv.Itoa(f.kitchenGoods[i])}
 return out
}

// One optional equipment charge per meal. Basic equipment always remains usable.
func chefToolFor(item string)string{
 switch item{
 case "gardenSalad","sandwich","omelette":return "chefKnife"
 case "soup","tomatoSoup","carrotSoup","cornSoup","cabbageRolls","stuffedPepper","cornMilk","herbalTea":return "cookingPot"
 case "bread","breakfast","pancake","pumpkinPie","pizza":return "oven"
 case "carrotJuice","tomatoJuice","vegetableSmoothie","pumpkinMilkshake","honeyDrink":return "blender"
 case "coffeeDrink":return "coffeeMachine"
 }
 return ""
}
func chefWorkDuration(f *farm,item string,base int64)int64{
 n:=workDuration(f,base)
 if useFarmTool(f,chefToolFor(item)){n-=5;if n<10{n=10}}
 return n
}
func ChefEquipmentTerms(item string)string{
 if cafeItemIndex(item)<0{return "invalid"}
 return "v1|"+item+"|"+chefToolFor(item)+"|5"
}
