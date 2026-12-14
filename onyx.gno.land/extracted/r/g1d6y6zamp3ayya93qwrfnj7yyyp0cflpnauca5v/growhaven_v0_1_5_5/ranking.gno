package growhaven_v0_1_5_5

import ("strconv";"time";"gno.land/p/nt/avl/v0")

// Order-statistic AVL: score descending, owner ascending. Subtree sizes
// permit exact rank even when a score falls. Only one entry per farm/category.
type rankKeyV013 struct{owner address;points int64}
type rankNodeV013 struct{key rankKeyV013;left,right *rankNodeV013;height,size int}
type rankEntryV013 struct{active bool;week,points int64}
type rankBoardV013 struct{active bool;week int64;root *rankNodeV013}
const rankCategoryCountV013=9
var rankedBoards [rankCategoryCountV013]rankBoardV013
var rankedHistory avl.Tree
var rankedWinnerCount avl.Tree
func rankNow()int64{return time.Now().Unix()}
func rankLessV013(a,b rankKeyV013)bool{
 if a.points!=b.points{return a.points>b.points}
 return string(a.owner)<string(b.owner)
}
func rankEqualV013(a,b rankKeyV013)bool{return a.owner==b.owner&&a.points==b.points}
func rankHeightV013(n *rankNodeV013)int{if n==nil{return 0};return n.height}
func rankSizeV013(n *rankNodeV013)int{if n==nil{return 0};return n.size}
func rankFixV013(n *rankNodeV013){
 h:=rankHeightV013(n.left);if rankHeightV013(n.right)>h{h=rankHeightV013(n.right)}
 n.height=h+1;n.size=1+rankSizeV013(n.left)+rankSizeV013(n.right)
}
func rankRotateLeftV013(n *rankNodeV013)*rankNodeV013{
 r:=n.right;n.right=r.left;r.left=n;rankFixV013(n);rankFixV013(r);return r
}
func rankRotateRightV013(n *rankNodeV013)*rankNodeV013{
 l:=n.left;n.left=l.right;l.right=n;rankFixV013(n);rankFixV013(l);return l
}
func rankBalanceV013(n *rankNodeV013)*rankNodeV013{
 rankFixV013(n)
 d:=rankHeightV013(n.left)-rankHeightV013(n.right)
 if d>1{
  if rankHeightV013(n.left.left)<rankHeightV013(n.left.right){n.left=rankRotateLeftV013(n.left)}
  return rankRotateRightV013(n)
 }
 if d< -1{
  if rankHeightV013(n.right.right)<rankHeightV013(n.right.left){n.right=rankRotateRightV013(n.right)}
  return rankRotateLeftV013(n)
 }
 return n
}
func rankInsertV013(n *rankNodeV013,k rankKeyV013)*rankNodeV013{
 if n==nil{return &rankNodeV013{key:k,height:1,size:1}}
 if rankEqualV013(n.key,k){return n}
 if rankLessV013(k,n.key){n.left=rankInsertV013(n.left,k)}else{n.right=rankInsertV013(n.right,k)}
 return rankBalanceV013(n)
}
func rankDeleteV013(n *rankNodeV013,k rankKeyV013)*rankNodeV013{
 if n==nil{return nil}
 if rankEqualV013(n.key,k){
  if n.left==nil{return n.right};if n.right==nil{return n.left}
  next:=n.right;for next.left!=nil{next=next.left}
  n.key=next.key;n.right=rankDeleteV013(n.right,next.key)
 }else if rankLessV013(k,n.key){n.left=rankDeleteV013(n.left,k)}else{n.right=rankDeleteV013(n.right,k)}
 return rankBalanceV013(n)
}
func rankPositionV013(n *rankNodeV013,k rankKeyV013)int{
 offset:=0
 for n!=nil{
  if rankEqualV013(n.key,k){return offset+rankSizeV013(n.left)+1}
  if rankLessV013(k,n.key){n=n.left}else{offset+=rankSizeV013(n.left)+1;n=n.right}
 }
 return 0
}
func rankAtV013(n *rankNodeV013,i int)*rankNodeV013{
 for n!=nil&&i>0{
  left:=rankSizeV013(n.left)
  if i==left+1{return n}
  if i<=left{n=n.left}else{i-=left+1;n=n.right}
 }
 return nil
}
func rankCategoryV013(category string)int{
 switch category{case "Farmer":return 0;case "Rancher":return 1;case "Community":return 2;case "Chef":return 3;case "Craftsman":return 4;case "Wealth":return 5;case "Weekly Earnings":return 6;case "Weekly Referral":return 7;case "All-time Referral":return 8}
 return -1
}
func lifetimeRankV013(kind int)bool{return kind==5||kind==8}
func rankWeekV013(kind int,now int64)int64{if lifetimeRankV013(kind){return 0};return epoch(now)}
func rankHistoryKeyV013(kind int,week int64)string{return strconv.Itoa(kind)+":"+strconv.FormatInt(week,10)}
func rankRowsV013(root *rankNodeV013,identity bool)string{
 out:=""
 for i:=1;i<=10;i++{
  n:=rankAtV013(root,i);if n==nil{break}
  owner:=n.key.owner;out+="|"+string(owner)+","+strconv.FormatInt(n.key.points,10)
  if identity{
   id,appearance:=0,0;name,gender,role:="","",""
   if p:=profileFor(owner);p!=nil{id=p.id;name=p.username;gender=p.gender;appearance=p.appearance}
   if f:=farms.get(owner);f!=nil{role=f.profession}
   out+=","+strconv.Itoa(id)+","+name+","+gender+","+strconv.Itoa(appearance)+","+role
  }
 }
 return out
}
func advanceRankV013(kind int,week int64){
 b:=&rankedBoards[kind]
 if b.active&&b.week>=week{return}
 if b.active&&!lifetimeRankV013(kind)&&b.root!=nil{
  key:=rankHistoryKeyV013(kind,b.week)
  rankedHistory.Set(key,"v1|"+strconv.FormatInt(b.week,10)+rankRowsV013(b.root,false))
  winner:=rankAtV013(b.root,1)
  if winner!=nil&&winner.key.points>0{
   k:=strconv.Itoa(kind)+":"+string(winner.key.owner);n:=0
   if v:=rankedWinnerCount.Get(k);v!=nil{n=v.(int)}
   if n<maxBalance{rankedWinnerCount.Set(k,n+1)}
  }
 }
 b.active=true;b.week=week;b.root=nil
}
func finalizeRankWeeks(now int64){for k:=0;k<rankCategoryCountV013;k++{if !lifetimeRankV013(k){advanceRankV013(k,epoch(now))}}}
func setRankV013(f *farm,kind int,week,points int64){
 if f==nil||!f.v013.rankingOwner.IsValid()||kind<0||kind>=rankCategoryCountV013{return}
 advanceRankV013(kind,week);b:=&rankedBoards[kind]
 if b.week!=week{return}
 old:=&f.v013.rankingEntries[kind]
 if old.active&&old.week==week{
  if old.points==points{return}
  k:=rankKeyV013{owner:f.v013.rankingOwner,points:old.points}
  if rankPositionV013(b.root,k)==0{panic("rank index inconsistent")}
  b.root=rankDeleteV013(b.root,k)
 }
 b.root=rankInsertV013(b.root,rankKeyV013{owner:f.v013.rankingOwner,points:points})
 *old=rankEntryV013{active:true,week:week,points:points}
}
// Wealth includes reserved Coin escrow, excludes GROW and NFT valuations.
func syncWealthRank(f *farm){if f!=nil{setRankV013(f,5,0,int64(f.coins)+int64(f.locked))}}
// Candidate cash-basis operating flow, not audited inventory-cost profit.
// No grants, personal transfers, capital assets, escrow locks or GROW.
func recordOperatingCash(f *farm,delta,now int64){
 if f==nil||!f.v013.rankingOwner.IsValid()||delta==0{return}
 week:=epoch(now)
 if f.v013.operatingWeek!=week{f.v013.operatingWeek=week;f.v013.operatingCash=0}
 if delta>0&&f.v013.operatingCash>9223372036854775807-delta||delta<0&&f.v013.operatingCash< -9223372036854775807-delta{panic("operating accounting limit")}
 f.v013.operatingCash+=delta;setRankV013(f,6,week,f.v013.operatingCash)
}
// New candidate ABI. Rows: owner,points,playerID,username,gender,appearance,role.
// Legacy Leaderboard and Scores remain unchanged for the existing frontend.
func RankedLeaderboard(category string)string{
 kind:=rankCategoryV013(category);if kind<0{return "invalid"}
 week:=rankWeekV013(kind,rankNow());b:=&rankedBoards[kind]
 out:="v1|"+strconv.FormatInt(week,10)
 if !b.active||b.week!=week{return out}
 return out+rankRowsV013(b.root,true)
}
// v1|period|position|points|participants. Zero rank = not entered this period.
func RankedPlayer(owner address,category string)string{
 kind:=rankCategoryV013(category);f:=farms.get(owner);if kind<0{return "invalid"};if f==nil{return "unclaimed"}
 week:=rankWeekV013(kind,rankNow());b:=&rankedBoards[kind];e:=f.v013.rankingEntries[kind]
 position,points,count:=0,int64(0),0
 if b.active&&b.week==week{
  count=rankSizeV013(b.root)
  if e.active&&e.week==week{points=e.points;position=rankPositionV013(b.root,rankKeyV013{owner:owner,points:points})}
 }
 return "v1|"+strconv.FormatInt(week,10)+"|"+strconv.Itoa(position)+"|"+strconv.FormatInt(points,10)+"|"+strconv.Itoa(count)
}
func RankedWeekHistory(category string,week int64)string{
 kind:=rankCategoryV013(category);if kind<0||lifetimeRankV013(kind)||week<0||week>=epoch(rankNow()){return "invalid"}
 b:=&rankedBoards[kind];if b.active&&b.week==week{return "v1|"+strconv.FormatInt(week,10)+rankRowsV013(b.root,false)}
 if v:=rankedHistory.Get(rankHistoryKeyV013(kind,week));v!=nil{return v.(string)}
 return "v1|"+strconv.FormatInt(week,10)
}
func RankedWins(owner address,category string)int{
 kind:=rankCategoryV013(category);if kind<0||lifetimeRankV013(kind){return 0}
 if v:=rankedWinnerCount.Get(strconv.Itoa(kind)+":"+string(owner));v!=nil{return v.(int)}
 return 0
}
