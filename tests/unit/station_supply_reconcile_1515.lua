package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
game={tick=1000};storage={tech_priests={pairs_by_station={}}}
defines={inventory={chest=1},events={on_gui_closed=1,on_player_fast_transferred=2}}
prototypes={item={["firearm-magazine"]={},["piercing-rounds-magazine"]={},["uranium-rounds-magazine"]={},["repair-pack"]={},["sacred-machine-oil"]={}}}
local source_reads,stock_reads=0,0
local inv={valid=true,get_item_count=function(item)stock_reads=stock_reads+1;return 0 end}
_G.tech_priests_inventory_steward_sources_for_pair=function(pair)source_reads=source_reads+1;return {{inv=inv}}end
local function new(i)
 local e={valid=true,object_name="LuaEntity",unit_number=i,get_inventory=function()return inv end}
 local p={station=e,mode="idle"}
 storage.tech_priests.pairs_by_station[i]=p;return p
end
local M=require("scripts.core.station_supply_satisfaction_0639")
local p=new(1)
M.service_pair(p,"idle")
assert(source_reads==0 and stock_reads==0,"idle supply checks read inventories")
p.requested_item="repair-pack";p.last_item="sacred-machine-oil";p.active_supply_request={item="firearm-magazine"}
M.service_pair(p,"demand")
assert(source_reads==1 and stock_reads==5,"repeated source enumeration or duplicate stock reads")
local routes,broker
_G.TechPriestsRuntimeTickBroker0600={register_service=function(spec)broker=spec;return true end}
_G.TechPriestsRuntimeEventRegistry={on_event=function(events,f)routes=f;return true end}
assert(M.install())
-- Native LuaItemStack does not expose unit_number. Prove the GUI handler
-- neither reads that nonexistent field nor runs a global reconciliation.
local item=setmetatable({valid=true,object_name="LuaItemStack"},{__index=function(_,k)error("unexpected "..k)end})
game.get_player=function()return {opened=item}end
local before=source_reads
routes({player_index=1});assert(source_reads==before)
routes({entity=p.station});assert(source_reads==before+1)
for i=2,100 do local row=new(i);row.requested_item="repair-pack" end
local visits={}
local old=M.service_pair
M.service_pair=function(pair,reason)visits[pair.station.unit_number]=(visits[pair.station.unit_number]or 0)+1;return old(pair,reason)end
for _=1,10 do local r=broker.fn(nil,10);assert(r.processed==10)end
for i=1,100 do assert(visits[i]==1,"station starved or repeated: "..i)end
print("[station_supply_reconcile_1515] PASS idle zero reads, one live source view, safe unrelated GUI, exact station interaction, fair 100-owner service")
