-- scripts/core/station_supply_satisfaction_0639.lua
-- Tech Priests 0.1.648
--
-- Stale survival-supply satisfaction clearer.
--
-- The 0.1.637 live logs showed stations still advertising the ammo-needs writ
-- after the player had supplied ammunition.  The stale state lived in old
-- emergency/supply fields such as survival-ammo, last_item=firearm-magazine, and
-- blocker="station lacks firearm-magazine (0/1)" while the actual work stack had
-- moved on to unrelated raw-resource acquisition.  This module does not add a new
-- behavior tree branch; it only reconciles already-satisfied critical supply
-- requests against station-owned inventory and clears the obsolete request/icon
-- state.

local M = {}
M.version = "0.1.648"
M.storage_key = "station_supply_satisfaction_0639"
M.tick_interval = 37
M.max_pairs_per_pulse = 32
M.log_interval = 600

local CRITICAL = {
  ["firearm-magazine"] = true,
  ["piercing-rounds-magazine"] = true,
  ["uranium-rounds-magazine"] = true,
  ["repair-pack"] = true,
  ["sacred-machine-oil"] = true,
  ["machine-maintenance-litany"] = true,
  ["ritual-of-machine-appeasement"] = true,
}

local AMMO_EQUIVALENTS = {
  ["firearm-magazine"] = true,
  ["piercing-rounds-magazine"] = true,
  ["uranium-rounds-magazine"] = true,
}

local function now() return game and game.tick or 0 end
local function valid(e) return e and e.valid end
local function safe(v) if v == nil then return "nil" end local ok, s = pcall(function() return tostring(v) end); return ok and s or "?" end
local function lower(v) return string.lower(tostring(v or "")) end
local function valid_pair(pair) return type(pair) == "table" and valid(pair.station) end
local function pair_map() return storage and storage.tech_priests and storage.tech_priests.pairs_by_station or {} end
local function station_unit(pair) return pair and (pair.station_unit or (valid(pair.station) and pair.station.unit_number)) or nil end

local function root()
  storage.tech_priests = storage.tech_priests or {}
  storage.tech_priests[M.storage_key] = storage.tech_priests[M.storage_key] or { version = M.version, enabled = true, stats = {}, recent = {}, last_log = {} }
  local r = storage.tech_priests[M.storage_key]
  r.version = M.version
  if r.enabled == nil then r.enabled = true end
  r.stats = r.stats or {}
  r.recent = r.recent or {}
  r.last_log = r.last_log or {}
  return r
end

local function stat(name, n)
  local r = root()
  r.stats[name] = (tonumber(r.stats[name]) or 0) + (n or 1)
end

local function record(action, pair, detail, force)
  local r = root()
  local su = safe(station_unit(pair))
  local ev = { tick = now(), action = tostring(action or "event"), station = su, detail = tostring(detail or "") }
  r.recent[#r.recent + 1] = ev
  while #r.recent > 80 do table.remove(r.recent, 1) end
  stat(action)
  local key = tostring(action) .. ":" .. su
  local last = tonumber(r.last_log[key] or -1000000) or -1000000
  if force or now() - last >= M.log_interval then
    r.last_log[key] = now()
    if log then log("[Tech-Priests 0.1.639] " .. safe(action) .. " station=" .. su .. " " .. safe(detail)) end
  end
end

local function item_exists(name)
  return name and prototypes and prototypes.item and prototypes.item[name] ~= nil
end

local function canonical_item(item)
  if item == "ammo" then return "firearm-magazine" end
  if item == "repair" then return "repair-pack" end
  return item
end

local function item_from(v)
  if type(v) == "string" then return canonical_item(v) end
  if type(v) ~= "table" then return nil end
  return canonical_item(v.item or v.item_name or v.name or v.output_item or v.wanted_item or v.requested_item or v.kind)
end

local function item_matches(v, item)
  local found = item_from(v)
  if found == item then return true end
  if AMMO_EQUIVALENTS[item] and found and AMMO_EQUIVALENTS[found] then return true end
  return false
end

local function critical_item(item)
  item = canonical_item(item)
  return item and CRITICAL[item] == true
end

local function safe_count(inv, item)
  if not (inv and inv.valid and item) then return 0 end
  local ok, count = pcall(function() return inv.get_item_count(item) end)
  return ok and (tonumber(count) or 0) or 0
end

local function safe_get_inventory(entity, inv_id)
  if not (valid(entity) and entity.get_inventory and inv_id) then return nil end
  local ok, inv = pcall(function() return entity.get_inventory(inv_id) end)
  if ok and inv and inv.valid then return inv end
  return nil
end

local function add_inventory(out, seen, inv, source)
  if inv and inv.valid and not seen[tostring(inv)] then
    out[#out + 1] = { inv = inv, source = source or "inventory" }
    seen[tostring(inv)] = true
  end
end

local function station_owned_sources(pair)
  local out, seen = {}, {}
  if not valid_pair(pair) then return out end

  if type(rawget(_G, "tech_priests_inventory_steward_sources_for_pair")) == "function" then
    local ok, sources = pcall(rawget(_G, "tech_priests_inventory_steward_sources_for_pair"), pair)
    if ok and type(sources) == "table" then
      for _, src in ipairs(sources) do
        if src and src.inv and src.inv.valid then add_inventory(out, seen, src.inv, src.source or src.inventory_id or "steward") end
      end
    end
  end

  -- Fallback-only source.  For satisfaction checks we may read the station chest;
  -- generic insertion is still owned by the 0.1.638 deposit safety guard.
  if defines and defines.inventory then
    add_inventory(out, seen, safe_get_inventory(pair.station, defines.inventory.chest), "station-chest")
  end

  return out
end

local function available_count(pair, item, sources)
  if not (valid_pair(pair) and item_exists(item)) then return 0 end
  sources=sources or station_owned_sources(pair)
  local total = 0
  for _, src in ipairs(sources) do total = total + safe_count(src.inv, item) end
  if total > 0 then return total end
  -- Any magazine satisfies the generic survival-ammo icon/request.
  if item == "firearm-magazine" then
    for alt in pairs(AMMO_EQUIVALENTS) do
      if alt ~= item and item_exists(alt) then
        for _, src in ipairs(sources) do total = total + safe_count(src.inv, alt) end
      end
    end
    if type(rawget(_G, "tech_priests_0293_proxy_has_ammo")) == "function" then
      local ok, has = pcall(rawget(_G, "tech_priests_0293_proxy_has_ammo"), pair)
      if ok and has then total = total + 1 end
    end
  end
  return total
end

local function no_ammo_task(task)
  if type(task) ~= "table" then return false end
  local text = lower(task.subtype or "") .. " " .. lower(task.reason or "") .. " " .. lower(task.kind or "")
  return text:find("no%-ammo", 1, false) ~= nil or text:find("missing%-ammo", 1, false) ~= nil
end

local function acknowledge_ammunition(pair, reason)
  if not pair then return false end
  local changed = false
  local active = pair.active_task
  local active_0285 = pair.active_task_0285
  if no_ammo_task(active) then pair.active_task = nil; changed = true end
  if active_0285 ~= active and no_ammo_task(active_0285) then pair.active_task_0285 = nil; changed = true
  elseif active_0285 == active and no_ammo_task(active_0285) then pair.active_task_0285 = nil end

  for _, field in ipairs({ "last_combat_fail_0293", "last_combat_fail_0295", "last_retreat_blocked_0294", "pinned_no_ammo_0295", "no_ammo_0295", "need_ammunition" }) do
    if pair[field] ~= nil then pair[field] = nil; changed = true end
  end
  pair.last_combat_fail_tick_0293 = nil
  pair.last_combat_fail_tick_0295 = nil
  pair.next_ammo_supply_retry_tick_0295 = 0
  pair.next_no_ammo_prime_retry_0472 = 0
  pair.next_proxy_ammo_load_tick_0472 = 0
  pair.next_combat_service_tick_0293 = 0

  local loaded = false
  if type(rawget(_G, "load_proxy_from_station")) == "function" then
    local ok, did = pcall(rawget(_G, "load_proxy_from_station"), pair)
    loaded = ok and did == true
  end
  local mode = lower(pair.mode)
  if mode:find("no%-ammo", 1, false) or mode:find("missing%-ammo", 1, false) then
    pair.mode = valid(pair.combat_target) and "defending" or "idle"
    changed = true
  end
  pair.ammunition_available_0648 = { tick = now(), reason = reason, proxy_loaded = loaded }

  if type(rawget(_G, "tech_priests_overhead_status_0471_clear")) == "function" then
    pcall(rawget(_G, "tech_priests_overhead_status_0471_clear"), pair)
  end
  if type(rawget(_G, "tech_priests_emit_overhead_status_0473")) == "function" then
    pcall(rawget(_G, "tech_priests_emit_overhead_status_0473"), pair, "[item=firearm-magazine] ammunition received", { r = 0.20, g = 1.0, b = 0.24, a = 0.98 }, 75, 0.64, "station-supply-satisfaction-0648")
  end
  record("ammo-acknowledged-0648", pair, "proxy_loaded=" .. safe(loaded) .. " reason=" .. safe(reason), true)
  return changed or loaded
end

-- A physical repair/consecration/construction/transfer uses the requested
-- item as an input; owning that item is not completion of the work.
local MATERIAL_SOURCE_1516={emergency_acquire=true,doctrine_handle_no_source=true,
  maybe_supply_scavenge=true,start_scavenge_scan=true}
local function material_order(order)
  if type(order)~="table" or order.target or order.supply_target then return false end
  return (order.kind=="logistics" or order.kind=="scavenge")
    and MATERIAL_SOURCE_1516[order.source]==true
end
M.is_material_order=material_order
local function physical_custody(pair)
  return pair.direct_acquisition_custody_0513 or pair.machine_logistics_custody_0528
    or pair.item_family_custody_0702 or pair.inventory_transfer_custody_0687
    or pair.construction_custody_0338 or pair.repair_pack_custody_0516
    or pair.station_resupply_custody_1208
end
local function requested_items(pair)
  local out = {}
  local function add(item)
    item = canonical_item(item)
    if critical_item(item) then out[item] = true end
  end
  if not pair then return out end
  add(pair.logistic_requested_item)
  add(pair.requested_item)
  add(pair.last_item)
  add(item_from(pair.active_supply_request))
  add(item_from(pair.supply_request))
  add(pair.inventory_scan and item_from(pair.inventory_scan))
  add(pair.inventory_scan and item_from(pair.inventory_scan.request))
  add(item_from(pair.scavenge))
  if material_order(pair.active_order_0469) then add(item_from(pair.active_order_0469)) end
  local q = pair.order_queue_0469
  if q then
    if material_order(q.current) then add(item_from(q.current)) end
    for _,order in ipairs(q.pending or {})do
      if material_order(order)then add(item_from(order))end
    end
  end
  for _, op in ipairs({ pair.independent_emergency_operation_0184, pair.emergency_operation }) do
    if type(op) == "table" then
      add(op.last_item)
      local text = lower(op.phase or "") .. " " .. lower(op.last_blocker_0264 or "") .. " " .. lower(op.last_blocker_0266 or "") .. " " .. lower(op.last_blocker_0267 or "") .. " " .. lower(op.blocker or "")
      if text:find("survival%-ammo", 1, false) or text:find("firearm%-magazine", 1, false) or text:find("ammo", 1, true) then add("firearm-magazine") end
      if text:find("repair%-pack", 1, false) or text:find("survival%-repair", 1, false) then add("repair-pack") end
    end
  end
  return out
end

local function complete_order(q, order, item, reason)
  if not (q and order) then return false end
  q.history = q.history or {}
  q.history[#q.history + 1] = { key = order.key, kind = order.kind, item = order.item or item, status = "complete", reason = reason, tick = now() }
  while #q.history > 16 do table.remove(q.history, 1) end
  return true
end

local function clear_op(op, item)
  if type(op) ~= "table" then return false end
  local text = lower(op.phase or "") .. " " .. lower(op.last_blocker_0264 or "") .. " " .. lower(op.last_blocker_0266 or "") .. " " .. lower(op.last_blocker_0267 or "") .. " " .. lower(op.blocker or "")
  local matched = item_matches(op.last_item, item)
    or (item == "firearm-magazine" and (text:find("survival%-ammo", 1, false) or text:find("firearm%-magazine", 1, false) or text:find("ammo", 1, true)))
    or (item == "repair-pack" and (text:find("survival%-repair", 1, false) or text:find("repair%-pack", 1, false)))
  if not matched then return false end
  if not (op.last_blocker_0264 or op.last_blocker_0266 or op.last_blocker_0267
      or op.blocker or (lower(op.phase or ""):find("survival",1,true)
        and op.phase~="survival-satisfied"))then return false end
  op.last_blocker_0264 = nil
  op.last_blocker_0266 = nil
  op.last_blocker_0267 = nil
  op.blocker = nil
  op.satisfied_item_0639 = item
  op.satisfied_tick_0639 = now()
  if lower(op.phase or ""):find("survival", 1, true) then op.phase = "survival-satisfied" end
  return true
end

local function clear_request_state(pair,item,reason,have)
  if not (pair and item)then return false end
  local changed=false
  local function satisfied(v,extra_count)
    if not item_matches(v,item)then return false end
    local n=type(v)=="table" and (v.count or v.amount or v.required_count) or extra_count
    return have>=math.max(1,tonumber(n)or 1)
  end
  if satisfied(pair.logistic_requested_item,pair.logistic_requested_count)then pair.logistic_requested_item=nil;pair.logistic_requested_count=nil;changed=true end
  if satisfied(pair.requested_item)then pair.requested_item=nil;changed=true end
  if satisfied(pair.last_item)then pair.last_item=nil;changed=true end
  if satisfied(pair.active_supply_request)then pair.active_supply_request=nil;changed=true end
  if satisfied(pair.supply_request)then pair.supply_request=nil;changed=true end
  local carrying=physical_custody(pair)
  if not carrying then
    if pair.inventory_scan and (satisfied(pair.inventory_scan) or satisfied(pair.inventory_scan.request))then pair.inventory_scan=nil;changed=true end
    if satisfied(pair.scavenge)then pair.scavenge=nil;changed=true end
  end
  -- Durable acquisition/craft state is owned by its executor. A new stock
  -- receipt clears shortage conclusions, never destroys an in-flight job.
  local q=pair.order_queue_0469
  if q and not carrying then
    if material_order(q.current) and satisfied(q.current) then
      complete_order(q, q.current, item, reason)
      q.current.status = "complete"
      q.current.finished_tick = now()
      q.current.finish_reason = reason
      q.current = nil
      pair.active_order_0469 = nil
      changed = true
    end
    local keep = {}
    q.pending_keys = {}
    for _, order in ipairs(q.pending or {}) do
      if material_order(order) and satisfied(order) then
        complete_order(q, order, item, reason)
        changed = true
      elseif order then
        keep[#keep + 1] = order
        if order.key then q.pending_keys[order.key] = true end
      end
    end
    q.pending = keep
  end

  if clear_op(pair.independent_emergency_operation_0184, item) then changed = true end
  if clear_op(pair.emergency_operation, item) then changed = true end
  if AMMO_EQUIVALENTS[item] and acknowledge_ammunition(pair, reason) then changed = true end

  if changed then
    pair.last_supply_satisfied_0639 = { tick = now(), item = item, reason = reason }
    if pair.mode and lower(pair.mode):find("independent%-emergency", 1, false) then pair.mode = "returning" end
    record("satisfied-stale-supply-0639", pair, "item=" .. safe(item) .. " reason=" .. safe(reason), true)
  end
  return changed
end

-- Compatibility callers use the same live-stock, exact-count and custody rules.
function M.reconcile_item(pair,item,reason)
  item=canonical_item(item)
  if not valid_pair(pair) or not critical_item(item) or root().enabled==false then return false end
  local have=available_count(pair,item)
  if have<1 then return false end
  return clear_request_state(pair,item,reason or "station-supply-present-0639",have)
end

function M.item_satisfied(pair, item)
  item = canonical_item(item)
  if not critical_item(item) then return false end
  return available_count(pair, item) >= 1
end

function M.ammunition_available(pair, reason)
  if not valid_pair(pair) or available_count(pair, "firearm-magazine") < 1 then return false end
  return acknowledge_ammunition(pair, reason or "ammo-available-0648")
end

function M.service_pair(pair, reason)
  local r = root()
  if r.enabled == false then return false end
  if not valid_pair(pair) then return false end
  local changed = false
  local mode = lower(pair.mode)
  local sources
  local function count(item)
    -- Membership is shared only within this invocation; quantities stay live,
    -- including after the real proxy-ammo load changes a native inventory.
    sources=sources or station_owned_sources(pair)
    return available_count(pair,item,sources)
  end
  if (mode:find("no%-ammo",1,false) or mode:find("missing%-ammo",1,false)
      or no_ammo_task(pair.active_task) or no_ammo_task(pair.active_task_0285))
      and count("firearm-magazine")>=1 then
    if acknowledge_ammunition(pair, reason or "periodic-ammo-reconcile-0648") then changed = true end
  end
  for item in pairs(requested_items(pair)) do
    local have = count(item)
    if have >= 1 then
      if clear_request_state(pair,item,reason or "station-supply-present-0639",have)then
        changed = true
        stat("items_satisfied", 1)
      end
    else
      stat("items_still_missing", 1)
    end
  end
  return changed
end

local function event_pair(event)
  local entity = event and event.entity
  if entity and entity.valid and entity.unit_number then
    local pair=pair_map()[entity.unit_number]
    if pair and pair.station==entity then return pair end
  end
  local player = event and event.player_index and game and game.get_player(event.player_index) or nil
  local opened = player and player.opened or nil
  if opened and opened.valid and opened.object_name=="LuaEntity" and opened.unit_number then
    local pair=pair_map()[opened.unit_number]
    if pair and pair.station==opened then return pair end
  end
  return nil
end

local function on_inventory_interaction(event)
  local pair = event_pair(event)
  if pair then M.service_pair(pair, "inventory-interaction-0648") end
end

function M.service_all(reason,offered_budget)
  local r=root()
  if r.enabled==false then return 0,0,0 end
  local roster=pair_map()
  local n,changed,failed=0,0,0
  local limit=math.max(0,math.min(M.max_pairs_per_pulse,math.floor(tonumber(offered_budget)or M.max_pairs_per_pulse)))
  local first
  while n<limit do
    local cursor=r.service_cursor_1515
    if cursor~=nil and roster[cursor]==nil then cursor=nil end
    local key,pair=next(roster,cursor)
    if key==nil then key,pair=next(roster)end
    if key==nil or key==first then break end
    first=first or key
    r.service_cursor_1515=key;n=n+1
    if valid_pair(pair)then
      local ok,did=pcall(M.service_pair,pair,reason or "pulse")
      if ok and did then changed=changed+1 elseif not ok then failed=failed+1 end
    end
  end
  r.last_service_tick=now()
  r.stats.inspected_pairs_1515=(r.stats.inspected_pairs_1515 or 0)+n
  return changed,n,failed
end


function M.install()
  if M.installed then return true end
  local broker = rawget(_G, "TechPriestsRuntimeTickBroker0600")
  if not broker then local ok, found = pcall(require, "scripts.core.runtime_tick_broker"); if ok then broker = found end end
  local registry = rawget(_G, "TechPriestsRuntimeEventRegistry")
  if not registry then local ok, found = pcall(require, "scripts.core.runtime_event_registry"); if ok then registry = found end end
  if not (broker and type(broker.register_service) == "function"
    and registry and type(registry.on_event) == "function") then return false end
  local ok, service = pcall(broker.register_service, {
    name = "station_supply_satisfaction_0639",
    category = "inventory",
    interval = M.tick_interval,
    priority = 75,
    budget = M.max_pairs_per_pulse,
    dynamic_budget = false,
    fn = function(_,offered)
      local acted, processed, failed = M.service_all("broker",offered)
      return { processed = processed, acted = acted, blocked = 0, failed = failed, exhausted = processed >= M.max_pairs_per_pulse }
    end,
    note = "clear stale satisfied ammo/repair/supply writ states",
  })
  if not (ok and service) then return false end
  local event_route = true
  if defines and defines.events then
    local events = {}
    for _, name in ipairs({ "on_gui_closed", "on_player_fast_transferred" }) do
      if defines.events[name] then events[#events + 1] = defines.events[name] end
    end
    if #events > 0 then
      event_route = registry.on_event(events, on_inventory_interaction, nil,
        { owner = "station_supply_satisfaction_0639", route = "inventory-interaction", category = "inventory", priority = "late" })
    end
  end
  if not event_route then return false end
  root()
  _G.TechPriestsStationSupplySatisfaction0639 = M
  _G.tech_priests_writ_item_satisfied_0639 = M.item_satisfied
  _G.tech_priests_station_ammunition_available_0648 = M.ammunition_available
  if commands and commands.remove_command then pcall(commands.remove_command, "tp-supply-satisfaction-0639") end
  M.route_owner = "runtime-tick-broker+runtime-event-registry"
  M.installed = true
  if log then log("[Tech-Priests 0.1.674-dev] station supply satisfaction installed through canonical owners") end
  return true
end

return M
