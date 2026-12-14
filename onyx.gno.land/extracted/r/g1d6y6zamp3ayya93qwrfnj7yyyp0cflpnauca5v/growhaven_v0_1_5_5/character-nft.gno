package growhaven_v0_1_5_5

import ("strconv";"encoding/base64";"gno.land/p/nt/grc721/v0")

// Identity-bound collection. The private ledger is never exposed; no transfer,
// approval, operator or marketplace authority exists for GH_CHAR.
// Registration and mint are atomic. Token ID equals the immutable Player ID.
var characterToken *grc721.Token
var characterLedger *grc721.PrivateLedger

func mintCharacterNFT(cur realm,owner address,id int){
 p:=profileFor(owner)
 if p==nil||id<1||p.id!=id||characterOwners.get(id)!=owner{panic("invalid character identity")}
 if characterToken==nil{characterToken,characterLedger=grc721.NewToken("Growhaven characters","GH_CHAR",0,cur)}
 if e:=characterLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
}
func characterNFTOwner(id int)address{
 if characterToken==nil||id<1{return address("")}
 owner,e:=characterToken.OwnerOf(assetID(id));if e!=nil{return address("")}
 return owner
}
func CharacterNFTOwnerOf(tid string)address{
 id:=parseTokenID(tid);owner:=characterNFTOwner(id)
 if owner==address(""){panic("character NFT missing")}
 return owner
}
func CharacterNFTID(owner address)int{
 p:=profileFor(owner)
 if p==nil||characterNFTOwner(p.id)!=owner{return 0}
 return p.id
}
func CharacterNFTName()string{return "Growhaven characters"}
func CharacterNFTSymbol()string{return "GH_CHAR"}
func CharacterNFTBalanceOf(owner address)int{if CharacterNFTID(owner)>0{return 1};return 0}
func CharacterNFTMetadataJSON(tid string)string{
 id:=parseTokenID(tid);owner:=characterNFTOwner(id);p:=profileFor(owner)
 if p==nil||p.id!=id||characterOwners.get(id)!=owner{panic("character NFT missing")}
 // Existing actual game model portraits. No username, secret, or mutable stats
 // embedded in metadata. Model preset is authoritative profile appearance.
 image:="data:image/webp;base64,"+characterMaleWebP
 if p.gender=="female"{image="data:image/webp;base64,"+characterFemaleWebP}
 return `{"name":"Growhaven Character #`+strconv.Itoa(id)+`","description":"Permanent player identity. Not transferable. Default appearance.","image":"`+image+`","properties":{"collection":"GH_CHAR","token_id":"`+strconv.Itoa(id)+`","gender":"`+p.gender+`","appearance":`+strconv.Itoa(p.appearance)+`,"transferable":false}}`
}
func CharacterNFTTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(CharacterNFTMetadataJSON(tid)))}
