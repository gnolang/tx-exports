package growhaven_v0_1_5_5

import ("strconv"; "time")

// Scores are earned only by successful realm actions. The board is bounded.
const weekSeconds int64 = 604800
const scoreLimit = 10000
type rank struct { owner address; points int }
var boardWeek int64 = -1
var board [3][10]rank

func epoch(now int64) int64 { return now/weekSeconds }

// Finalize a completed weekly board exactly once. Each category's first-ranked
// player earns a permanent nonmonetary achievement, never Coin or an asset.
// An empty intervening week has no winner. No background scheduler is needed.
func finalizeBoard(now int64){
 week:=epoch(now)
 if boardWeek>=week{return}
 if boardWeek>=0{
  for kind:=0;kind<3;kind++{
   r:=board[kind][0]
   if r.points>0{f:=farms.get(r.owner);if f!=nil{f.achievements|=1<<(7+kind)}}
  }
 }
 board=[3][10]rank{};boardWeek=week
}

// Anyone may finalize an elapsed week; caller cannot choose its winner or time.
func FinalizeLeaderboard(cur realm){_=caller(cur);now:=time.Now().Unix();finalizeBoard(now);finalizeRankWeeks(now)}
func award(owner address,kind,points int,now int64) {
 awardFarm(owner,farms.get(owner),kind,points,now)
}
func awardFarm(owner address,f *farm,kind,points int,now int64){
 if f==nil||kind<0||kind>2||points<1{return}
 f.achievements|=1<<kind
 week:=epoch(now)
 finalizeBoard(now)
 if f.scoreWeek!=week { f.scoreWeek=week;f.scores=[3]int{} }
 if points>scoreLimit-f.scores[kind]{points=scoreLimit-f.scores[kind]}
 if points==0{return}
 f.scores[kind]+=points
 setRankV013(f,kind,week,int64(f.scores[kind]))
 // Remove the old rank, then insert only if it qualifies.
 for i:=0;i<10;i++ {
  if board[kind][i].owner==owner {
   for j:=i;j<9;j++{board[kind][j]=board[kind][j+1]}
   board[kind][9]=rank{}
   break
  }
 }
 for i:=0;i<10;i++{
  if f.scores[kind]>board[kind][i].points{
   for j:=9;j>i;j--{board[kind][j]=board[kind][j-1]}
   board[kind][i]=rank{owner:owner,points:f.scores[kind]}
   break
  }
 }
}
func scoreTrade(buyer,seller address,now int64){
 scoreTradeWithFarms(buyer,seller,farms.get(buyer),farms.get(seller),now)
}
// Settlement already has validated participant records. Reuse them rather
// than traversing the global farm tree again for peer and rank updates.
func scoreTradeWithFarms(buyer,seller address,a,b *farm,now int64){
 if buyer==seller||a==nil||b==nil{return}
 week:=epoch(now)+1
 if a.tradeWeek!=week{a.tradeWeek=week;a.tradePeers=[10]address{};a.tradePeerCount=0}
 if b.tradeWeek!=week{b.tradeWeek=week;b.tradePeers=[10]address{};b.tradePeerCount=0}
 if a.tradePeerCount>=10||b.tradePeerCount>=10{return}
 for i:=0;i<a.tradePeerCount;i++{if a.tradePeers[i]==seller{return}}
 for i:=0;i<b.tradePeerCount;i++{if b.tradePeers[i]==buyer{return}}
 a.tradePeers[a.tradePeerCount]=seller;a.tradePeerCount++
 b.tradePeers[b.tradePeerCount]=buyer;b.tradePeerCount++
 awardFarm(buyer,a,2,1,now);awardFarm(seller,b,2,1,now)
}
func scoreKind(category string) int {
 switch category {case "Farmer":return 0;case "Rancher":return 1;case "Community":return 2}
 return -1
}
func leaderboard(category string,now int64) string{
 k:=scoreKind(category);if k<0{return "invalid"}
 week:=epoch(now)
 result:="v1|"+strconv.FormatInt(week,10)
 if boardWeek!=week{return result}
 for i:=0;i<10;i++{r:=board[k][i];if r.points>0{result+="|"+string(r.owner)+","+strconv.Itoa(r.points)}}
 return result
}
func Leaderboard(category string) string { return leaderboard(category,time.Now().Unix()) }
func Scores(owner address) string {
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 week:=epoch(time.Now().Unix())
 if f.scoreWeek!=week{return "v1|"+strconv.FormatInt(week,10)+"|0,0,0"}
 return "v1|"+strconv.FormatInt(week,10)+"|"+strconv.Itoa(f.scores[0])+","+strconv.Itoa(f.scores[1])+","+strconv.Itoa(f.scores[2])
}
