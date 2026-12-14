package grow_v0_1_5_5

// Candidate distribution, not the existing immutable grow realm.
// Airdrop stays unavailable through generic Release; direct campaigns use airdrop.gno.
// New investor grants use investor.gno; no generic distribution or global-TGE registration.
var allocations = [9]allocation{
 {name:"player_rewards",amount:40000000*unit,duration:60*month,enabled:true},
 {name:"public_presale",amount:10000000*unit,initialPercent:10,cliff:3*month,duration:12*month,enabled:true},
 {name:"developer",amount:10000000*unit,cliff:12*month,duration:36*month,enabled:true},
 {name:"liquidity",amount:10000000*unit},
 {name:"marketing",amount:5000000*unit,initialPercent:5,duration:36*month,enabled:true},
 {name:"private_investor",amount:10000000*unit,cliff:12*month,duration:36*month,enabled:true},
 {name:"treasury",amount:5000000*unit},
 {name:"partnership",amount:5000000*unit,cliff:6*month,duration:24*month,enabled:true},
 {name:"airdrop",amount:5000000*unit},
}
