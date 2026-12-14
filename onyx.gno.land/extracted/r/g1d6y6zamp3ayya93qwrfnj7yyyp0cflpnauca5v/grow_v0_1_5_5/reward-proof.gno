package grow_v0_1_5_5

import ("crypto/sha256";"strconv";"strings";"time")

// Domain-separated Merkle-sum commitment; root locks both content and total.
// A season uses either individual grants OR one immutable proof root.
const proofDomain = "growhaven:grow:reward:v1:gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow_v0_1_5_5"
const proofDepth = 20
var rewardRoots [rewardSeasons]string

func digest(s string)string{
 h:=sha256.Sum256([]byte(s))
 const digits="0123456789abcdef"
 out:=make([]byte,64)
 for i,v:=range h{out[i*2]=digits[v>>4];out[i*2+1]=digits[v&15]}
 return string(out)
}
func validDigest(s string)bool{
 if len(s)!=64{return false}
 for i:=0;i<len(s);i++{v:=s[i];if !(v>='0'&&v<='9'||v>='a'&&v<='f'){return false}}
 return true
}
func rewardLeaf(season int,player address,amount int64)string{
 return digest(proofDomain+"|leaf|"+strconv.Itoa(season)+"|"+string(player)+"|"+strconv.FormatInt(amount,10))
}
func rewardNode(left string,leftSum int64,right string,rightSum int64)string{
 return digest(proofDomain+"|node|"+left+"|"+strconv.FormatInt(leftSum,10)+"|"+right+"|"+strconv.FormatInt(rightSum,10))
}
func commitRewardRoot(season int,root string,amount,now int64)string{
 requireReady()
 if !rewardWindow(season,now)||!validDigest(root)||amount<=0||amount>regularRewardBudget(season){return "invalid reward root"}
 i:=season-1
 if rewardRoots[i]!=""||rewardAssigned[i]!=0{return "season already assigned"}
 rewardRoots[i]=root;rewardAssigned[i]=amount
 return ""
}
func CommitRewardRoot(cur realm,season int,root string,amount int64){
 requireController(cur)
 if msg:=commitRewardRoot(season,root,amount,time.Now().Unix());msg!=""{panic(msg)}
}
func RewardRoot(season int)string{
 if !validRewardSeason(season){return "missing"}
 return "v1|"+rewardRoots[season-1]+"|"+strconv.FormatInt(rewardAssigned[season-1],10)
}
// proof: comma-separated L:<positive sum>:<hash> / R:...; L denotes
// a sibling on the left. Empty proof only succeeds for an exact leaf root.
func verifyRewardProof(season int,player address,amount int64,proof string)bool{
 if !validRewardSeason(season)||!player.IsValid()||player==vault||amount<=0||amount>regularRewardWalletLimit(season)||len(proof)>1800{return false}
 i:=season-1
 root,total:=rewardRoots[i],rewardAssigned[i]
 if root==""||amount>total{return false}
 hash,sum:=rewardLeaf(season,player,amount),amount
 if proof!=""{
  parts:=strings.Split(proof,",")
  if len(parts)>proofDepth{return false}
  for _,part:=range parts{
   fields:=strings.Split(part,":")
   if len(fields)!=3||!validDigest(fields[2]){return false}
   n,err:=strconv.ParseInt(fields[1],10,64)
   if err!=nil||n<=0||strconv.FormatInt(n,10)!=fields[1]||n>total-sum{return false}
   if fields[0]=="L"{hash=rewardNode(fields[2],n,hash,sum)}else if fields[0]=="R"{hash=rewardNode(hash,sum,fields[2],n)}else{return false}
   sum+=n
  }
 }
 return hash==root&&sum==total
}
func claimRewardProof(season int,player address,amount int64,proof string,now int64)(int64,string){
 requireReady()
 if !validRewardSeason(season)||launchAt<=0||now<launchAt+int64(season)*month||!verifyRewardProof(season,player,amount,proof){return 0,"invalid reward proof"}
 if _,exists:=getRewardGrant(season,player);exists{return 0,"reward already claimed"}
 i:=season-1;pool:=allocationIndex("player_rewards")
 if amount>rewardAssigned[i]-rewardPaid[i]||amount>allocations[pool].amount-allocations[pool].released{return 0,"reward accounting mismatch"}
 if err:=ledger.Transfer(vault,player,amount);err!=nil{return 0,err.Error()}
 putRewardGrant(season,player,seasonAward{amount:amount,claimed:true})
 rewardPaid[i]+=amount;allocations[pool].released+=amount
 return amount,""
}
func ClaimRewardProof(cur realm,season int,amount int64,proof string)int64{
 n,msg:=claimRewardProof(season,caller(cur),amount,proof,time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
