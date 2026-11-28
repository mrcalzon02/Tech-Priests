package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
game={tick=1000,connected_players={}}
storage={tech_priests={pairs_by_station={}}}
defines={command={stop=8,go_to_location=2,wander=6},distraction={none=0,by_enemy=1}}
_G.TechPriestsPairBucketRegistry0600={force_bucket=function()end}
local M=require("scripts.core.movement_controller")
local s={index=1,valid=true};local c={valid=true};local calls={}
c.set_command=function(cmd)c.command=cmd;calls[#calls+1]=cmd end
local p={valid=true,type="unit",name="junior-tech-priest-belt-immune",unit_number=2,position={x=0,y=0},surface=s,commandable=c}
local pair={station={valid=true,name="junior-cogitator-station",unit_number=1,position={x=0,y=0},surface=s},priest=p,radius=30}
storage.tech_priests.pairs_by_station[1]=pair
local ok,req=M.request(pair,{x=15,y=0},"ordinary",{owner="ordinary",priority=60,ttl=1200})
assert(ok);M.service(nil,24)
assert(c.command.type==2 and c.command.destination.x==15 and #calls==1)
game.tick=1010;p.position={x=1,y=0};M.service(nil,24);assert(#calls==1)
c.command={type=6,radius=10,distraction=1};game.tick=1020;M.service(nil,24)
assert(c.command.type==8 and c.command.distraction==0 and #calls==2)
assert(pair.movement_request_0418==req and req.last_command_tick==0)
for tick=1030,1070,10 do game.tick=tick;M.service(nil,24)end
assert(#calls==2)
game.tick=1080;M.service(nil,24)
assert(#calls==3 and c.command.type==2 and c.command.destination.x==15 and pair.movement_request_0418==req)
print("[movement_native_wander_1513] PASS witnessed native wander stopped, same lease retained, bounded retry, valid path unchanged")
