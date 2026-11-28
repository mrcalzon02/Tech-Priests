package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
game={tick=1000,connected_players={}}
storage={tech_priests={pairs_by_station={}}}
defines={command={stop=9,go_to_location=2,wander=6},distraction={none=0,by_enemy=1}}
_G.TechPriestsPairBucketRegistry0600={force_bucket=function()end}
local M=require("scripts.core.movement_controller")
local Contact=require("scripts.core.interaction_contact_1514")
local queries=0;local blocked=false
local surface={valid=true,index=1}
surface.can_place_entity=function(spec)
 queries=queries+1
 return not blocked and spec.position.x^2+spec.position.y^2>=1.1^2
end
local force={valid=true,index=1}
local station={valid=true,type="container",unit_number=7,name="junior-cogitator-station",position={x=0,y=0},surface=surface,force=force}
local p={valid=true,type="unit",unit_number=8,name="junior-tech-priest-belt-immune",position={x=12,y=0},surface=surface,force=force}
local commands={};p.commandable={valid=true,set_command=function(cmd)commands[#commands+1]=cmd;p.commandable.command=cmd end}
local pair={station=station,priest=p,radius=30}
storage.tech_priests.pairs_by_station[7]=pair
local ok,req=M.request(pair,station.position,"known-source-fetch-0527",{owner="logistics-fetch-0527",priority=982,radius=1.15,contact_target_1514=station,contact_reach_1514=1.6})
assert(ok and req.x==0 and req.y==0 and queries==0)
M.service(nil,24)
assert(#commands==1 and commands[1].type==2 and commands[1].radius==.15)
local first=commands[1].destination
assert(first.x^2+first.y^2>=1.1^2 and first.x^2+first.y^2<1.6^2)
assert(req.x==0 and req.y==0 and M.request_status(pair).status=="active")
game.tick=1010;p.position={x=11,y=0};M.service(nil,24)
assert(#commands==1 and queries==1,"advancing route re-probed")
p.commandable.command={type=6};game.tick=1020;M.service(nil,24)
assert(commands[#commands].type==9 and pair.movement_request_0418==req)
game.tick=1080;M.service(nil,24)
local second=commands[#commands].destination
assert(second and (second.x~=first.x or second.y~=first.y),"failed contact was repeated")
p.position=second;game.tick=1090;M.service(nil,24)
assert(M.request_status(pair).status=="arrived","true physical arrival not recognized")
M.stop(pair,"reset");p.position={x=110,y=0};game.tick=1200
local changed,why=M.enforce_pair(pair,"test")
assert(changed and why=="overleash-return")
local original=pair.movement_request_0418
assert(not M.request(pair,{x=3,y=0},"known-source-fetch-0527",{owner="logistics-fetch-0527",priority=982}))
assert(pair.movement_request_0418==original)
M.stop(pair,"reset")
local root={stats={}}
blocked=true
local test_req={x=0,y=0}
game.tick=1300
for _=1,12 do Contact.select(root,pair,test_req,station,1.6)end
assert(root.contact_probe_count_1514==16,"shared probe budget violated")
game.tick=1301
for _=1,12 do Contact.select(root,pair,test_req,station,1.6)end
assert(root.contact_probe_count_1514==8 and test_req.physical_contact_1514.retry==1421)
game.tick=1310;local before=queries;Contact.select(root,pair,test_req,station,1.6);assert(queries==before)
print("[movement_interaction_contact_1514] PASS physical standoff, original logical goal, same-task alternate contact, precise reach, safety ownership, shared probe budget and blocked backoff")
