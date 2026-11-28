package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
game={tick=1000};storage={tech_priests={pairs_by_station={}}}
defines={inventory={chest=1}}
prototypes={item={["repair-pack"]={},["sacred-machine-oil"]={}}}
local stocks={["repair-pack"]=20,["sacred-machine-oil"]=2}
local inv={valid=true,get_item_count=function(item)return stocks[item]or 0 end}
local surface={index=1};local force={index=1,name="player"}
local station={valid=true,unit_number=1,position={x=0,y=0},surface=surface,force=force,get_inventory=function()return inv end}
local priest={valid=true,unit_number=2,position={x=0,y=0},surface=surface,force=force}
local p={station=station,priest=priest,mode="idle"}
storage.tech_priests.pairs_by_station[1]=p
local Supply=require("scripts.core.station_supply_satisfaction_0639")
local Queue=require("scripts.core.order_queue_0469")
local target={valid=true,name="assembling-machine-1",unit_number=3,position={x=9,y=0},surface=surface,force=force,health=100,max_health=300}
local ok,why,order=Queue.submit(p,{kind="repair",item="repair-pack",source="repair_executor_0516",target=target,priority=800})
assert(ok and why=="active")
p.active_supply_request={item="repair-pack",count=5}
p.emergency_craft={item="repair-pack",current={entity=target}}
p.direct_acquisition_task_0336={item="repair-pack"}
Supply.service_pair(p,"supplied")
assert(p.active_supply_request==nil and p.order_queue_0469.current==order and order.status=="active")
assert(p.emergency_craft and p.direct_acquisition_task_0336 and target.health==100)
game.tick=1001;Queue.tick_pair(p,"ordinary-idle")
assert(p.order_queue_0469.current==order,"idle mode forged repair completion")
-- Actual repair terminal receipt still completes the repair order.
target.health=300;assert(Queue.complete_current(p,"repair-complete-0516"))
assert(order.status=="complete")
p.emergency_craft=nil;p.direct_acquisition_task_0336=nil
local supply={kind="logistics",source="emergency_acquire",item="sacred-machine-oil",count=5,priority=100}
assert(Queue.submit(p,supply))
Supply.service_pair(p,"short")
assert(p.order_queue_0469.current==supply and supply.status=="active","partial stock completed supply")
stocks["sacred-machine-oil"]=5
p.direct_acquisition_custody_0513={item="sacred-machine-oil",count=1}
Supply.service_pair(p,"cargo")
assert(p.order_queue_0469.current==supply)
p.direct_acquisition_custody_0513=nil
Supply.service_pair(p,"actual-supplied")
assert(supply.status=="complete" and not p.order_queue_0469.current)
print("[physical_repair_order_truth_1516] PASS supplied input is not repair, idle mode is not completion, actual material count and custody retained")
