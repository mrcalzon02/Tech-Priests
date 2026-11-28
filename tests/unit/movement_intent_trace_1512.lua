package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
game={tick=1000,connected_players={}}
storage={tech_priests={pairs_by_station={}}}
defines={command={stop=1,go_to_location=2},distraction={none=0,by_enemy=1}}
_G.TechPriestsPairBucketRegistry0600={force_bucket=function()end}
local Trace=require("scripts.core.movement_intent_trace_1512")
local Move=require("scripts.core.movement_controller")
local s={index=1,valid=true}
local station={valid=true,unit_number=7,name="junior-cogitator-station",position={x=0,y=0},surface=s}
local c={valid=true,moving_state=1}
local p={valid=true,unit_number=8,name="junior-tech-priest-belt-immune",type="unit",position={x=0,y=0},
 surface=s,speed=.18,effective_speed=.18,prototype={speed=.18},commandable=c}
local issued=0
c.set_command=function(cmd)issued=issued+1;c.command=cmd;c.has_command=true end
local pair={station=station,priest=p,radius=30,mode="travelling"}
storage.tech_priests.pairs_by_station[7]=pair
assert(Move.request(pair,{x=15,y=0},"idle-default",{owner="ordinary",priority=50,ttl=1200}))
Move.service(nil,24);Trace.tick()
assert(Trace.summary().workers==0 and issued==1,"off trace performed work")
Move.stop(pair,"reset")
assert(Trace.start({pair},1200))
local accepted,req=Move.request(pair,{x=15,y=0},"acquisition",{owner="direct-acquisition-0513",priority=650,ttl=900})
assert(accepted and req.owner=="direct-acquisition-0513")
Move.service(nil,24)
local refused,why=Move.request(pair,{x=-10,y=0},"competing",{owner="other",priority=50})
assert(not refused and why=="higher-priority-movement-owned")
local initial=issued
Trace.tick()
for i=1,12 do game.tick=1000+i;p.position={x=-i*.2,y=0};Trace.tick()end
assert(Trace.summary().rows[1].first_away==1012,"wrong-way incident missing")
local t=storage.tech_priests.movement_intent_trace_1512
local w=t.workers[8]
local offered,planned,rejected,issued_native=false,false,false,false
for _,r in pairs(w.incidents.away.pre.rows)do
 if r.kind=="intent-offered" and r.requested.x==-10 then offered=true end
 if r.kind=="intent-planned" and r.goal.x==-10 then planned=true end
 if r.kind=="intent-result" and r.detail=="higher-priority-movement-owned" and r.live.owner=="direct-acquisition-0513" then rejected=true end
 if r.kind=="native-go-to" and r.after.command.goal.x==15 then issued_native=true end
end
assert(offered and planned and rejected and issued_native,"trace lost request/decision/native attribution")
-- A changed target is not blamed for the preceding displacement interval.
game.tick=1013
Move.stop(pair,"clear-lease")
p.position={x=-4,y=0};p.speed=2;p.effective_speed=2
c.command={type=2,destination={x=-100,y=0},radius=1};c.distraction_command={type=2,destination={x=-50,y=0}}
Trace.tick()
assert(w.incidents.excess and w.incidents.excess.trigger.intent==nil,"unleased native displacement unobserved")
assert(w.incidents.excess.trigger.native.command.goal.x==-100 and w.incidents.excess.trigger.native.speed==2)
assert(w.incidents.excess.trigger.native.distraction.goal.x==-50)
assert(issued==initial+1,"trace issued a gameplay command")
for i=1,700 do game.tick=1013+i;p.position={x=-4-i*.02,y=0};Trace.tick()end
assert(w.history.count==Trace.history and w.incidents.away.pre.count<=Trace.history and #w.incidents.away.after<=Trace.post)
assert(w.incidents.away.trigger.away_start==1000,"first episode overwritten")
local writes=0
helpers={table_to_json=function(v)return v.kind or v.section or "row" end,
 write_file=function(path,data,append)assert(path:find("movement%-intent%-1512"));writes=writes+1 end}
assert(Trace.begin_export())
for _=1,200 do Trace.tick()end
assert(not t.export and writes>2 and not t.enabled,"bounded export did not finish")
assert(issued==initial+1,"export changed gameplay")
-- Preserve original unit identity across death/replacement; no silent retarget.
game.tick=1900
assert(Trace.start({pair},60))
pair.priest={valid=true,unit_number=9,position={x=1,y=0},surface=s}
Trace.tick()
assert(Trace.summary().rows[1].lost)
game.tick=1961;Trace.tick();assert(not Trace.summary().enabled)
print("[movement_intent_trace_1512] PASS offered/planned/denied/live/native provenance, signed wrong-way, unleased excessive step, retained bounded history/export, original identity, no gameplay writes")
