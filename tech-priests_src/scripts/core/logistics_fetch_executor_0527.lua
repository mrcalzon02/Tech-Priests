-- scripts/core/logistics_fetch_executor_0527.lua
-- Tech Priests 0.1.659
--
-- Universal physical logistics fetch executor.
--
-- This is the canonical inventory scavenging/fetch system.  If the scheduler,
-- dispatcher, construction planner, emergency craft path, or order queue needs
-- an item and there is a real nearby inventory or loose ground stack containing
-- that item, the priest must physically go to that source, remove the item from
-- that exact source, and deposit it into the Cogitator Station before raw mining,
-- primitive fallback, or emergency crafting are considered.

local M = {}
M.version = "0.1.659"
M.storage_key = "logistics_fetch_executor_0527"
M.pickup_radius_sq = 2.56
M.max_fetch_per_trip = 50
M.fetch_priority = 982
M.fetch_ttl = 60 * 10
M.cooldown_ticks = 60 * 2
M.search_radius_default = 36
M.search_radius_max = 72
-- General fetching uses physical stock, not machine-owned production buffers.
-- Machine output has its own custody-aware handoff owner (0528/0357).
local INVENTORY_SOURCE_ENTITY_TYPES = {
  "container", "logistic-container", "car", "spider-vehicle",
  "cargo-wagon", "character-corpse",
}
local general_inventory_ids_cache = nil
local function inventory_source_entity_types()
  return INVENTORY_SOURCE_ENTITY_TYPES
end

local function now() return game and game.tick or 0 end
local function valid(e) return e and e.valid end
local function safe(v) if v == nil then return "nil" end local ok,o=pcall(function() return tostring(v) end); return ok and o or "?" end
local function lower(v) return string.lower(tostring(v or "")) end
local function dist_sq(a,b) if not (a and b) then return 999999999 end local dx=(a.x or 0)-(b.x or 0); local dy=(a.y or 0)-(b.y or 0); return dx*dx+dy*dy end
local function valid_pair(pair) return pair and valid(pair.station) and valid(pair.priest) end
local function station_unit(pair) return pair and (pair.station_unit or (valid(pair.station) and pair.station.unit_number)) or nil end
local function priest_unit(pair) return pair and (pair.priest_unit or (valid(pair.priest) and pair.priest.unit_number)) or nil end
local function pair_map() return storage and storage.tech_priests and storage.tech_priests.pairs_by_station or {} end
local function pair_key(pair) local su=station_unit(pair); if su then return tostring(su) end local pu=priest_unit(pair); if pu then return "p"..tostring(pu) end return nil end
local function clean_item(name) name=tostring(name or ""); if name=="" or name=="nil" then return nil end return (name:gsub("%-"," ")) end

local function routed_find(surface, filters, category, negative_key, ttl)
  local Scan = rawget(_G, "TechPriestsScanRouting0610")
  if not Scan then local okS, mod = pcall(require, "scripts.core.scan_routing_0610"); if okS then Scan = mod end end
  if Scan and type(Scan.find_entities) == "function" then
    local ents = select(1, Scan.find_entities(surface, filters, { category = category or "pickup", negative_key = negative_key, negative_ttl = ttl or 60 * 4 }))
    return ents or {}
  end
  local ok, ents = pcall(function() return surface.find_entities_filtered(filters) end)
  return (ok and ents) or {}
end

-- A real relay station may hold one already counted ore item in custody
-- for its next priest. Physical logistics must not steal that item.
-- Unknown containers and unreserved excess remain normal fetch sources.
function M.spendable_source_count(source,item,observed)
  local n=math.max(0,math.floor(tonumber(observed) or 0))
  local id=source and source.unit_number
  local owner=id and (pair_map()[id] or pair_map()[tostring(id)])
  if not (owner and owner.station==source) then return n end
  local courier=rawget(_G,"TechPriestsResourceReturnCourier0837")
  if not courier then return n end
  if type(courier.spendable_station_item)~="function" then return 0 end
  local ok,available=pcall(courier.spendable_station_item,owner,item,n)
  return ok and tonumber(available)
    and math.max(0,math.min(n,available)) or 0
end

function M.root()
  storage.tech_priests = storage.tech_priests or {}
  local r = storage.tech_priests[M.storage_key] or { version=M.version, enabled=true, dispatcher_priority_fetch=true, stats={}, recent={}, cooldowns={} }
  storage.tech_priests[M.storage_key] = r
  r.version = M.version
  if r.enabled == nil then r.enabled = true end
  if r.dispatcher_priority_fetch == nil then r.dispatcher_priority_fetch = true end
  r.stats = r.stats or {}; r.recent = r.recent or {}; r.cooldowns = r.cooldowns or {}
  return r
end
local function stat(name,n) local r=M.root(); r.stats[name]=(tonumber(r.stats[name]) or 0)+(n or 1) end
local function record(pair,event,detail)
  local r=M.root(); stat(event)
  local rec={tick=now(),event=tostring(event or "event"),station=safe(station_unit(pair)),priest=safe(priest_unit(pair)),detail=tostring(detail or "")}
  r.recent[#r.recent+1]=rec
  while #r.recent>160 do table.remove(r.recent,1) end
  if pair then pair.logistics_fetch_0527_last=rec; pair.logistics_fetch_0526_last=rec end
  return rec
end

local function normalize_item(v)
  if type(v)=="string" then
    if v=="ammo" or v=="ammunition" or v=="magazine" then return "firearm-magazine" end
    if v=="repair" then return "repair-pack" end
    return v
  end
  if type(v)~="table" then return nil end
  local cur=v.current or v.request or v.task or v
  return normalize_item(cur.item or cur.item_name or cur.output_item or cur.requested_item or cur.wanted_item or cur.target_item or cur.name or cur.resource)
end
local function requested_count_from_order(o,item)
  if type(o)~="table" then return nil end
  local cur=o.current or o.request or o.task or o
  for _,k in ipairs({"missing_count","needed_count","need_count","required_count","target_count","requested_count","amount","quantity","count"}) do local n=tonumber(cur[k]); if n and n>0 then return n end end
  return nil
end
local function parse_blocker_need(pair,item)
  if not (pair and item) then return nil end
  local escaped=item:gsub("%-","%%-")
  for _,field in ipairs({"blocker","last_blocker","emergency_blocker","priority_blocker","status","last_status"}) do
    local s=tostring(pair[field] or "")
    local have,need=s:match(escaped.."%s*%((%d+)%s*/%s*(%d+)%)")
    if need then return tonumber(need) end
    have,need=s:match("lacks%s+"..escaped.."%s*%((%d+)%s*/%s*(%d+)%)")
    if need then return tonumber(need) end
  end
  return nil
end
local function active_request(pair)
  if not pair then return nil end
  local q=pair.order_queue_0469
  local o=(q and q.current) or pair.active_order_0469
  local item=normalize_item(o)
  local kind=lower(type(o)=="table" and (o.kind or o.type or o.source or o.key) or "")
  -- A real 0647 prerequisite outranks targetless automatic ammo fetching.
  -- 0527 wraps the dispatcher, so stale ammo intent otherwise wins each pulse.
  -- Never seize an explicit order, a real combat duty or physical custody.
  local recipe=pair.infrastructure_recipe_request_0647
  local gate=pair.local_infrastructure_gate_0640
  local routine_ammo=type(o)=="table" and o.source=="emergency_acquire"
      and type(item)=="string" and item:find("magazine",1,true)~=nil
      and not o.target
  if type(recipe)=="table" and type(gate)=="table"
      and gate.state=="waiting-recipe-material" and gate.item==recipe.item
      and type(recipe.missing)=="string" and gate.missing==recipe.missing
      and (not o or routine_ammo or item==recipe.missing)
      and not (valid(pair.combat_target) or pair.defense_task_0259
        or pair.combat_muster_order or pair.direct_acquisition_custody_0513
        or pair.machine_logistics_custody_0528 or pair.construction_custody_0338
        or pair.construction_task_0338 or pair.inventory_transfer_custody_0687
        or pair.emergency_facility_feed_custody_0357
        or pair.energy_family_custody_0707 or pair.item_family_custody_0702) then
    local count=1
    for _,ingredient in ipairs(recipe.ingredients or {}) do
      if ingredient.name==recipe.missing then
        count=math.max(1,tonumber(ingredient.count) or 1)
        break
      end
    end
    return {item=recipe.missing,count=count,source="infrastructure-recipe-0647"}
  end
  if item and (kind=="" or kind:find("logistic",1,true) or kind:find("supply",1,true) or kind:find("gather",1,true) or kind:find("acqui",1,true) or kind:find("scavenge",1,true) or kind:find("emergency",1,true) or kind:find("construction",1,true) or kind:find("craft",1,true)) then
    return {item=item,count=requested_count_from_order(o,item) or parse_blocker_need(pair,item) or 1,source="order-queue"}
  end
  for _,field in ipairs({"active_supply_request","supply_request","logistic_requested_item","requested_item","scavenge","inventory_scan","emergency_craft","station_crafting_task_0337","direct_acquisition_task_0336","active_acquisition_0333"}) do
    item=normalize_item(pair[field])
    if item then return {item=item,count=requested_count_from_order(pair[field],item) or parse_blocker_need(pair,item) or 1,source=field} end
  end
  local mode=lower(pair.mode or "")
  if mode:find("ammo",1,true) or mode:find("survival%-ammo") then return {item="firearm-magazine",count=parse_blocker_need(pair,"firearm-magazine") or 10,source="mode-ammo"} end
  if mode:find("repair",1,true) then return {item="repair-pack",count=parse_blocker_need(pair,"repair-pack") or 1,source="mode-repair"} end
  local op=pair.independent_emergency_operation_0184 or pair.independent_emergency_operation or pair.emergency_operation
  item=normalize_item(op and (op.last_item or op.requested_item or op.item or op.item_name))
  if item then return {item=item,count=requested_count_from_order(op,item) or parse_blocker_need(pair,item) or 1,source="emergency-operation"} end
  return nil
end
local function active_requested_item(pair) local req=active_request(pair); return req and req.item or nil end

local function station_count(pair,item)
  if not (valid_pair(pair) and item) then return 0 end
  if type(_G.tech_priests_0358_station_item_count)=="function" then local ok,n=pcall(_G.tech_priests_0358_station_item_count,pair,item); if ok then return tonumber(n) or 0 end end
  local inv=pair.station.get_inventory and pair.station.get_inventory(defines.inventory.chest)
  if inv and inv.valid then local ok,n=pcall(function() return inv.get_item_count(item) end); if ok then return tonumber(n) or 0 end end
  return 0
end

local function read_bool_setting(name,fallback)
  if type(_G.tech_priests_runtime_setting_bool_0626)=="function" then
    local ok,value=pcall(_G.tech_priests_runtime_setting_bool_0626,name,fallback)
    if ok then return value==true end
  end
  local s=settings and settings.global and settings.global[name]
  if s and s.value~=nil then return s.value==true end
  return fallback==true
end

local function skip_wired_inventory_sources_enabled()
  return read_bool_setting("tech-priests-skip-wired-inventory-sources",true)
end

local function connector_has_connections(connector)
  if not connector then return false end
  local ok_count,count=pcall(function() return connector.connection_count end)
  if ok_count and tonumber(count) and tonumber(count)>0 then return true end
  local ok_connections,connections=pcall(function() return connector.connections end)
  if ok_connections and type(connections)=="table" and next(connections)~=nil then return true end
  return false
end

local function entity_has_circuit_wire(entity)
  if not valid(entity) then return false end
  local ids={}
  local wire_connector_id=defines and defines.wire_connector_id or nil
  if wire_connector_id then
    for _,name in ipairs({"circuit_red","circuit_green","combinator_input_red","combinator_input_green","combinator_output_red","combinator_output_green"}) do
      local id=wire_connector_id[name]
      if id then ids[#ids+1]=id end
    end
  end
  if #ids>0 and entity.get_wire_connector then
    for _,id in ipairs(ids) do
      local ok,connector=pcall(function() return entity.get_wire_connector(id,false) end)
      if ok and connector_has_connections(connector) then return true end
    end
  end
  local ok_connected,connected=pcall(function() return entity.circuit_connected_entities end)
  if ok_connected and type(connected)=="table" then
    for _,list in pairs(connected) do
      if valid(list) then return true end
      if type(list)=="table" and next(list)~=nil then return true end
    end
  end
  local wire_type=defines and defines.wire_type or nil
  if wire_type and entity.get_circuit_network then
    for _,wire in ipairs({wire_type.red,wire_type.green}) do
      if wire then
        local ok,network=pcall(function() return entity.get_circuit_network(wire) end)
        if ok and network then return true end
      end
    end
  end
  return false
end

local function source_blocked_by_wire(source)
  return skip_wired_inventory_sources_enabled() and entity_has_circuit_wire(source)
end

-- Bounded inventory discovery: only independently accessible stock slots.
-- Lua defines.inventory contains machine inputs, fuel, research and output.
-- Scanning every ID on every nearby machine both wastes UPS and can remove
-- another owner's committed physical ingredients.
local function inventory_probe_ids()
  if general_inventory_ids_cache then return general_inventory_ids_cache end
  local d=defines and defines.inventory or {}
  local ids={d.chest,d.car_trunk,d.spider_trunk,d.cargo_wagon,
    d.character_corpse}
  general_inventory_ids_cache={}
  for _,id in ipairs(ids) do
    if id then general_inventory_ids_cache[#general_inventory_ids_cache+1]=id end
  end
  return general_inventory_ids_cache
end
local function inventory_id_allowed(source,inv_id)
  if not (valid(source) and inv_id) then return false end
  local d=defines and defines.inventory or {}
  local kind=source.type
  if kind=="container" or kind=="logistic-container" then
    return inv_id==d.chest
  elseif kind=="car" then return inv_id==d.car_trunk
  elseif kind=="spider-vehicle" then return inv_id==d.spider_trunk
  elseif kind=="cargo-wagon" then return inv_id==d.cargo_wagon
  elseif kind=="character-corpse" then return inv_id==d.character_corpse end
  return false
end
local function eligible_source(pair,source)
  if not (valid_pair(pair) and valid(source)
      and source~=pair.station and source~=pair.priest
      and source.surface==pair.station.surface) then return false end
  local f=source.force
  return not f or f==pair.station.force or f.name=="neutral"
end
local function source_inventory_by_id_unchecked(source, inv_id)
  if source and source.get_inventory and inventory_id_allowed(source,inv_id) then
    local ok,inv=pcall(function() return source.get_inventory(inv_id) end)
    if ok and inv and inv.valid then return inv end
  end
  return nil
end

local function source_inventory(source,inv_id)
  if not valid(source) then return nil end
  if source_blocked_by_wire(source) then stat("wired-source-skipped-0527"); return nil end
  if inv_id ~= nil then
    return source_inventory_by_id_unchecked(source,inv_id),inv_id
  end
  if not (defines and defines.inventory and source.get_inventory) then return nil end
  local ids=inventory_probe_ids()
  for _,id in ipairs(ids) do if id then local inv=source_inventory_by_id_unchecked(source,id); if inv then return inv,id end end end
  return nil
end
local function inventory_count(inv,item) if not (inv and inv.valid and item) then return 0 end local ok,n=pcall(function() return inv.get_item_count(item) end); return ok and (tonumber(n) or 0) or 0 end
local function deposit_to_station(pair,item,count)
  if not (valid_pair(pair) and item and count and count>0) then return 0 end
  if type(_G.tech_priests_safe_deposit_item)=="function" then local ok,did=pcall(_G.tech_priests_safe_deposit_item,pair,item,count,"logistics-fetch-0527"); if ok and did then return count end end
  if type(_G.tech_priests_0358_try_deposit_to_station)=="function" then local ok,inserted=pcall(_G.tech_priests_0358_try_deposit_to_station,pair,item,count,"logistics-fetch-0527"); if ok then return tonumber(inserted) or 0 end end
  local inv=pair.station.get_inventory and pair.station.get_inventory(defines.inventory.chest)
  if inv and inv.valid then local ok,inserted=pcall(function() return inv.insert({name=item,count=count}) end); if ok then return tonumber(inserted) or 0 end end
  return 0
end

local function catalog_storage_source(pair,item)
  if not (valid_pair(pair) and item) then return nil end
  local catalog=rawget(_G,"TechPriestsStationCatalog")
    or package.loaded["scripts.core.station_catalog"]
  if catalog and type(catalog.inventory_candidates)=="function" then
    local radius=tonumber(pair.radius) or 24
    if type(_G.get_station_operating_radius)=="function" then
      local ok,value=pcall(_G.get_station_operating_radius,pair.station)
      if ok and tonumber(value) then radius=tonumber(value) end
    end
    radius=math.max(8,radius)
    local ok,candidates=pcall(catalog.inventory_candidates,pair,radius,
      {"container","logistic-container","car","spider-vehicle",
        "cargo-wagon","character-corpse"})
    if ok and type(candidates)=="table" then
      local best
      for _,entity in ipairs(candidates) do
        if eligible_source(pair,entity) then
          local distance=dist_sq(entity.position,pair.station.position)
          if distance<=radius*radius then
            local inventory,inventory_id=source_inventory(entity)
            local count=inventory_count(inventory,item)
            if count>0 and (not best or distance<best.station_distance_sq) then
              -- source_inventory retains this executor's six general-source
              -- types and live wire policy; machine buffers stay with their
              -- existing physical output owners.
              best={kind="known-storage-0327",source=entity,inventory_id=inventory_id,item_name=item,
                count=count,station_distance_sq=distance}
            end
          end
        end
      end
      return best,true
    end
  end
  -- A missing requested item does not invalidate spatial knowledge. Read
  -- the existing catalog only: its find/get helpers can initiate a complete
  -- station scan, which previously ran again on nearly every dispatch pulse.
  local root=storage and storage.tech_priests and storage.tech_priests.station_catalog_0327
  local unit=station_unit(pair)
  local cat=root and root.stations and (root.stations[unit] or root.stations[tostring(unit)])
  local rec=cat and cat.storage_items and cat.storage_items[item]
  if rec then
    -- A retained snapshot may still mention a moved source. Match the live
    -- station radius used by the catalog, and rank current positions rather
    -- than distances recorded when the snapshot was made.
    local radius=tonumber(pair.radius) or 24
    if type(_G.get_station_operating_radius)=="function" then
      local ok,r=pcall(_G.get_station_operating_radius,pair.station)
      if ok and tonumber(r) then radius=tonumber(r) end
    end
    radius=math.max(8,radius)
    local best=nil
    for _,inst in ipairs(rec.instances or {}) do
      if inst and eligible_source(pair,inst.entity) then
        local d=dist_sq(inst.entity.position,pair.station.position)
        if d<=radius*radius then
          local inv=source_inventory(inst.entity,inst.inventory_id)
          local n=inventory_count(inv,item)
          if n>0 and (not best or d<best.distance_sq) then
            best={entity=inst.entity,inventory_id=inst.inventory_id,count=n,distance_sq=d}
          end
        end
      end
    end
    if best then return {kind="known-storage-0327",source=best.entity,inventory_id=best.inventory_id,item_name=item,count=best.count or 1,station_distance_sq=best.distance_sq or 0} end
    if eligible_source(pair,rec.entity) then
      local d=dist_sq(rec.entity.position,pair.station.position)
      if d<=radius*radius then
        local inv=source_inventory(rec.entity,rec.inventory_id)
        local n=inventory_count(inv,item)
        if n>0 then return {kind="known-storage-0327",source=rec.entity,inventory_id=rec.inventory_id,item_name=item,count=n,station_distance_sq=d} end
      end
    end
  end
  return nil
end
local function loose_ground_source(pair,item)
  if not (valid_pair(pair) and item) then return nil end
  local r=tonumber(pair.radius) or 24
  if type(_G.get_station_operating_radius)=="function" then local ok,rr=pcall(_G.get_station_operating_radius,pair.station); if ok and tonumber(rr) then r=tonumber(rr) end end
  r=math.max(8,math.min(M.search_radius_max,tonumber(r) or 24))
  local p=pair.station.position
  local ents=routed_find(pair.station.surface,{area={{p.x-r,p.y-r},{p.x+r,p.y+r}},type="item-entity",limit=128},"pickup","pickup:"..tostring(pair.station.surface.index)..":"..tostring(pair.station.force.index)..":"..tostring(station_unit(pair) or "?")..":"..tostring(item),60*4)
  local best,bd=nil,nil
  for _,e in pairs(ents or {}) do if valid(e) and e.stack and e.stack.valid_for_read and e.stack.name==item then local d=dist_sq(e.position,pair.station.position); if not bd or d<bd then best,bd=e,d end end end
  if best then return {kind="loose-ground-item-0527",source=best,item_name=item,count=best.stack and best.stack.count or 1,station_distance_sq=bd or 0} end
  return nil
end
local function nearby_storage_source(pair,item)
  if not (valid_pair(pair) and item) then return nil end
  local r=tonumber(pair.radius) or M.search_radius_default
  if type(_G.get_station_operating_radius)=="function" then local ok,rr=pcall(_G.get_station_operating_radius,pair.station); if ok and tonumber(rr) then r=tonumber(rr) end end
  r=math.max(8,math.min(M.search_radius_max,tonumber(r) or M.search_radius_default))
  local p=pair.station.position
  local types=inventory_source_entity_types()
  local function discover()
    -- Complete typed membership is seeded once by 0587, independently of
    -- requested item and live stock. A truncated or budget-skipped query
    -- must never become the permanent known-source list.
    local ok,entities=pcall(function()
      return pair.station.surface.find_entities_filtered{
        area={{p.x-r,p.y-r},{p.x+r,p.y+r}},type=types}
    end)
    if ok and type(entities)=="table" then
      stat("typed-inventory-source-scan-0527")
      return entities
    end
    return nil
  end
  local economy=rawget(_G,"TechPriestsEfficiencyEconomy0587")
  if not economy then
    local ok,mod=pcall(require,"scripts.core.efficiency_economy_0587")
    if ok then economy=mod end
  end
  local ents
  if economy and type(economy.source_candidates)=="function" then
    ents=economy.source_candidates(pair,r,"inventory-fetch-0527",types,
      "same-or-neutral",discover)
  else
    -- Isolated callers without the event/cache owner retain their original
    -- discovery behavior; the installed runtime uses the shared authority.
    ents=discover()
  end
  local best,best_inv,best_inv_id,best_count,best_score,best_d=nil,nil,nil,nil,nil,nil
  local ids=inventory_probe_ids()
  for _,e in pairs(ents or {}) do
    if eligible_source(pair,e) then
      local d_station=dist_sq(e.position,pair.station.position)
      if d_station<=r*r then
        if source_blocked_by_wire(e) then
          stat("wired-source-skipped-0527")
        else
          for _,inv_id in ipairs(ids) do
            local inv=source_inventory_by_id_unchecked(e,inv_id)
            local n=inventory_count(inv,item)
            if n>0 then
              local score=dist_sq(e.position,pair.priest.position)+(d_station*0.10)
              if not best_score or score<best_score then best,best_inv,best_inv_id,best_count,best_score,best_d=e,inv,inv_id,n,score,d_station end
            end
          end
        end
      end
    end
  end
  if best then stat("nearby-storage-fallback-hit"); return {kind="nearby-storage-0659",source=best,inventory_id=best_inv_id,item_name=item,count=best_count or 1,station_distance_sq=best_d or 0} end
  stat("nearby-storage-fallback-miss"); return nil
end
local function known_fetch_source(pair,item)
  local source,covered=catalog_storage_source(pair,item)
  if source then return source end
  if not covered then
    source=nearby_storage_source(pair,item)
    if source then return source end
  end
  return loose_ground_source(pair,item)
end

local function publish_leaf(pair,src,item,phase)
  local label
  if phase=="deposited" then label="Fetched "..safe(item).." from "..safe(src.source and src.source.name) else label="Fetching "..(clean_item(item) or safe(item)).." from "..safe(src.source and src.source.name) end
  pair.active_leaf_task_0655={version=M.version,tick=now(),family="logistics",phase=phase or "fetch-source",item=item,label=label,target_name=src.source and src.source.name,target_unit=src.source and src.source.unit_number,x=src.source and src.source.position.x,y=src.source and src.source.position.y,source="logistics_fetch_executor_0527"}
  pair.actual_task_status_0655=pair.active_leaf_task_0655
  pair.current_work_target_0655=src.source
  pair.target=src.source
end
local function request_move(pair,src,item)
  if not (valid_pair(pair) and src and valid(src.source)) then return false end
  local pos=src.source.position
  -- 0418 alone owns the live movement lease and engine command. A fetch
  -- must not prewrite its request table (or issue a fallback set_command):
  -- both paths bypass the original 0338 rail builder and recovery routes.
  local move=rawget(_G,"tech_priests_request_movement_0418")
  if type(move)~="function" then return false end
  local called,accepted=pcall(move,pair,pos,"known-source-fetch-0527",{
    owner="logistics-fetch-0527",priority=M.fetch_priority,
    ttl=M.fetch_ttl,radius=1.15,contact_target_1514=src.source,contact_reach_1514=math.sqrt(M.pickup_radius_sq),
    distraction=defines and defines.distraction and defines.distraction.none or nil})
  if not(called and accepted==true) then return false end
  -- 0418 may accept an already-owned same-destination request without
  -- transferring its lease to logistics. Such a route is NOT our fetch.
  local live=pair.movement_request_0418
  local goal=live and (live.ground_route_final_destination or live)
  if not(live and live.owner=="logistics-fetch-0527"
      and live.reason=="known-source-fetch-0527" and goal
      and type(goal.x)=="number" and type(goal.y)=="number"
      and math.abs(goal.x-pos.x)<0.5 and math.abs(goal.y-pos.y)<0.5)
  then return false end
  do
    pair.mode="moving-to-known-source"
    pair.logistics_fetch_0527={phase="moving-to-source",item=item,source=src.source,source_unit=src.source.unit_number,source_name=src.source.name,inventory_id=src.inventory_id,source_kind=src.kind,x=pos.x,y=pos.y,tick=now()}
    pair.logistics_fetch_0526=pair.logistics_fetch_0527
    publish_leaf(pair,src,item,"moving-to-source")
    record(pair,"move-to-known-source",tostring(item).." from "..tostring(src.source.name).."#"..tostring(src.source.unit_number or "?").." kind="..safe(src.kind))
    return true
  end
  return false
end

function M.service_pair(pair,reason)
  local r=M.root(); if r.enabled==false or not valid_pair(pair) then return false,"disabled-or-invalid" end
  if valid(pair.combat_target) then return false,"combat-has-priority" end
  local req=active_request(pair); local item=req and req.item or nil
  if not item then
    local release=rawget(_G,"tech_priests_release_owned_movement_1514")
    if release then release(pair,"logistics-fetch-0527","fetch-no-item-intent-1514") end
    return false,"no-item-intent"
  end
  local have_station=station_count(pair,item)
  local need_total=math.max(1,tonumber(req.count) or 1)
  local need_remaining=math.max(1,need_total-have_station)
  if have_station>=need_total then
    local release=rawget(_G,"tech_priests_release_owned_movement_1514")
    if release then release(pair,"logistics-fetch-0527","fetch-already-satisfied-1514") end
    return false,"already-in-station"
  end
  -- An already admitted 0338 rail build owns the original Magos until its
  -- source, carried rail and destination are reconciled. The generic
  -- fetcher may not redirect its priest or debit unrelated storage mid-build.
  local mission=pair.remote_rail_outpost_0835
  local pending=mission and mission.pending_rail_0836
  local builder=pair.construction_task_0338
  local custody=pair.construction_custody_0338
  if pending and pending.request and (
      (builder and builder.request_value==pending.request)
      or (custody and custody.request_value==pending.request))
  then return false,"original-rail-builder-owns-physical-work" end
  local src=known_fetch_source(pair,item)
  if not (src and valid(src.source)) then return false,"no-known-fetch-source" end
  local key=tostring(station_unit(pair))..":"..tostring(item)..":"..tostring(src.source.unit_number or src.source.name)..":"..safe(src.inventory_id or src.kind)
  if (r.cooldowns[key] or 0)>now() then return false,"cooldown" end
  local d2=dist_sq(pair.priest.position,src.source.position)
  if d2 > M.pickup_radius_sq then
    local moved=request_move(pair,src,item)
    if not moved then r.cooldowns[key]=now()+math.min(M.cooldown_ticks,60); record(pair,"movement-request-failed-0527",tostring(item).." from "..tostring(src.source.name).."#"..tostring(src.source.unit_number or "?")); return false,"movement-request-failed" end
    return true, "moving-to-known-source"
  end
  local removed=0; local inv=nil
  if src.kind=="loose-ground-item-0527" then
    local stack=src.source.stack
    local have=(stack and stack.valid_for_read and stack.name==item) and (tonumber(stack.count) or 0) or 0
    if have<=0 then r.cooldowns[key]=now()+M.cooldown_ticks; return false,"source-empty" end
    local want=math.max(1,math.min(M.max_fetch_per_trip,need_remaining,have)); removed=want
    local left=have-want
    if left<=0 then pcall(function() src.source.destroy() end) else pcall(function() stack.count=left end) end
  else
    inv=source_inventory(src.source,src.inventory_id)
    if not (inv and inv.valid) then r.cooldowns[key]=now()+M.cooldown_ticks; return false,"no-source-inventory" end
    local have=M.spendable_source_count(src.source,item,inventory_count(inv,item))
    if have<=0 then r.cooldowns[key]=now()+M.cooldown_ticks; return false,"source-empty" end
    local want=math.max(1,math.min(M.max_fetch_per_trip,need_remaining,have))
    pcall(function() removed=inv.remove({name=item,count=want}) end); removed=tonumber(removed) or 0
  end
  if removed<=0 then r.cooldowns[key]=now()+M.cooldown_ticks; return false,"remove-failed" end
  local inserted=deposit_to_station(pair,item,removed)
  if inserted<removed then if inv and inv.valid then pcall(function() inv.insert({name=item,count=removed-inserted}) end) else pcall(function() pair.station.surface.spill_item_stack{position=pair.priest.position,stack={name=item,count=removed-inserted},force=pair.station.force,allow_belts=false} end) end end
  pair.logistics_fetch_0527={phase="deposited",item=item,count=inserted,requested=need_total,remaining_after=math.max(0,need_total-station_count(pair,item)),source_name=src.source.name,source_unit=src.source.unit_number,source_kind=src.kind,inventory_id=src.inventory_id,tick=now()}
  pair.logistics_fetch_0526=pair.logistics_fetch_0527
  if inserted>0 then
    local release=rawget(_G,"tech_priests_release_owned_movement_1514")
    if release then release(pair,"logistics-fetch-0527","fetch-deposited-1514") end
    if req.source=="infrastructure-recipe-0647" then
      if normalize_item(pair.scavenge)==item then pair.scavenge=nil end
      if normalize_item(pair.inventory_scan)==item then pair.inventory_scan=nil end
      if normalize_item(pair.logistic_requested_item)==item then
        pair.logistic_requested_item=nil; pair.logistic_requested_count=nil
      end
    else
      pair.scavenge=nil; pair.inventory_scan=nil; pair.logistic_requested_item=nil
    end
    publish_leaf(pair,src,item,"deposited")
    record(pair,"fetched-known-source",tostring(item).." x"..tostring(inserted).." from "..tostring(src.source.name).."#"..tostring(src.source.unit_number or "?").." need="..tostring(need_total).." source="..tostring(req.source or "?").." kind="..safe(src.kind))
    return true,"fetched-known-source"
  end
  return false,"deposit-failed"
end

local function patch_dispatcher()
  local okD,D=pcall(require,"scripts.core.single_dispatcher_0510")
  if not (okD and D and type(D.service_pair)=="function") or D.TECH_PRIESTS_0527_FETCH_WRAPPED then return false end
  D.TECH_PRIESTS_0527_FETCH_WRAPPED=true
  D.TECH_PRIESTS_0527_PRE_SERVICE_PAIR=D.service_pair
  D.service_pair=function(pair,reason,...)
    local r=M.root()
    if r.enabled~=false and r.dispatcher_priority_fetch~=false and valid_pair(pair) then
      local acted,why=M.service_pair(pair,reason or "dispatcher-0527")
      if acted then
        pair.dispatcher_0510=pair.dispatcher_0510 or {}; pair.dispatcher_0510.tick=now(); pair.dispatcher_0510.action="logistics-fetch"; pair.dispatcher_0510.family="logistics"; pair.dispatcher_0510.reason=tostring(why or "known-source-fetch-0527"); pair.dispatcher_0510.acted=true; pair.dispatcher_0510.result=tostring(why or "known-source-fetch-0527")
        if type(_G.tech_priests_0507_action_claim)=="function" then pcall(_G.tech_priests_0507_action_claim,pair,"logistics-fetch","logistics_fetch_executor_0527",why or "known-source-fetch") end
        return true,why
      end
    end
    return D.TECH_PRIESTS_0527_PRE_SERVICE_PAIR(pair,reason,...)
  end
  return true
end
function M.describe_pair(pair)
  if not valid_pair(pair) then return "invalid pair" end
  local item=active_requested_item(pair); local src=item and known_fetch_source(pair,item) or nil; local fetch=pair.logistics_fetch_0527 or pair.logistics_fetch_0526 or {}
  return "enabled="..tostring(M.root().enabled).." item="..tostring(item or "none").." station_count="..tostring(item and station_count(pair,item) or 0).." source="..tostring(src and src.source and (src.source.name.."#"..tostring(src.source.unit_number or "?")) or "none").." source_kind="..safe(src and src.kind).." fetch="..tostring(fetch.phase or "none")
end
local function wrap_diagnostics()
  local diag=rawget(_G,"TECH_PRIESTS_DIAGNOSTICS_BEHAVIOR_AUTHORITY_0468") or rawget(_G,"TechPriestsEmergencyDiagnostics0468")
  if not (diag and type(diag.pair_dump_lines)=="function") or diag.logistics_fetch_0527_wrapped then return false end
  local prev=diag.pair_dump_lines; diag.logistics_fetch_0527_wrapped=true
  diag.pair_dump_lines=function(...)
    local lines=prev(...); lines=type(lines)=="table" and lines or {}; local r=M.root()
    lines[#lines+1]="PAIR-DUMP-0468 LOGISTICS-FETCH-0527 BEGIN enabled="..tostring(r.enabled).." fetched="..safe(r.stats["fetched-known-source"] or 0).." moves="..safe(r.stats["move-to-known-source"] or 0)
    for _,pair in pairs(pair_map()) do if valid_pair(pair) then lines[#lines+1]="PAIR-DUMP-0468 logistics-fetch["..safe(station_unit(pair)).."] "..M.describe_pair(pair) end end
    for i=math.max(1,#r.recent-8),#r.recent do local ev=r.recent[i]; if ev then lines[#lines+1]="PAIR-DUMP-0468 logistics-fetch.recent["..tostring(i).."] tick="..safe(ev.tick).." event="..safe(ev.event).." station="..safe(ev.station).." priest="..safe(ev.priest).." "..safe(ev.detail) end end
    lines[#lines+1]="PAIR-DUMP-0468 LOGISTICS-FETCH-0527 END"; return lines
  end
  return true
end
function M.install()
  M.root(); patch_dispatcher(); wrap_diagnostics(); _G.TECH_PRIESTS_LOGISTICS_FETCH_EXECUTOR_0527=M
  if log then log("[Tech-Priests 0.1.659] universal physical logistics fetch executor loaded; broadened nearby inventory scavenging replaces duplicate 0658") end
  return true
end
return M
