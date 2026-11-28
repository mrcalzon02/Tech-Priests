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

-- Reproduce 0497's native false receipt with active and pending repair.
local Reserve=require("scripts.core.emergency_supply_reserve_0497")
game.tick=1100;target.health=100
local repair={kind="repair",item="repair-pack",count=3,source="repair_executor_0516",purpose="1517-active",target=target,priority=800}
assert(Queue.submit(p,repair))
local other={valid=true,name="assembling-machine-1",unit_number=4,position={x=10,y=0},surface=surface,force=force,health=50,max_health=300}
local queued={kind="repair",item="repair-pack",count=4,source="repair_executor_0516",purpose="1517-pending",target=other,priority=799}
assert(Queue.submit(p,queued))
p.active_supply_request={item="repair-pack",count=1}
p.emergency_craft={item="repair-pack",current={entity=target}}
p.direct_acquisition_task_0336={item="repair-pack"}
local held={item="repair-pack",count=1,target=target}
p.repair_pack_custody_0516=held
p.mode="moving-to-repair"
local movement={owner="repair_executor_0516",expires_tick=1900}
p.movement_request_0418=movement
assert(Reserve.service_pair(p))
assert(p.order_queue_0469.current==repair and repair.status=="active" and repair.count==3)
assert(p.order_queue_0469.pending[1]==queued and queued.status=="queued" and queued.count==4)
assert(p.order_queue_0469.pending_keys[queued.key])
assert(p.active_supply_request==nil and p.emergency_craft and p.direct_acquisition_task_0336)
assert(p.repair_pack_custody_0516==held and p.movement_request_0418==movement)
assert(p.mode=="moving-to-repair" and target.health==100 and other.health==50)
for _,receipt in ipairs(p.order_queue_0469.history)do
  assert(not (receipt.status=="complete" and (receipt.key==repair.key or receipt.key==queued.key)))
end
p.repair_pack_custody_0516=nil;p.emergency_craft=nil;p.direct_acquisition_task_0336=nil
target.health=300;assert(Queue.complete_current(p,"repair-complete-0516"))
assert(p.order_queue_0469.current==queued)
other.health=300;assert(Queue.complete_current(p,"repair-complete-0516"))
local real={kind="logistics",source="emergency_acquire",item="repair-pack",count=2,priority=100}
assert(Queue.submit(p,real))
assert(Reserve.service_pair(p))
assert(real.status=="complete" and not p.order_queue_0469.current)
local assigned
_G.tech_priests_0285_assign_task=function(_,t) assigned=t;return true end
Reserve.install_wrappers()
local physical={type="repair",item="repair-pack",count=3,target=target}
assert(_G.tech_priests_0285_assign_task(p,physical,"native-repair") and assigned==physical and physical.count==3)
print("[physical_repair_order_truth_1517] PASS 0497 preserves repair orders, custody, movement and counts; real supply completes")
