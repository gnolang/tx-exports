package world

import ("strconv"; "time")

// Scores are earned only by successful realm actions. The board is bounded.
const weekSeconds int64 = 604800
const scoreLimit = 10000
type rank struct { owner address; points int }
var boardWeek int64 = -1
var board [3][10]rank
var pairWeek=make(map[string]int64)

func epoch(now int64) int64 { return now/weekSeconds }
func award(owner address,kind,points int,now int64) {
 f:=farms[owner]
 if f==nil||kind<0||kind>2||points<1{return}
 week:=epoch(now)
 if boardWeek!=week { board=[3][10]rank{};boardWeek=week }
 if f.scoreWeek!=week { f.scoreWeek=week;f.scores=[3]int{} }
 if points>scoreLimit-f.scores[kind]{points=scoreLimit-f.scores[kind]}
 if points==0{return}
 f.scores[kind]+=points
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
 a,b:=string(buyer),string(seller)
 if a>b { a,b=b,a }
 key:=a+"|"+b
 week:=epoch(now)+1
 if pairWeek[key]==week{return}
 pairWeek[key]=week
 award(buyer,2,1,now);award(seller,2,1,now)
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
 f:=farms[owner];if f==nil{return "unclaimed"}
 week:=epoch(time.Now().Unix())
 if f.scoreWeek!=week{return "v1|"+strconv.FormatInt(week,10)+"|0,0,0"}
 return "v1|"+strconv.FormatInt(week,10)+"|"+strconv.Itoa(f.scores[0])+","+strconv.Itoa(f.scores[1])+","+strconv.Itoa(f.scores[2])
}
