-- scripts/core/movement_controller.lua
-- Tech Priests 0.1.429 unified ground movement controller / combat-movement leftover audit pass.
--
-- Design doctrine:
--   * One module owns ground-priest go-to-location commands.
--   * Other systems submit movement intent; they do not command the entity.
--   * Conversations, mining/work, crafting, and short post-snap stabilisation are
--     clamp bands. During those bands the priest stops/loiters instead of being
--     repeatedly repathed by older behavior code.
--   * Space-platform hover/pathing code is not rewritten here; this controller is
--     for normal ground Tech-Priest character movement.

local M = {}
local IntentTrace1512=require("scripts.core.movement_intent_trace_1512")
local Contact1514=require("scripts.core.interaction_contact_1514")

local TaskTransitionGovernor = nil
pcall(function() TaskTransitionGovernor = require("scripts.core.task_transition_governor") end)
-- Recovery custody is checked through the already-existing physical 0823
-- relocation and 0824 engine inventory authorities; the movement controller
-- never creates a fictitious item or treats an unverified plan as a lease.
local StationRelocation0823 = require("scripts.core.station_relocation_0823")
local StationCargo0824 = require("scripts.core.station_cargo_0824")
local StationDepot0852 = require("scripts.core.station_starvation_depot_0852")
local ResourceReturnMovement0953 = require("scripts.core.resource_return_movement_0953")
local TraversableCrossings1507 = require("scripts.core.traversable_crossings_1507")
-- The 1208 station-item courier must NEVER enter generic teleport recovery.
local StationSurplusResupply1208 = require("scripts.core.station_surplus_resupply_1208")
local CombatSafety = nil
pcall(function() CombatSafety = require("scripts.core.combat_safety") end)

M.version = "0.1.674-dev"
M.storage_key = "movement_controller_0419"
M.service_ticks = 10
M.command_refresh_ticks = 45
M.retarget_hold_ticks = 90
M.stall_repath_ticks = 60 * 4
M.recovery_wrong_direction_ticks = 60 * 3
M.recovery_wrong_position_ticks = 60 * 3
M.recovery_stalled_ticks = 60 * 3
M.recovery_off_route_distance_sq = 9
M.recovery_min_motion_sq = 0.0025
M.recovery_next_waypoint_tiles = 8
M.recovery_probe_radius = 2.25
M.recovery_retry_ticks = 60
M.recovery_enabled = true
M.minimum_retarget_distance_sq = 1.0
M.default_radius = 0.85
M.loiter_radius_pad = 0.35
M.snap_distance_sq = 0.04
M.snap_sample_ticks = 5
M.stabilize_ticks = 12
M.max_tiles_per_second = 48.0
-- Keep the existing large-jump threshold; this is not a walking-speed cap.
M.snap_log_interval_1510 = 600
M.combat_fire_range = 15
M.combat_approach_radius = 13
M.proxy_prime_cooldown_ticks = 18
M.point_blank_proxy_cooldown_ticks = 36
M.proxy_prime_point_blank_range = 2.35
M.proxy_prime_throttle_integrated = true
M.default_request_ttl = 60 * 10
M.long_action_lease_ticks = 60 * 8
M.lease_priority_delta = 60
M.cadence_integrated = true
M.broker_required = true
M.enforcement_integrated = true
M.corridor_planner_integrated = true
M.request_budget_integrated = true
M.ground_route_chunking_integrated = true
M.visible_ground_segment = 18
M.visible_ground_probe_radius = 96
M.enforcement_service_ticks = 89
M.enforcement_budget = 24
M.default_work_radius = 36
M.default_hard_leash = 52
M.work_radius_by_tier = { ["planetary-magos"] = 28, ["planetary_magos"] = 28, planetary = 28, senior = 36, intermediate = 38, junior = 40 }
M.hard_leash_by_tier = { ["planetary-magos"] = 42, ["planetary_magos"] = 42, planetary = 42, senior = 52, intermediate = 56, junior = 60 }
M.max_ground_step_distance_sq = 0.04 -- visual governor uses max_tiles_per_second dynamically; this legacy value remains as a floor/audit marker

local LONG_ACTION_OWNERS = {
  ["direct-acquisition-0513"] = true,
  ["emergency-production-0514"] = true,
  ["consecration-0515"] = true,
  ["repair-executor-0516"] = true,
  ["construction-planner-0338"] = true,
  ["logistics-fetch-0527"] = true,
  ["logistics-machine-fulfillment-0528"] = true,
  ["item-family-logistics-0702"] = true,
  ["energy-family-logistics-0707"] = true,
  ["rocket-silo-logistics-0710"] = true,
  ["artillery-logistics-0713"] = true,
  ["roboport-repair-pack-logistics-0715"] = true,
}

local function long_action_owner(owner)
  owner = tostring(owner or "")
  if LONG_ACTION_OWNERS[owner] then return true end
  return owner:find("direct%-acquisition",1,false)~=nil
    or owner:find("emergency%-production",1,false)~=nil
    or owner:find("consecration",1,true)~=nil
    or owner:find("repair",1,true)~=nil
    or owner:find("construction",1,true)~=nil
    or owner:find("logistics",1,true)~=nil
end

local function now() return game and game.tick or 0 end
local function valid(e) return e and e.valid end
local function lower(value) return string.lower(tostring(value or "")) end
local function metric(k,n) local fn=rawget(_G,"tech_priests_runtime_metric_0606"); if type(fn)=="function" then pcall(fn,k,n or 1) end end
local function budget_take(bucket, amount)
  local fn = rawget(_G, "tech_priests_0576_budget_take")
  if type(fn) == "function" then
    local ok, allowed = pcall(fn, bucket, amount or 1)
    if ok then return allowed ~= false end
  end
  return true
end
local function budget_exempt(reason, owner, priority)
  if (tonumber(priority) or 0) >= 900 then return true end
  local value = lower(reason) .. " " .. lower(owner)
  return value:find("combat",1,true) ~= nil
    or value:find("retreat",1,true) ~= nil
    or value:find("hostile",1,true) ~= nil
    or value:find("manual",1,true) ~= nil
    or value:find("player",1,true) ~= nil
    or value:find("death",1,true) ~= nil
    or value:find("respawn",1,true) ~= nil
    or value:find("vanish",1,true) ~= nil
    or value:find("recovery",1,true) ~= nil
end
local function movement_command_budget_allowed(req)
  if budget_exempt(req and req.reason, req and req.owner, req and req.priority) then return true end
  return budget_take("path_corrections_per_tick", 1)
end
local function valid_hostile_target(owner, target)
  if CombatSafety and type(CombatSafety.is_valid_hostile_target) == "function" then
    local ok, hostile = pcall(CombatSafety.is_valid_hostile_target, owner, target)
    if ok then return hostile == true end
  end
  if not (target and target.valid) then return false end
  local force = owner and owner.force or (type(owner) == "table" and owner.priest and owner.priest.valid and owner.priest.force) or nil
  if not (force and target.force) then return false end
  if force == target.force or target.force.name == "neutral" then return false end
  local hostile = false
  pcall(function() if force.is_enemy then hostile = force.is_enemy(target.force) end end)
  return hostile == true
end
local function dist_sq(a, b)
  if not (a and b) then return nil end
  local dx = (a.x or 0) - (b.x or 0)
  local dy = (a.y or 0) - (b.y or 0)
  return dx * dx + dy * dy
end

local function tier_key(pair)
  local text = lower(pair and (pair.tier or pair.rank or pair.station_tier or (valid(pair.station) and pair.station.name) or ""))
  if text:find("planetary", 1, true) or text:find("magos", 1, true) then return "planetary-magos" end
  if text:find("senior", 1, true) then return "senior" end
  if text:find("intermediate", 1, true) then return "intermediate" end
  if text:find("junior", 1, true) then return "junior" end
  return "default"
end
local function runtime_radius(pair)
  local radius = tonumber(pair and (pair.radius or pair.base_radius))
  if type(_G.refresh_pair_radius) == "function" and pair then
    local ok, got = pcall(_G.refresh_pair_radius, pair)
    if ok and tonumber(got) then radius = tonumber(got) end
  end
  if not radius and type(_G.get_station_operating_radius) == "function" and valid(pair and pair.station) then
    local ok, got = pcall(_G.get_station_operating_radius, pair.station)
    if ok and tonumber(got) then radius = tonumber(got) end
  end
  return radius
end
function M.work_radius(pair)
  local cap = M.work_radius_by_tier[tier_key(pair)] or M.default_work_radius
  return math.max(8, math.min(math.max(runtime_radius(pair) or cap, 8), cap))
end
function M.hard_leash(pair)
  local cap = M.hard_leash_by_tier[tier_key(pair)] or M.default_hard_leash
  return math.max(M.work_radius(pair) + 8, cap)
end
local function return_or_recovery_reason(reason, opts)
  local value = lower(reason) .. " " .. lower(opts and opts.owner or "")
  return value:find("return", 1, true) ~= nil
    or value:find("home", 1, true) ~= nil
    or value:find("overleash", 1, true) ~= nil
    or value:find("station", 1, true) ~= nil
    or value:find("recovery", 1, true) ~= nil
    or value:find("respawn", 1, true) ~= nil
    or value:find("pair%-link", 1, false) ~= nil
end
local function player_near(surface, position, radius)
  if not (surface and position) then return false end
  local probe = rawget(_G, "tech_priests_any_player_near_0568") or rawget(_G, "tech_priests_any_player_near")
  if type(probe) == "function" then
    local ok, result = pcall(probe, surface, position, radius or M.visible_ground_probe_radius)
    if ok then return result == true end
  end
  if not (game and game.connected_players) then return false end
  local maximum = tonumber(radius) or M.visible_ground_probe_radius
  local maximum_sq = maximum * maximum
  for _, player in pairs(game.connected_players) do
    if player and player.valid and player.surface == surface and dist_sq(player.position, position) <= maximum_sq then return true end
  end
  return false
end
local function route_chunk_exempt(pair, reason, opts)
  if opts and (opts.no_ground_waypoint == true or opts.corridor_waypoint == true) then return true end
  -- High-priority 0338 builds normally skip visible short-waypoint routing.
  -- A genuine original Magos rail journey can exceed 600 tiles; retain the
  -- verified 0836 physical rail corridor but split it into bounded 18-tile
  -- commands, rather than issuing one expensive wilderness-length path.
  -- Never change other emergency/high-priority task movement.
  local mission=pair and pair.remote_rail_outpost_0835
  local task=pair and pair.construction_task_0338
  local pending=mission and mission.pending_rail_0836
  if opts and opts.owner=="construction-planner-0338"
    and (reason=="construction-site-standoff-0338"
      or reason=="construction-source-0338")
    and mission and mission.status=="building-physical-rail"
    and pending and task
    and task.request_value==pending.request
    and pair.construction_request==pending.request
    and task.request_field=="construction_request"
    and task.site_reason=="remote-rail-physical-frontier-0836"
    and task.item_name=="rail" and task.entity_name=="straight-rail"
    and task.creative_build~=true then
    return false
  end
  -- Returning or recovering priests need *shorter* pathfinder segments, not
  -- an exemption from the waypoint system. Bounds exemptions still apply to
  -- the underlying request but do not disable safe route segmentation.
  if return_or_recovery_reason(reason, opts) then return false end
  return budget_exempt(reason, opts and opts.owner, opts and opts.priority)
end
local function plan_visible_ground_segment(pair, destination, reason, opts)
  if not (pair and valid(pair.priest) and valid(pair.station) and destination) then return destination, opts end
  if route_chunk_exempt(pair, reason, opts) then return destination, opts end
  local distance_sq = dist_sq(pair.priest.position, destination) or 0
  local maximum = M.visible_ground_segment
  if distance_sq <= maximum * maximum then return destination, opts end
  local visible = player_near(pair.priest.surface, pair.priest.position, M.visible_ground_probe_radius)
    or player_near(pair.priest.surface, destination, M.visible_ground_probe_radius)
    or player_near(pair.priest.surface, pair.station.position, M.visible_ground_probe_radius)
  if not visible and not return_or_recovery_reason(reason, opts) then return destination, opts end
  if TraversableCrossings1507.installed then
    -- Learning is optional background work. A full/stalled queue never holds
    -- a priest still, nor substitutes a guessed straight waypoint for a real
    -- native detour. Both the final goal and cached waypoint keep 0418's
    -- original authority checks; the cache cannot grant a larger work area.
    local merged = {}
    for key,value in pairs(opts or {}) do merged[key]=value end
    merged.ground_route_final_destination={x=destination.x,y=destination.y}
    local authorized=M.position_allowed(pair,destination,reason,merged)
    local waypoint,token
    if authorized then
      waypoint,token=TraversableCrossings1507.select(pair,destination,maximum,merged.radius)
      if waypoint and not M.position_allowed(pair,waypoint,reason,merged) then waypoint,token=nil,nil end
    end
    merged.crossing_managed_1507=true
    merged.crossing_token_1507=token
    merged.ground_route_chunked=waypoint~=nil
    merged.ttl=math.max(tonumber(merged.ttl) or 0,600)
    return waypoint or destination,merged
  end
  local distance = math.sqrt(distance_sq)
  local ratio = maximum / math.max(distance, 0.001)
  local waypoint = {
    x = pair.priest.position.x + (destination.x - pair.priest.position.x) * ratio,
    y = pair.priest.position.y + (destination.y - pair.priest.position.y) * ratio,
  }
  local merged = {}
  for key, value in pairs(opts or {}) do merged[key] = value end
  merged.ground_route_chunked = true
  merged.ground_route_final_destination = { x = destination.x, y = destination.y }
  merged.ttl = math.max(tonumber(merged.ttl) or 0, 600)
  merged.radius = tonumber(merged.radius) or 0.75
  return waypoint, merged
end

local function ensure_root()
  storage.tech_priests = storage.tech_priests or {}
  storage.tech_priests[M.storage_key] = storage.tech_priests[M.storage_key] or {
    version = M.version,
    stats = {},
    samples = {},
    requests = {},
    active_request_ids = {}
  }
  local root = storage.tech_priests[M.storage_key]
  root.version = M.version
  root.stats = root.stats or {}
  root.samples = root.samples or {}
  root.requests = root.requests or {}
  root.active_request_ids = root.active_request_ids or {}
  if not root._active_request_ids_migrated_0611 then
    for key, req in pairs(root.requests or {}) do
      if req then root.active_request_ids[key] = true end
    end
    root._active_request_ids_migrated_0611 = true
  end
  return root
end

local function pairs_by_station()
  return storage and storage.tech_priests and storage.tech_priests.pairs_by_station or {}
end

local function pair_by_request_key(key)
  local map = pairs_by_station()
  if map[key] then return map[key] end
  local n = tonumber(key)
  if n and map[n] then return map[n] end
  if type(key) == "string" and key:sub(1,1) == "p" and storage and storage.tech_priests and storage.tech_priests.pairs_by_priest then
    local pn = tonumber(key:sub(2))
    if pn and storage.tech_priests.pairs_by_priest[pn] then return storage.tech_priests.pairs_by_priest[pn] end
  end
  return nil
end

local function note_active_request(root, key, pair)
  if not (root and key) then return end
  root.active_request_ids = root.active_request_ids or {}
  root.active_request_ids[key] = true
  local Buckets = rawget(_G, "TechPriestsPairBucketRegistry0600")
  if not Buckets then pcall(function() Buckets = require("scripts.core.pair_bucket_registry") end) end
  if Buckets and Buckets.force_bucket and pair then
    pcall(function() Buckets.force_bucket(pair, "movement", M.default_request_ttl, "movement-request-0611") end)
  end
end

local function clear_active_request(root, key)
  local ids=root and root.active_request_ids
  if not (ids and key and ids[key]) then return end
  -- Preserve the next saved visit when the current owner retires a request.
  local following=next(ids,key)
  ids[key]=nil
  if not following then following=next(ids) end
  if root.service_cursor_1510==key then root.service_cursor_1510=following end
  if root.sample_cursor_1510==key then root.sample_cursor_1510=following end
end

-- Both existing broker services resume at a saved active key instead of
-- starting at the same hash-table prefix. Count invalid entries as visits.
-- No sorted roster, new world query, per-tick scan or persistent Lua iterator.
local function active_visit(root, field, seen)
  local ids=root.active_request_ids
  local key=root[field]
  if not (key and ids[key]) then key=next(ids) end
  if not key or seen[key] then return nil end
  seen[key]=true
  root[field]=next(ids,key) or next(ids)
  return key
end

local function count_table(t) local n=0; if type(t)=="table" then for _ in pairs(t) do n=n+1 end end; return n end

local function pair_key(pair)
  if pair and pair.station and pair.station.valid and pair.station.unit_number then return tostring(pair.station.unit_number) end
  if pair and pair.priest and pair.priest.valid and pair.priest.unit_number then return "p" .. tostring(pair.priest.unit_number) end
  return nil
end

local function selected_pair(player)
  if _G.tech_priests_get_selected_pair_0247 then local ok, pair = pcall(_G.tech_priests_get_selected_pair_0247, player); if ok and pair then return pair end end
  if _G.selected_pair_for_player then local ok, pair = pcall(_G.selected_pair_for_player, player); if ok and pair then return pair end end
  local selected = player and player.selected
  if not (selected and selected.valid and storage and storage.tech_priests) then return nil end
  if storage.tech_priests.pairs_by_station and storage.tech_priests.pairs_by_station[selected.unit_number] then return storage.tech_priests.pairs_by_station[selected.unit_number] end
  if storage.tech_priests.pairs_by_priest and storage.tech_priests.pairs_by_priest[selected.unit_number] then return storage.tech_priests.pairs_by_priest[selected.unit_number] end
  if _G.find_pair_for_entity then local ok, pair = pcall(_G.find_pair_for_entity, selected); if ok and pair then return pair end end
  return nil
end

local function pair_for_priest(priest)
  if not (priest and priest.valid) then return nil end
  if storage and storage.tech_priests then
    if storage.tech_priests.pairs_by_priest and storage.tech_priests.pairs_by_priest[priest.unit_number] then
      return storage.tech_priests.pairs_by_priest[priest.unit_number]
    end
    if storage.tech_priests.station_by_priest and storage.tech_priests.pairs_by_station and priest.unit_number then
      local station_unit = storage.tech_priests.station_by_priest[priest.unit_number]
      if station_unit and storage.tech_priests.pairs_by_station[station_unit] then return storage.tech_priests.pairs_by_station[station_unit] end
    end
  end
  if _G.find_pair_for_entity then local ok, pair = pcall(_G.find_pair_for_entity, priest); if ok and pair then return pair end end
  return nil
end

local function void_backend()
  local backend = rawget(_G, "TECH_PRIESTS_VOID_MOVEMENT_AUTHORITY_0630")
  if not backend then pcall(function() backend = require("scripts.core.void_movement_authority_0630") end) end
  return backend
end
local function is_space_pair(pair)
  local backend = void_backend()
  if backend and type(backend.is_void_pair) == "function" then
    local ok, result = pcall(backend.is_void_pair, pair)
    if ok and result then return true end
  end
  if _G.tech_priests_pair_on_space_platform_0204 then
    local ok, result = pcall(_G.tech_priests_pair_on_space_platform_0204, pair)
    if ok and result then return true end
  end
  return pair and (pair.void_priest_0630 or pair.void_priest or pair.is_void_priest) == true or false
end
function M.position_allowed(pair, pos, reason, opts)
  if not (pair and valid(pair.station) and pos) then return true, nil, nil end
  if is_space_pair(pair) or return_or_recovery_reason(reason, opts) or (opts and opts.bounds_exempt == true) then return true, nil, nil end
  local corridor = rawget(_G, "tech_priests_0574_position_allowed")
  if type(corridor) == "function" then
    local ok, allowed = pcall(corridor, pair, pos, reason, opts)
    if ok and allowed then return true, nil, nil end
  end
  -- The original 0338 railway expedition may request a short visible
  -- waypoint between HOME and its already-verified remote build destination.
  -- A virtual route or arbitrary construction owner is never sufficient.
  -- Do not use a blanket bounds_exempt: the original 0836 ledger, live
  -- request, custody and nearby native track must all be checked.
  if opts and opts.owner=="construction-planner-0338"
    and opts.ground_route_chunked==true
    and type(opts.ground_route_final_destination)=="table" then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and type(rail.authorized_paid_rail_transit_0836)=="function"then
      local checked,permitted=pcall(
        rail.authorized_paid_rail_transit_0836,pair,pos,{
          owner=opts.owner,reason=reason,
          ground_route_final_destination=opts.ground_route_final_destination,
        })
      if checked and permitted==true then return true,nil,nil end
    end
  end
  -- 0836: only live, physically debited 0528 coal for the exact original
  -- paid coupled locomotive may reach its collision-clear machine contact
  -- along the verified original rails. No generic fuel/movement exemption.
  if opts and opts.owner=="logistics_machine_fulfillment_0528"
    and reason=="machine-logistics-move-to-machine-0528" then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and
      type(rail.authorized_original_train_fuel_walk_0836)=="function"then
      local ok,allowed=pcall(
        rail.authorized_original_train_fuel_walk_0836,pair,pos,{
          owner=opts.owner,reason=reason,
          ground_route_final_destination=
            opts.ground_route_final_destination or pos})
      if ok and allowed==true then return true,nil,nil end
    end
  end
  -- Original 0836 counted ore carrier: no station-radius exemption without
  -- the SAME paid drill, source-ground cargo, train, and native remote stop.
  if opts and opts.owner=="rail-track-frontier-0836"
      and reason=="original-rail-ore-wagon-carry-0836" then
    local frontier=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if frontier and
        type(frontier.authorized_original_remote_wagon_carry_0836)=="function"then
      local checked,allowed=pcall(
        frontier.authorized_original_remote_wagon_carry_0836,pair,pos,{
          owner=opts.owner,reason=reason,
          ground_route_final_destination=
            opts.ground_route_final_destination or pos})
      if checked and allowed==true then return true,nil,nil end
    end
  end
  if opts and opts.owner=="rail-track-frontier-0836"
      and (reason=="original-home-wagon-pickup-0836"
        or reason=="original-home-station-deposit-0836")then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and type(rail.authorized_home_ore_walk_0836)=="function"then
      local ok,yes=pcall(rail.authorized_home_ore_walk_0836,
        pair,pos,{owner=opts.owner,reason=reason,
          ground_route_final_destination=
            opts.ground_route_final_destination or pos})
      if ok and yes==true then return true,nil,nil end
    end
  end
  -- Post-load original-Magos reboarding is a real short walking leg,
  -- verified against the same native mined ore and the same paid train.
  if opts and opts.owner=="rail-track-frontier-0836"
      and reason=="original-rail-ore-loaded-reboard-0836" then
    local frontier=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if frontier and
        type(frontier.authorized_original_remote_train_reboarding_walk_0836)=="function"then
      local checked,allowed=pcall(
        frontier.authorized_original_remote_train_reboarding_walk_0836,pair,pos,{
          owner=opts.owner,reason=reason,
          ground_route_final_destination=
            opts.ground_route_final_destination or pos})
      if checked and allowed==true then return true,nil,nil end
    end
  end
  -- Only the original no-cargo Magos may approach the exact native-paid,
  -- fueled locomotive after 0836's read-only physical rail verification.
  if opts and opts.owner=="rail-track-frontier-0836"
      and reason=="original-train-physical-boarding-0836" then
    local frontier=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if frontier and
        type(frontier.authorized_original_train_boarding_walk_0836)=="function"then
      local ok,allowed=pcall(
        frontier.authorized_original_train_boarding_walk_0836,pair,pos,{
          owner=opts.owner,reason=reason,
          ground_route_final_destination=opts.ground_route_final_destination or pos})
      if ok and allowed==true then return true,nil,nil end
    end
  end
  -- Authenticated original 0338 drill walk after native paid-stop ejection.
  -- It is not a new owner or general Magos territory expansion.
  if opts and opts.owner=="construction-planner-0338"
      and reason=="construction-site-standoff-0338" then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and type(rail.authorized_original_remote_drill_walk_0836)=="function"then
      local checked,allowed=pcall(
        rail.authorized_original_remote_drill_walk_0836,pair,pos,{
          owner=opts.owner,reason=reason})
      if checked and allowed==true then return true,nil,nil end
    end
  end
  local distance_sq = dist_sq(pair.station.position, pos) or 0
  local distance = math.sqrt(distance_sq)
  local maximum = M.work_radius(pair)
  return distance <= maximum, distance, maximum
end

local function proxy_prime_allowed(pair, target)
  if not (pair and valid(pair.priest) and target and target.valid) then return true end
  local root = ensure_root()
  local target_unit = target.unit_number or 0
  local distance = dist_sq(pair.priest.position, target.position) or math.huge
  local point_blank = distance <= M.proxy_prime_point_blank_range * M.proxy_prime_point_blank_range
  local gap = point_blank and M.point_blank_proxy_cooldown_ticks or M.proxy_prime_cooldown_ticks
  if pair.last_prime_target_unit_0419 == target_unit and now() < (pair.next_proxy_prime_tick_0419 or 0) then
    root.stats.proxy_prime_suppressed = (root.stats.proxy_prime_suppressed or 0) + 1
    pair.last_proxy_prime_stage_0419 = point_blank and "point-blank-proxy-cooldown" or "proxy-cooldown"
    return false
  end
  pair.last_prime_target_unit_0419 = target_unit
  pair.next_proxy_prime_tick_0419 = now() + gap
  pair.last_proxy_prime_stage_0419 = point_blank and "point-blank-prime" or "proxy-prime"
  return true
end

local function direct_stop_impl(priest)
  if not (priest and priest.valid and defines and defines.command) then return false end
  if priest.type=="character" then
    return pcall(function() priest.walking_state={walking=false} end)
  end
  local command={type=defines.command.stop,distraction=defines.distraction.none}
  local ok,accepted=pcall(function()
    local commandable=priest.commandable
    if not (commandable and commandable.valid) then return false end
    return commandable.set_command(command)~=false
  end)
  if ok and accepted then return true end
  ok,accepted=pcall(function()
    if not priest.set_command then return false end
    return priest.set_command(command)~=false
  end)
  return ok and accepted==true
end

local function direct_stop(priest)
  if not IntentTrace1512.watching_priest(priest) then return direct_stop_impl(priest) end
  local before=IntentTrace1512.native_snapshot(priest)
  local ok=direct_stop_impl(priest)
  IntentTrace1512.native_order(priest,"native-stop",{type=defines.command.stop},ok,
    IntentTrace1512.site(3),before)
  return ok
end

local function direct_go_to_impl(priest, pos, radius, distraction)
  if not (priest and priest.valid and pos and defines and defines.command) then return false end
  if priest.type=="character" then
    -- The ORIGINAL character cannot accept a unit's set_command. Let the
    -- existing 0418 lease move it by Factorio walking physics instead.
    -- No teleport, proxy navigator, synthetic driver or premature arrival.
    local dx,dy=pos.x-priest.position.x,pos.y-priest.position.y
    local ax,ay=math.abs(dx),math.abs(dy)
    local d=defines.direction
    local heading
    if ax>ay*2 then heading=dx>0 and d.east or d.west
    elseif ay>ax*2 then heading=dy>0 and d.south or d.north
    elseif dx>=0 then heading=dy>=0 and d.southeast or d.northeast
    else heading=dy>=0 and d.southwest or d.northwest end
    -- Native walking is not native pathfinding. Probe the original
    -- character's next physical footprint, and steer around an actual
    -- obstruction instead of walking into a locomotive forever. This only
    -- chooses the next walking direction of an already-authorized 0418
    -- lease; no item, entity, authority, position or arrival is fabricated.
    local surface=priest.surface
    local vectors={
      {d.north,0,-1},{d.northeast,0.70710678,-0.70710678},
      {d.east,1,0},{d.southeast,0.70710678,0.70710678},
      {d.south,0,1},{d.southwest,-0.70710678,0.70710678},
      {d.west,-1,0},{d.northwest,-0.70710678,-0.70710678}}
    local function clear_step(v)
      if not(surface and type(surface.can_place_entity)=="function")then
        return false
      end
      local probe={x=priest.position.x+v[2]*0.85,
        y=priest.position.y+v[3]*0.85}
      local ok,allowed=pcall(function()
        return surface.can_place_entity{
          name=priest.name,position=probe,force=priest.force}
      end)
      return ok and allowed==true
    end
    local direct_index
    for index,v in ipairs(vectors)do
      if v[1]==heading then direct_index=index;break end
    end
    if not direct_index then return false end
    if not clear_step(vectors[direct_index]) then
      -- Bounded eight-way local obstacle detour. Prefer an actual
      -- traversable sidestep which still reduces remaining distance;
      -- fall back to the closest clear tangent only if every forward
      -- option is blocked. No coordinate writes or path-completion credit.
      local best,score
      for index,v in ipairs(vectors)do
        if clear_step(v)then
          local px=priest.position.x+v[2]*0.85
          local py=priest.position.y+v[3]*0.85
          local remain=(pos.x-px)^2+(pos.y-py)^2
          local delta=math.abs(index-direct_index)
          delta=math.min(delta,8-delta)
          local candidate=remain+delta*0.001
          if not score or candidate<score then
            score=candidate
            best=v[1]
          end
        end
      end
      if not best then return false end
      heading=best
    end
    local ok=pcall(function()
      priest.walking_state={walking=true,direction=heading}
    end)
    return ok
  end
  local command = {
    type = defines.command.go_to_location,
    destination = { x = pos.x, y = pos.y },
    radius = radius or M.default_radius,
    -- The worker's explicit combat intent and proxy turret own enemies.
    -- Native go-to must not become an autonomous pursuit command.
    distraction = defines.distraction.none,
    -- Learned crossings are advice; native physics/pathfinding is the final
    -- check, including script edits which deliberately raise no world event.
    pathfind_flags = pos.crossing_managed_1507 and {cache=false,
      no_break=false,allow_destroy_friendly_entities=false,
      allow_paths_through_own_entities=false} or nil
  }
  local ok_any = false
  pcall(function()
    local commandable = priest.commandable
    if commandable and commandable.valid then ok_any=commandable.set_command(command)~=false end
  end)
  if not ok_any then
    pcall(function() if priest.set_command then ok_any=priest.set_command(command)~=false end end)
  end
  return ok_any
end

local function direct_go_to(priest,pos,radius,distraction)
  if not IntentTrace1512.watching_priest(priest) then return direct_go_to_impl(priest,pos,radius,distraction) end
  local before=IntentTrace1512.native_snapshot(priest)
  local ok=direct_go_to_impl(priest,pos,radius,distraction)
  IntentTrace1512.native_order(priest,"native-go-to",{type=defines.command.go_to_location,
    destination={x=pos.x,y=pos.y},radius=radius,distraction=defines.distraction.none},
    ok,IntentTrace1512.site(3),before)
  return ok
end

local function current_work_position(pair)
  local task = pair and pair.emergency_craft or nil
  local cur = task and task.current or nil
  if cur then
    if cur.entity and cur.entity.valid then return cur.entity.position, cur.kind end
    if cur.position then return cur.position, cur.kind end
  end
  return nil, nil
end

local function conversation_locked(pair)
  if not pair then return false end
  if pair.idle_conversation then return true end
  if pair.idle_conversation_listener_until and now() < pair.idle_conversation_listener_until then return true end
  if pair.idle_conversation_speaker_station_unit then return true end
  if pair.idle_conversation_lock_position_0179 then return true end
  return false
end

local function work_clamped(pair)
  if not pair then return false, nil end
  if pair.mining_lock_0315 then return true, "mining-lock" end
  if pair.station_craft_lock_0337 then return true, "station-craft-lock" end
  if pair.crafting_lock_0418 then return true, "crafting-lock" end
  local pos, kind = current_work_position(pair)
  if pos and pair.priest and pair.priest.valid then
    local d2 = dist_sq(pair.priest.position, pos) or 999999
    local close = _G.EMERGENCY_CRAFT_PICKUP_DISTANCE_SQ or 2.25
    if d2 <= close and (kind == "direct-mine-0273" or kind == "direct-dirt-0273" or kind == "direct-mine-0336" or kind == "dirt") then
      return false, "close-to-work-target-observed"
    end
  end
  return false, nil
end

local function clamp_reason(pair)
  if not pair then return "invalid" end
  if is_space_pair(pair) then return nil end
  if pair.movement_stabilize_until_0418 and now() < pair.movement_stabilize_until_0418 then return "movement-stabilizing" end
  -- 0.1.419: ignore stale legacy movement-hammer lockdowns.  The hammer is no
  -- longer installed, and save-state leftovers must not immobilize priests.
  pair.movement_lockdown_until_0416 = nil
  pair.movement_lockdown_reason_0416 = nil
  -- 0.1.448: task-transition cogitation must not immobilize a priest already walking.
  -- New ordinary retargets are held in M.request; the current route may continue.
  -- if TaskTransitionGovernor and TaskTransitionGovernor.is_locked and TaskTransitionGovernor.is_locked(pair) then return "task-transition-cogitation" end
  if conversation_locked(pair) then return "conversation" end
  local clamped, reason = work_clamped(pair)
  if clamped then return reason or "work" end
  return nil
end

-- Machine logistics changes objective only after its own physical state
-- machine advances. Do not retain the previous station/machine waypoint for
-- another debounce interval when custody has already changed hands.
local MACHINE_PHASE_REASONS = {
  ["machine-logistics-collect-station-0528"] = "move-to-station",
  ["machine-logistics-move-to-machine-0528"] = "move-to-machine",
  ["machine-logistics-return-custody-0528"] = "return-custody-to-station",
  ["machine-logistics-abort-return-0528"] = "return-custody-to-station",
}
local function machine_phase_handoff(pair, current, owner, reason)
  if not (current and current.owner == "logistics_machine_fulfillment_0528"
    and owner == current.owner and current.reason ~= reason) then
    return false
  end
  local machine = pair.machine_logistics_0528
  local phase = MACHINE_PHASE_REASONS[tostring(reason or "")]
  if not (phase and type(machine) == "table" and machine.phase == phase) then
    return false
  end
  if phase == "return-custody-to-station"
    and not (machine.custody or pair.machine_logistics_custody_0528) then
    return false
  end
  return true
end

local function request_impl(pair, destination, reason, opts, trace_offer)
  opts = opts or {}
  if not (pair and pair.priest and pair.priest.valid and destination) then return false end
  -- Only the exact physical 0837 courier may request its verified movement
  -- outside an ordinary station leash; never grant arbitrary bounds exemption.
  if opts.owner=="resource-return-courier-0953" then
    local ok,authorized=pcall(ResourceReturnMovement0953.authorized,pair,{
      x=destination.x,y=destination.y,owner=opts.owner,
      reason=reason,priority=opts.priority,
    })
    if not(ok and authorized) then
      return false,"unverified-resource-courier-route-0953"
    end
  end
  -- 0513 owns the full mined-item trip, not just extraction. Behavior-contract
  -- 0479 and legacy acquisition routes may still point at the mined patch and
  -- otherwise overwrite a real return route with a higher priority (700>610).
  -- Keep high-priority protection/overleash recovery free to supersede it.
  if pair.direct_acquisition_custody_0513 then
    local claimant = tostring(opts.owner or reason or "")
    local priority = tonumber(opts.priority) or 50
    if claimant ~= "direct-acquisition-0513" and priority < 800 then
      local r = ensure_root()
      r.stats.custody_retargets_rejected_0513 = (r.stats.custody_retargets_rejected_0513 or 0) + 1
      return false, "custody-return-owned-by-direct-acquisition-0513"
    end
  end
  local corridor_rejected = false
  local planner = rawget(_G, "tech_priests_0574_plan_request")
  if type(planner) == "function" and opts.skip_corridor_planner ~= true then
    local ok, allowed, planned_destination, planned_opts = pcall(planner, pair, destination, reason, opts)
    if ok then
      if allowed == false then
        corridor_rejected = true
      elseif planned_destination then
        destination = planned_destination
        if type(planned_opts) == "table" then
          local merged = {}
          for key, value in pairs(opts) do merged[key] = value end
          for key, value in pairs(planned_opts) do merged[key] = value end
          opts = merged
          if planned_opts.corridor_waypoint then reason = "corridor-waypoint-0574" end
        end
      end
    end
  end
  if is_space_pair(pair) and not opts.force_ground_controller then
    if corridor_rejected then return false, "void-corridor-not-authorized" end
    local backend = void_backend()
    if backend and type(backend.request) == "function" then return backend.request(pair, destination, reason, opts) end
    return false, "void-movement-backend-unavailable"
  end
  -- Preserve the exact verified courier destination before converting it to
  -- an 18-tile native waypoint. Repeated 0837 pulses must not restart the
  -- same journey from a new moving position every 60 ticks.
  local courier_requested_final=opts.owner=="resource-return-courier-0953"
    and {x=destination.x,y=destination.y} or nil
  if opts.ground_route_chunked ~= true then
    local planned_destination, planned_opts = plan_visible_ground_segment(pair, destination, reason, opts)
    if planned_destination then destination = planned_destination end
    if planned_opts then
      -- The route helper also returns the original options when the route is
      -- exempt (especially custody returns). Preserve the return/safety reason
      -- unless a new visible-ground waypoint was actually generated.
      -- Preserve the caller's movement reason. A return/safety waypoint still
      -- needs the original return authority at M.position_allowed; relabeling
      -- it as generic routing incorrectly rejects distant homeward segments.
      -- req.ground_route_chunked already records the waypoint classification.
      opts = planned_opts
    end
  end
  local root = ensure_root()
  local key = pair_key(pair)
  if not key then return false end
  local allowed, distance, maximum = M.position_allowed(pair, destination, reason, opts)
  if corridor_rejected then allowed = false end
  if trace_offer then IntentTrace1512.planned(pair,trace_offer,destination,reason,opts,allowed,distance,maximum) end
  if not allowed then
    root.stats.destinations_rejected_0566 = (root.stats.destinations_rejected_0566 or 0) + 1
    -- An invalid *new* destination must not stop an unrelated active route.
    -- In particular, stale acquisition requests cannot cancel a loaded machine
    -- return or a higher-priority safety recovery.
    local incumbent = root.requests[key]
    if incumbent and (not incumbent.expires_tick or incumbent.expires_tick >= now()) then
      root.stats.rejected_destinations_preserved_routes =
        (root.stats.rejected_destinations_preserved_routes or 0) + 1
      pair.movement_request_0418 = incumbent
      return false, "movement-target-out-of-bounds:" .. tostring(distance or "?") .. "/" .. tostring(maximum or "?")
    end
    root.requests[key] = nil
    clear_active_request(root, key)
    pair.movement_request_0418 = nil
    pair.movement_controller_state_0418 = "movement-target-rejected-0566"
    pair.movement_controller_status_0418 = "rejected-out-of-envelope"
    direct_stop(pair.priest)
    if valid(pair.station) and not return_or_recovery_reason(reason, opts) then
      M.request(pair, pair.station.position, "movement-enforcement-return-0566", {
        radius = 1.0, owner = "movement-controller-enforcement-0566", priority = 840,
        ttl = 600, distraction = defines and defines.distraction and defines.distraction.none,
        bounds_exempt = true,
      })
    end
    return false, "movement-target-out-of-bounds:" .. tostring(distance or "?") .. "/" .. tostring(maximum or "?")
  end

  local current = root.requests[key]
  -- Ordinary acquisition may not steal an active safety return outside the
  -- work envelope merely because its numeric request priority is larger.
  -- Verified special custody/rail handoffs still use enforce_pair.
  local claimant=tostring(opts.owner or reason or "")
  if current and current.owner=="movement-controller-enforcement-0566"
    and valid(pair.station) and pair.station.type=="container"
    and (current.expires_tick or -1)>=now()
    and (dist_sq(pair.priest.position,pair.station.position) or 0)>M.work_radius(pair)^2
    and (claimant=="logistics-fetch-0527" or claimant=="item-family-logistics-0702"
      or claimant=="direct-acquisition-0513") then
    return false,"physical-home-return-in-progress-1514"
  end
  -- 1112: Native five-station ore return oscillated under repeated same-goal
  -- 0837 submissions (retarget-held at ticks 44k-52k). Only an independently
  -- reauthorized, same-owner/same-phase/same-priority physical courier may
  -- renew its already accepted route. Preserve its current waypoint, native
  -- pathfinder and real cargo; changed destinations still use normal arbitration.
  if courier_requested_final and current
      and current.owner=="resource-return-courier-0953"
      and current.reason==reason
      and (tonumber(current.priority) or 0)==(tonumber(opts.priority) or 50)
      and (tonumber(current.expires_tick) or -1)>=now() then
    local incumbent_goal=current.ground_route_final_destination or current
    if (dist_sq(incumbent_goal,courier_requested_final) or math.huge)<=0.04 then
      current.expires_tick=math.max(tonumber(current.expires_tick) or 0,
        now()+math.max(1,tonumber(opts.ttl) or M.default_request_ttl))
      root.stats.resource_courier_same_goal_collapsed_1112=
        (root.stats.resource_courier_same_goal_collapsed_1112 or 0)+1
      note_active_request(root,key,pair)
      pair.movement_request_0418=current
      return true,"already-moving-to-verified-courier-goal"
    end
  end
  local pos = { x = destination.x, y = destination.y }
  local owner = tostring(opts.owner or reason or "movement")
  local priority = tonumber(opts.priority) or 50
  local long_action = opts.long_action == true or long_action_owner(owner)
  local real_machine_phase_handoff = false
  if current and current.crossing_managed_1507 and opts.crossing_managed_1507
    and current.owner==owner and current.reason==tostring(reason or opts.owner or "movement")
    and current.priority==priority and (tonumber(current.expires_tick) or -1)>=now()
    and (dist_sq(current.ground_route_final_destination or current,
      opts.ground_route_final_destination or pos) or math.huge)<=0.04 then
    -- Repeated same-job submissions must not replace a useful learned/native
    -- route merely because the priest moved into another start cell.
    current.expires_tick=math.max(current.expires_tick,now()+math.max(1,
      tonumber(opts.ttl) or M.default_request_ttl))
    note_active_request(root,key,pair)
    pair.movement_request_0418=current
    root.stats.crossing_same_goal_collapsed_1507=(root.stats.crossing_same_goal_collapsed_1507 or 0)+1
    return true,"already-moving-to-verified-crossing-goal"
  end
  -- Resume cleanly from an older save or a terminal construction task that
  -- failed to retire its priority-968 route. This is not a priority bypass:
  -- the physical construction task and its cargo must both be absent.
  if current and current.owner == "construction-planner-0338"
    and owner ~= "construction-planner-0338"
    and pair.construction_task_0338 == nil
    and pair.construction_custody_0338 == nil
  then
    root.requests[key] = nil
    clear_active_request(root, key)
    pair.movement_request_0418 = nil
    current = nil
    root.stats.orphaned_construction_routes_released =
      (root.stats.orphaned_construction_routes_released or 0) + 1
  end
  if TaskTransitionGovernor and TaskTransitionGovernor.is_locked and TaskTransitionGovernor.is_locked(pair) and priority < 800 and current and current.expires_tick and current.expires_tick >= now() then
    root.stats.task_transition_request_holds = (root.stats.task_transition_request_holds or 0) + 1; metric("path_task_transition_held",1)
    pair.movement_controller_state_0418 = "task-transition-retarget-held"
    pair.movement_controller_clamp_0418 = "task-transition-retarget-held"
    pair.movement_request_0418 = current
    -- A held retarget is only successful when its destination is already owned.
    -- Do not tell another executor that we accepted a different route.
    if (dist_sq(current, pos) or 999999) < M.minimum_retarget_distance_sq then
      return true, "already-moving-to-target"
    end
    return false, "task-transition-retarget-held"
  end
  -- Completed ground movement should relinquish its path lease so a new
  -- productive task need not wait for the old TTL. Custody, unfinished
  -- waypoints, and emergency protection are never eligible for this handoff.
  if current and current.expires_tick and current.expires_tick >= now()
    and owner ~= tostring(current.owner or "")
    and (tonumber(current.priority) or 0) < 800
    and not pair.direct_acquisition_custody_0513
    and not pair.machine_logistics_custody_0528
  then
    local radius = math.max(0.15, tonumber(current.radius) or M.default_radius)
      + M.loiter_radius_pad
    local at_waypoint = (dist_sq(pair.priest.position, current) or 999999) <= radius * radius
    local final = current.ground_route_final_destination
    local at_final = not final
      or (dist_sq(pair.priest.position, final) or 999999) <= radius * radius
    if at_waypoint and at_final then
      root.requests[key] = nil
      clear_active_request(root, key)
      pair.movement_request_0418 = nil
      current = nil
      root.stats.completed_route_handoffs =
        (root.stats.completed_route_handoffs or 0) + 1
    end
  end
  if current and current.expires_tick and current.expires_tick >= now() then
    local cd2 = dist_sq(current, pos) or 999999
    local age = now() - (tonumber(current.updated_tick or current.issued_tick) or now())
    local current_priority = tonumber(current.priority) or 0
    local current_owner = tostring(current.owner or "")
    -- Debouncing expires; movement priority does not. Preserve the owner of
    -- an active higher-priority movement until it releases or expires.
    if priority < current_priority and owner ~= current_owner and opts.force_retarget ~= true then
      if cd2 < M.minimum_retarget_distance_sq then
        return true, "already-moving-to-target"
      end
      root.stats.lower_priority_retargets_denied = (root.stats.lower_priority_retargets_denied or 0) + 1
      -- Preserve actual contention identities to trace redundant callers.
      root.priority_denials_by_requester = root.priority_denials_by_requester or {}
      local signature = owner .. " -> " .. current_owner
      root.priority_denials_by_requester[signature] =
        (root.priority_denials_by_requester[signature] or 0) + 1
      pair.movement_controller_state_0418 = "priority-retarget-denied"
      pair.movement_request_0418 = current
      return false, "higher-priority-movement-owned"
    end
    local lease_active = current.long_action == true
      and (tonumber(current.lease_until) or tonumber(current.expires_tick) or 0) >= now()
    if lease_active and owner ~= current_owner and opts.force_retarget ~= true
      and priority < current_priority + M.lease_priority_delta
    then
      current.suppressed_retarget_count = (current.suppressed_retarget_count or 0) + 1
      current.last_suppressed_target = { x = pos.x, y = pos.y, reason = tostring(reason or "movement"), owner = owner, tick = now(), priority = priority, lease = true }
      root.stats.lease_retargets_held = (root.stats.lease_retargets_held or 0) + 1
      metric("path_lease_retargets_held",1)
      note_active_request(root, key, pair)
      pair.movement_request_0418 = current
      pair.movement_controller_state_0418 = "lease-retarget-held"
      pair.movement_controller_clamp_0418 = "lease-retarget-held"
      -- The incumbent still owns its destination; a different destination
      -- cannot be reported as an accepted movement request.
      return cd2 < M.minimum_retarget_distance_sq,
        cd2 < M.minimum_retarget_distance_sq and "already-moving-to-target" or "lease-retarget-held"
    end
    if cd2 < M.minimum_retarget_distance_sq and current_priority >= priority then
      -- A lower-priority same-destination caller cannot rename the incumbent.
      if owner == current_owner then
        current.reason = tostring(reason or current.reason or "movement")
        current.updated_tick = now()
        if Contact1514.target_allowed(opts.contact_target_1514)
          and current.contact_target_1514~=opts.contact_target_1514 then
          current.contact_target_1514=opts.contact_target_1514
          current.contact_reach_1514=opts.contact_reach_1514
          current.physical_contact_1514=nil
          current.last_command_tick=0
        end
      end
      root.stats.request_collapsed = (root.stats.request_collapsed or 0) + 1; metric("path_requests_collapsed",1)
      note_active_request(root, key, pair)
      pair.movement_request_0418 = current
      return true
    end
    real_machine_phase_handoff =
      machine_phase_handoff(pair, current, owner, reason)
    -- 0.1.443: hold low/equal priority retarget churn. The live test showed
    -- priests visually sprinting between rapidly-changing direct-gather / support
    -- assignments. This does not teleport them back; it simply refuses to replace
    -- a still-fresh path with another similar-priority path until the current
    -- intent has had time to resolve.
    if age < M.retarget_hold_ticks and priority <= current_priority + 10
      and not real_machine_phase_handoff then
      current.suppressed_retarget_count = (current.suppressed_retarget_count or 0) + 1
      current.last_suppressed_target = { x = pos.x, y = pos.y, reason = tostring(reason or "movement"), tick = now(), priority = priority }
      root.stats.retargets_held = (root.stats.retargets_held or 0) + 1; metric("path_retargets_held",1)
      root.retarget_holds_by_requester = root.retarget_holds_by_requester or {}
      local signature = owner .. " -> " .. current_owner
      root.retarget_holds_by_requester[signature] =
        (root.retarget_holds_by_requester[signature] or 0) + 1
      note_active_request(root, key, pair)
      pair.movement_request_0418 = current
      pair.movement_controller_state_0418 = "retarget-held"
      pair.movement_controller_clamp_0418 = "retarget-held"
      -- Retargets to a different destination were deferred, not accepted.
      return cd2 < M.minimum_retarget_distance_sq,
        cd2 < M.minimum_retarget_distance_sq and "already-moving-to-target" or "retarget-held"
    end
  end

  local req = {
    x = pos.x,
    y = pos.y,
    radius = tonumber(opts.radius) or M.default_radius,
    reason = tostring(reason or opts.owner or "movement"),
    owner = owner,
    priority = priority,
    distraction = opts.distraction,
    long_action = long_action,
    issued_tick = now(),
    updated_tick = now(),
    expires_tick = now() + (tonumber(opts.ttl) or (long_action and M.long_action_lease_ticks or M.default_request_ttl)),
    lease_until = long_action and (now() + (tonumber(opts.ttl) or M.long_action_lease_ticks)) or nil,
    last_command_tick = 0,
    last_distance_sq = nil,
    recovery_route_origin = { x = pair.priest.position.x, y = pair.priest.position.y },
    recovery_last_position = { x = pair.priest.position.x, y = pair.priest.position.y },
    recovery_last_motion_tick = now(),
    corridor_waypoint = opts.corridor_waypoint == true,
    corridor_role = opts.corridor_role,
    corridor_station_unit = opts.corridor_station_unit,
    corridor_final_destination = opts.corridor_final_destination,
    ground_route_chunked = opts.ground_route_chunked == true,
    ground_route_final_destination = opts.ground_route_final_destination,
    crossing_managed_1507 = opts.crossing_managed_1507 == true,
    crossing_token_1507 = opts.crossing_token_1507,
    contact_target_1514 = Contact1514.target_allowed(opts.contact_target_1514) and opts.contact_target_1514 or nil,
    contact_reach_1514 = opts.contact_reach_1514
  }
  root.requests[key] = req
  if real_machine_phase_handoff then
    root.stats.machine_phase_route_handoffs =
      (root.stats.machine_phase_route_handoffs or 0) + 1
  end
  note_active_request(root, key, pair)
  pair.movement_request_0418 = req
  pair.movement_controller_owner_0418 = req.owner
  pair.movement_controller_reason_0418 = req.reason
  root.stats.requests = (root.stats.requests or 0) + 1; metric("path_requests",1)
  return true, req
end

function M.request(pair,destination,reason,opts)
  if not IntentTrace1512.watching(pair) then return request_impl(pair,destination,reason,opts) end
  local offer=IntentTrace1512.offer(pair,destination,reason,opts,IntentTrace1512.site(3))
  local accepted,detail=request_impl(pair,destination,reason,opts,offer)
  IntentTrace1512.result(pair,offer,accepted,detail)
  return accepted,detail
end

local function arrival_padding(pair, req)
  if (pair.direct_acquisition_custody_0513
      and req.owner == "direct-acquisition-0513"
      and return_or_recovery_reason(req.reason, { owner = req.owner }))
    or (req.owner == "logistics_machine_fulfillment_0528"
      and (req.reason == "machine-logistics-return-custody-0528"
        or req.reason == "machine-logistics-collect-station-0528"
        or req.reason == "machine-logistics-abort-return-0528"
        -- A solid drill contact is inside a strict physical fuel-transfer
        -- envelope. Generic loiter padding can stop the carrier out of reach.
        or req.reason == "machine-logistics-move-to-machine-0528"))
  then
    return 0
  end
  return M.loiter_radius_pad
end

function M.request_status(pair, owner)
  if is_space_pair(pair) then
    local backend = void_backend()
    if backend and type(backend.status) == "function" then return backend.status(pair, owner) end
  end
  local root = ensure_root()
  local status = {
    status = "unknown",
    active = false,
    owner_match = false,
    tick = now(),
  }
  if not (pair and pair.priest and pair.priest.valid and pair.station and pair.station.valid) then
    status.status = "invalid-pair"
    return status
  end
  local key = pair_key(pair)
  local req = (key and root.requests and root.requests[key]) or pair.movement_request_0418
  status.state = pair.movement_controller_state_0418
  status.clamp = pair.movement_controller_clamp_0418
  if not req then
    status.status = "missing-request"
    status.clamp = clamp_reason(pair) or status.clamp
    pair.movement_controller_status_0418 = status.status
    return status
  end
  status.active = true
  status.owner = req.owner
  status.reason = req.reason
  status.expires_tick = req.expires_tick
  status.lease_until = req.lease_until
  status.long_action = req.long_action == true
  status.last_command_tick = req.last_command_tick
  status.last_distance_sq = req.last_distance_sq
  local expected_owner = owner and tostring(owner) or nil
  status.owner_match = (not expected_owner) or tostring(req.owner or "") == expected_owner
  if expected_owner and not status.owner_match then
    status.status = "replaced-by-other-owner"
    status.active = false
    pair.movement_controller_status_0418 = status.status
    return status
  end
  if req.expires_tick and req.expires_tick < now() then
    status.status = "expired"
    status.active = false
    pair.movement_controller_status_0418 = status.status
    return status
  end
  local d2 = dist_sq(pair.priest.position, req) or 999999999
  local radius = math.max(0.15, tonumber(req.radius) or M.default_radius)
  status.distance_sq = d2
  status.radius = radius
  local target,physical_reach,contact_error=Contact1514.resolve(pair,req)
  local reach = target and physical_reach or radius + arrival_padding(pair, req)
  if contact_error then
    status.status=contact_error;status.active=false;return status
  end
  if pair.movement_stabilize_until_0418 and now()<pair.movement_stabilize_until_0418 then
    status.status="clamped"
    status.clamp="movement-stabilizing"
    pair.movement_controller_status_0418=status.status
    return status
  end
  if d2 <= reach * reach then
    status.status = "arrived"
    status.arrived = true
    pair.movement_controller_status_0418 = status.status
    return status
  end
  local clamp = clamp_reason(pair)
  if clamp then
    status.status = "clamped"
    status.clamp = clamp
    pair.movement_controller_status_0418 = status.status
    return status
  end
  status.status = "active"
  pair.movement_controller_status_0418 = status.status
  return status
end

function M.combat_intent(pair, target, reason, opts)
  opts = opts or {}
  if not (pair and pair.priest and pair.priest.valid and target and target.valid) then return false end
  if is_space_pair(pair) then return false end
  local range = tonumber(opts.fire_range) or tonumber(_G.COMBAT_FIRE_RANGE) or M.combat_fire_range
  local approach = tonumber(opts.radius) or tonumber(_G.COMBAT_APPROACH_RADIUS) or math.max(1, range - 2)
  local d2 = dist_sq(pair.priest.position, target.position) or 999999
  pair.combat_target = target
  pair.target = target
  pair.movement_controller_combat_intent_0419 = {
    tick = now(),
    target_unit = target.unit_number,
    target_name = target.name,
    dist_sq = d2,
    reason = tostring(reason or "combat-intent")
  }
  if d2 > range * range then
    pair.mode = "moving-to-combat"
    return M.request(pair, target.position, reason or "combat-intent", {
      radius = approach,
      owner = "combat-intent",
      priority = tonumber(opts.priority) or 85,
      ttl = tonumber(opts.ttl) or 60 * 4,
      distraction = defines and defines.distraction and defines.distraction.by_enemy or nil
    })
  end
  -- The hidden/proxy turret owns damage.  Ground-priest attack commands cause
  -- Factorio unit AI to become a second pathing owner, so close-range combat
  -- intentionally stops/loiters instead of issuing defines.command.attack.
  pair.mode = "defending"
  return M.stop(pair, "combat-in-range-proxy-owns-damage")
end

function M.stop(pair, reason)
  if not (pair and pair.priest and pair.priest.valid) then return false end
  if IntentTrace1512.watching(pair) then IntentTrace1512.stop_intent(pair,reason,IntentTrace1512.site(3)) end
  if is_space_pair(pair) then
    local backend = void_backend()
    if backend and type(backend.stop) == "function" then return backend.stop(pair, reason) end
  end
  local root = ensure_root()
  local key = pair_key(pair)
  if key then root.requests[key] = nil; clear_active_request(root, key) end
  pair.movement_request_0418 = nil
  pair.movement_controller_reason_0418 = tostring(reason or "stop")
  root.stats.stops = (root.stats.stops or 0) + 1
  return direct_stop(pair.priest)
end

-- 0873: When a live 0851 return carrier already owns a physically mined
-- staffed station item, generic "return to YOUR station" enforcement is
-- contrary to the active 0823 lease: the item must go to the ORIGINAL Magos.
-- This is NOT an unrestricted leash exemption. Revalidate the exact active
-- writ, original priest IDs, broken-out Junior lease and one real item in an
-- engine-owned cargo hold on every enforcement tick. Never authorize mining,
-- transfer, teleporting, or a new return destination from this observation.
local function verified_first_reversal_cargo_return(pair)
  local tp=storage and storage.tech_priests
  if not(tp and type(tp.station_expansion_0256)=="table"
      and valid(pair and pair.station) and valid(pair.priest)
      and tp.pairs_by_station
      and tp.pairs_by_station[pair.station.unit_number]==pair) then return nil end
  for _,rec in pairs(tp.station_expansion_0256) do
    if type(rec)=="table" and rec.status=="active"
        and rec.station_item=="senior-cogitator-station" then
      local plan=rec.reversal_plan_0850
      local first=type(plan)=="table" and type(plan.stages)=="table"
        and plan.stages[1]
      local stage=rec.reversal_stage_0851
      local magos=tp.pairs_by_station[rec.worker_station_unit]
      if type(first)=="table" and type(stage)=="table"
          and type(stage.id)=="string" and stage.phase=="to-magos"
          and first.item=="junior-cogitator-station"
          and plan.status=="leaf-first-preflight-only"
          and plan.root_station_unit==rec.worker_station_unit
          and stage.id=="reversal-leaf:"..tostring(rec.id)..":"..
            tostring(first.station_unit)
          and stage.station_item=="junior-cogitator-station"
          and stage.leaf_station_unit==first.station_unit
          and stage.worker_station_unit==first.parent_station_unit
          and stage.worker_station_unit==pair.station.unit_number
          and stage.worker_priest_unit==pair.priest.unit_number
          and tp.pairs_by_station[stage.leaf_station_unit]==nil
          and valid(magos and magos.station) and valid(magos.priest)
          and magos.station.unit_number==rec.worker_station_unit
          and magos.station.surface==pair.station.surface
          and magos.station.force==pair.station.force
          and pair.priest.surface==magos.station.surface then
        local lease=StationRelocation0823.pending_for_record(stage)
        local cargo=StationCargo0824.get(pair,stage)
        -- Engine inventories can be invalidated by other callbacks. An
        -- unobservable count never grants distance-to-Magos authority.
        local readable,held=pcall(function()
          return cargo and valid(cargo.inventory)
            and cargo.inventory.get_item_count(stage.station_item)
        end)
        if lease and lease.status=="staged" and lease.reversal_leaf_0851
            and lease.old_unit==stage.leaf_station_unit
            and lease.worker_unit==pair.station.unit_number
            and lease.priest_unit==stage.leaf_priest_unit
            and valid(lease.priest)
            and lease.priest.unit_number==stage.leaf_priest_unit
            and not valid(lease.old_station)
            and cargo and cargo.status=="carrying"
            and valid(cargo.inventory)
            and readable and held==1 then
          return magos
        end
      end
    end
  end
  return nil
end

-- 0886: the 0853 Intermediate must walk 180 real tiles to its Junior
-- subordinate in the engine reversal fixture, although its ordinary hard
-- leash is only 56 tiles. The generic 0566 overleash return is not permission
-- to undo a live higher-command physical recovery journey. Verify the active
-- writ, real first depot inventory, worker/leaf priest identities and exact
-- controller owner/destination before preserving the 0853 route. A loaded
-- return ALSO requires a real 0823 mined-station lease and one counted 0824
-- item in the original worker's engine-owned carrier. Every other worker,
-- detached/forged cargo, unverified destination and priority owner remains
-- subject to the normal 0566 leash.
local function verified_second_reversal_leg(pair, request)
  local tp=storage and storage.tech_priests
  if not(tp and type(tp.station_expansion_0256)=="table"
      and valid(pair and pair.station) and valid(pair.priest)
      and tp.pairs_by_station
      and tp.pairs_by_station[pair.station.unit_number]==pair) then return nil end
  if request and request.owner~="station-recovery-0853"
      and request.owner~="movement-controller-enforcement-0566" then
    return nil
  end
  for _,rec in pairs(tp.station_expansion_0256) do
    if type(rec)=="table" and rec.status=="active"
        and rec.station_item=="senior-cogitator-station" then
      local plan=rec.reversal_plan_0850
      local stages=type(plan)=="table" and plan.stages
      local step=type(stages)=="table" and stages[2]
      local first=rec.reversal_stage_0851
      local stage=rec.reversal_stage_0853
      local magos=tp.pairs_by_station[rec.worker_station_unit]
      if type(step)=="table" and step.item=="junior-cogitator-station"
          and type(stage)=="table" and stage.reversal_stage_index==2
          and stage.id=="reversal-ancestor:"..tostring(rec.id)
            ..":2:"..tostring(step.station_unit)
          and stage.station_item=="junior-cogitator-station"
          and stage.leaf_station_unit==step.station_unit
          and stage.worker_station_unit==step.parent_station_unit
          and stage.worker_station_unit==pair.station.unit_number
          and stage.worker_priest_unit==pair.priest.unit_number
          and plan.status=="leaf-first-preflight-only"
          and plan.root_station_unit==rec.worker_station_unit
          and valid(magos and magos.station) and valid(magos.priest)
          and magos.station.surface==pair.station.surface
          and magos.station.force==pair.station.force
          and pair.priest.surface==pair.station.surface
          and pair.priest.force==pair.station.force
          and type(first)=="table" and first.phase=="in-magos-depot"
      then
        local entry=StationDepot0852.get_staged(magos,first)
        if entry then
          local destination,leg
          if stage.phase=="to-leaf" then
            local leaf=tp.pairs_by_station[stage.leaf_station_unit]
            if valid(leaf and leaf.station) and valid(leaf.priest)
                and leaf.station.name==stage.station_item
                and leaf.station.unit_number==stage.leaf_station_unit
                and leaf.priest.unit_number==stage.leaf_priest_unit
                and leaf.station.force==pair.station.force
                and leaf.station.surface==pair.station.surface then
              destination=leaf.station.position
              leg="leaf"
            end
          elseif stage.phase=="to-magos"
              or stage.phase=="at-magos-with-carried-item" then
            local lease=StationRelocation0823.pending_for_record(stage)
            local cargo=StationCargo0824.get(pair,stage)
            local readable,count=pcall(function()
              return cargo and valid(cargo.inventory)
                and cargo.inventory.get_item_count(stage.station_item)
            end)
            if lease and lease.status=="staged"
                and lease.reversal_ancestor_0853==true
                and lease.old_unit==stage.leaf_station_unit
                and lease.worker_unit==pair.station.unit_number
                and lease.priest_unit==stage.leaf_priest_unit
                and valid(lease.priest)
                and lease.priest.unit_number==stage.leaf_priest_unit
                and not valid(lease.old_station)
                and tp.pairs_by_station[stage.leaf_station_unit]==nil
                and cargo and cargo.status=="carrying"
                and cargo.station_unit==pair.station.unit_number
                and cargo.priest_unit==pair.priest.unit_number
                and valid(cargo.inventory) and readable and count==1 then
              destination=magos.station.position
              leg="return"
            end
          end
          if destination then
            if not request then
              return leg
            elseif request.owner=="station-recovery-0853" then
              local goal=request.ground_route_final_destination or request
              if request.reason=="station-recovery-"..leg.."-0853"
                  and request.priority==(leg=="return" and 56 or 45)
                  and (dist_sq(goal,destination) or math.huge)<=0.04 then
                return leg
              end
            elseif request.owner=="movement-controller-enforcement-0566"
                and request.reason=="movement-enforcement-overleash-return-0566"
                and (tonumber(request.priority) or 0)>=840
                and (dist_sq(request.ground_route_final_destination
                  or request,pair.station.position) or math.huge)<=0.04 then
              return leg
            end
          end
        end
      end
    end
  end
  return nil
end

-- 0940: 2.0.77 run 40609887869 proved the original Intermediate's
-- priority-70 first-Junior depot trip repeatedly collided with the generic
-- priority-840 overleash return. This is a *read-only*, narrowly owned
-- exception for the original empty-handed priest travelling to the real Magos
-- depot. 0919/0824 still own the actual walk, counted debit and custody.
-- Unlike a blanket leash override, both independent real station inventories,
-- the original priest, the child ghost writ and the current movement owner
-- must remain verifiable on every enforcement tick.
local function verified_first_junior_pickup_leg_0940(pair,request)
  if not(request and (request.owner=="station-recovery-first-junior-0939"
      or request.owner=="movement-controller-enforcement-0566")) then
    return false
  end
  local tp=storage and storage.tech_priests
  if type(tp)~="table" or type(tp.station_expansion_0256)~="table"
      or type(tp.pairs_by_station)~="table"
      or type(tp.pairs_by_priest)~="table" then return false end
  local follow=pair and pair.reversal_junior_followup_0920
  local root=type(follow)=="table"
    and tp.station_expansion_0256[follow.root_writ_id]
  if type(root)~="table" then return false end
  local step=root.reversal_junior_0919
  if type(step)~="table" then return false end
  local child=tp.station_expansion_0256[step.child_writ_id]
  if type(child)~="table" then return false end
  local junior=child.reversal_junior_0919
  local first=root.reversal_stage_0853
  local second=root.reversal_stage_0851
  local intermediate=root.reversal_stage_0854
  local magos=tp.pairs_by_station[root.worker_station_unit]
  if not(type(junior)=="table" and type(first)=="table"
      and type(second)=="table" and type(intermediate)=="table"
      and type(magos)=="table") then return false end
  if not(tp and tp.pairs_by_station and tp.pairs_by_priest
      and valid(pair and pair.station) and valid(pair.priest)
      and pair.station.name=="intermediate-cogitator-station"
      and tp.pairs_by_station[pair.station.unit_number]==pair
      and tp.pairs_by_priest[pair.priest.unit_number]==pair
      and pair.mode=="idle" and not(pair.dead or pair.recalling or pair.deploying)
      and not(pair.active_task or pair.current_task or pair.construction_task
        or pair.build_task or pair.combat_target or pair.repair_target
        or pair.direct_acquisition_task_0336 or pair.active_acquisition_0333
        or pair.direct_acquisition_custody_0513
        or pair.inventory_transfer_custody_0687)
      and root and root.status=="complete"
      and valid(magos and magos.station) and valid(magos.priest)
      and tp.station_reversal_followup_0911
      and tp.station_reversal_followup_0911[magos.station.unit_number]==root.id
      and root.worker_station_unit==magos.station.unit_number
      and root.station_item=="senior-cogitator-station"
      and magos.station.force==pair.station.force
      and magos.station.surface==pair.station.surface
      and pair.priest.force==pair.station.force
      and pair.priest.surface==pair.station.surface
      and intermediate and intermediate.leaf_priest_unit==pair.priest.unit_number
      and first and first.reversal_stage_index==2
      and first.station_item=="junior-cogitator-station"
      and first.phase=="in-magos-depot"
      and first.worker_priest_unit==pair.priest.unit_number
      and second and second.station_item=="junior-cogitator-station"
      and second.phase=="in-magos-depot"
      and second.worker_priest_unit==first.leaf_priest_unit
      and step and step.status=="ghost-reserved"
      and type(step.created_tick)=="number"
      and now()>=step.created_tick+120
      and child and child.status=="active"
      and child.station_item=="junior-cogitator-station"
      and child.station_entity=="junior-cogitator-station"
      and child.worker_station_unit==pair.station.unit_number
      and child.requester_station_unit==pair.station.unit_number
      and tp.station_expansion_by_worker_0256
      and tp.station_expansion_by_worker_0256[pair.station.unit_number]==child.id
      and child.ghost_unit==step.ghost_unit
      and type(junior)=="table" and junior.root_writ_id==root.id
      and junior.stage_id==first.id
      and junior.original_priest==first.leaf_priest_unit
      and junior.original_intermediate_priest==pair.priest.unit_number
      and junior.magos_station_unit==magos.station.unit_number
      and type(junior.pickup_started_tick)=="number"
      and now()>=junior.pickup_started_tick
      and now()-junior.pickup_started_tick<=7200
      and not StationCargo0824.has_record(child)) then
    return false
  end
  local ok_first,first_entry=pcall(StationDepot0852.get_staged,magos,first)
  local ok_second,second_entry=pcall(StationDepot0852.get_staged,magos,second)
  if not(ok_first and ok_second and first_entry and second_entry
      and first_entry~=second_entry
      and first_entry.status=="stored" and second_entry.status=="stored"
      and valid(first_entry.inventory) and valid(second_entry.inventory)
      and first_entry.inventory~=second_entry.inventory) then return false end
  local counted,a,b=pcall(function()
    return first_entry.inventory.get_item_count("junior-cogitator-station"),
      second_entry.inventory.get_item_count("junior-cogitator-station")
  end)
  if not(counted and a==1 and b==1) then return false end
  local destination=request.ground_route_final_destination or request
  if request.owner=="station-recovery-first-junior-0939" then
    return request.reason=="station-recovery-first-junior-depot-0939"
      and request.priority==70
      and (tonumber(request.expires_tick) or 0)>=now()
      and (dist_sq(destination,magos.station.position) or math.huge)<=0.04
  end
  return request.reason=="movement-enforcement-overleash-return-0566"
    and (tonumber(request.priority) or 0)>=840
    and (tonumber(request.expires_tick) or 0)>=now()
    and (dist_sq(destination,pair.station.position) or math.huge)<=0.04
end


-- 0946: the original rebuilt first Junior must make a real, empty-handed
-- journey to Magos for the separately staged second-Junior item. The 60-tile
-- generic leash cannot replace its 0944 depot route with priority-840 home
-- movement. This is a read-only enforcement exception, NOT a movement command,
-- station build, inventory credit, or permission to interrupt combat.
-- Every tick rechecks the exact second child, both independent 0852 holds,
-- original 0823 priest lease and bounded pickup clock. Lost custody or
-- substituted owners immediately restore ordinary 0566 enforcement.
local function verified_second_junior_pickup_leg_0946(pair,request)
  if not(request and (request.owner=="station-recovery-second-junior-0944"
      or request.owner=="movement-controller-enforcement-0566")) then
    return false
  end
  local tp=storage and storage.tech_priests
  if not(type(tp)=="table" and type(tp.station_expansion_0256)=="table"
      and type(tp.station_expansion_by_worker_0256)=="table"
      and type(tp.pairs_by_station)=="table"
      and type(tp.pairs_by_priest)=="table"
      and valid(pair and pair.station) and valid(pair.priest)
      and pair.station.name=="junior-cogitator-station"
      and tp.pairs_by_station[pair.station.unit_number]==pair
      and tp.pairs_by_priest[pair.priest.unit_number]==pair
      and pair.mode=="idle" and not(pair.dead or pair.recalling
        or pair.deploying or pair.active_task or pair.current_task
        or pair.construction_task or pair.build_task or pair.combat_target
        or pair.repair_target or pair.consecration_target
        or pair.direct_acquisition_task_0336 or pair.active_acquisition_0333
        or pair.direct_acquisition_custody_0513
        or pair.inventory_transfer_custody_0687
        or pair.station_crafting_task_0337)) then return false end
  local child=tp.station_expansion_0256[
    tp.station_expansion_by_worker_0256[pair.station.unit_number]]
  local follow=type(child)=="table" and child.reversal_second_junior_0943
  local root=type(follow)=="table"
    and tp.station_expansion_0256[follow.root_writ_id]
  if type(root)~="table" then return false end
  local first=root.reversal_stage_0853
  local second=root.reversal_stage_0851
  local step=root.reversal_second_junior_0943
  local first_step=root.reversal_junior_0919
  local first_child=type(first_step)=="table"
    and tp.station_expansion_0256[first_step.child_writ_id]
  local magos=tp.pairs_by_station[follow.magos_station_unit]
  local original=type(second)=="table"
    and tp.pairs_by_priest[second.leaf_priest_unit]
  local lease=type(second)=="table" and tp.station_relocation_0823
    and tp.station_relocation_0823[second.leaf_station_unit]
  if not(type(first)=="table" and type(second)=="table"
      and type(step)=="table" and type(first_step)=="table"
      and type(first_child)=="table"
      and root.status=="complete" and root.worker_station_unit
        ==follow.magos_station_unit
      and type(root.blocked_item)=="string"
      and root.blocked_item:sub(1,9)=="resource:"
      and valid(magos and magos.station) and valid(magos.priest)
      and tp.pairs_by_station[magos.station.unit_number]==magos
      and pair.station.force==magos.station.force
      and pair.station.surface==magos.station.surface
      and pair.priest.force==pair.station.force
      and pair.priest.surface==pair.station.surface
      and first.reversal_stage_index==2
      and first.leaf_priest_unit==pair.priest.unit_number
      and first.phase=="in-magos-depot"
      and first.station_item=="junior-cogitator-station"
      and tp.pairs_by_station[first.leaf_station_unit]==nil
      and first_child.status=="complete"
      and first_child.relocation_old_station_unit_0823==first.leaf_station_unit
      and first_child.ghost_position
      and (dist_sq(first_child.ghost_position,pair.station.position)
        or math.huge)<0.01
      and first_step.status=="ghost-reserved"
      and second.id==follow.stage_id
      and second.id=="reversal-leaf:"..tostring(root.id)..":"
        ..tostring(second.leaf_station_unit)
      and second.station_item=="junior-cogitator-station"
      and second.phase=="in-magos-depot"
      and second.worker_priest_unit==pair.priest.unit_number
      and second.leaf_priest_unit==follow.original_priest
      and tp.pairs_by_station[second.leaf_station_unit]==nil
      and original and valid(original.priest)
      and original.priest.unit_number==second.leaf_priest_unit
      and lease and lease.status=="staged"
      and lease.old_unit==second.leaf_station_unit
      and lease.priest_unit==second.leaf_priest_unit
      and lease.priest==original.priest
      and step.status=="ghost-reserved"
      and step.child_writ_id==child.id
      and step.ghost_unit==child.ghost_unit
      and type(step.created_tick)=="number"
      and now()>=step.created_tick+120
      and child.status=="active"
      and child.station_item=="junior-cogitator-station"
      and child.station_entity=="junior-cogitator-station"
      and child.worker_station_unit==pair.station.unit_number
      and child.requester_station_unit==pair.station.unit_number
      and follow.root_writ_id==root.id
      and follow.original_first_junior_priest==pair.priest.unit_number
      and follow.magos_station_unit==magos.station.unit_number
      and type(follow.pickup_started_tick)=="number"
      and now()>=follow.pickup_started_tick
      and now()-follow.pickup_started_tick<=7200) then return false end
  local first_entry=tp.station_reversal_depot_0852
    and tp.station_reversal_depot_0852[first.id]
  local second_entry=tp.station_reversal_depot_0852
    and tp.station_reversal_depot_0852[second.id]
  if not(type(first_entry)=="table" and type(second_entry)=="table"
      and first_entry~=second_entry
      and first_entry.status=="outbound"
      and second_entry.status=="stored"
      and first_entry.record_id==first.id
      and second_entry.record_id==second.id
      and second_entry.magos_station_unit==magos.station.unit_number
      and second_entry.magos_priest_unit==magos.priest.unit_number
      and first_entry.item=="junior-cogitator-station"
      and second_entry.item=="junior-cogitator-station"
      and valid(first_entry.inventory) and valid(second_entry.inventory)
      and first_entry.inventory~=second_entry.inventory) then return false end
  local counted,a,b=pcall(function()
    return first_entry.inventory.get_item_count("junior-cogitator-station"),
      second_entry.inventory.get_item_count("junior-cogitator-station")
  end)
  if not(counted and a==0 and b==1) then return false end
  local ok_cargo,has_cargo=pcall(StationCargo0824.has_record,child)
  if not ok_cargo or has_cargo then return false end
  local destination=request.ground_route_final_destination or request
  if request.owner=="station-recovery-second-junior-0944" then
    return request.reason=="station-recovery-second-junior-depot-0944"
      and request.priority==70
      and (tonumber(request.expires_tick) or 0)>=now()
      and (dist_sq(destination,magos.station.position) or math.huge)<=0.04
  end
  return request.reason=="movement-enforcement-overleash-return-0566"
    and (tonumber(request.priority) or 0)>=840
    and (tonumber(request.expires_tick) or 0)>=now()
    and (dist_sq(destination,pair.station.position) or math.huge)<=0.04
end

function M.enforce_pair(pair, reason)
  if not (pair and valid(pair.station) and valid(pair.priest)) or is_space_pair(pair) then return false, "not-ground-pair" end
  local root = ensure_root()
  local key = pair_key(pair)
  local distance = math.sqrt(dist_sq(pair.priest.position, pair.station.position) or 0)
  local request = (key and root.requests[key]) or pair.movement_request_0418
  local enforcement_return = request
    and request.owner == "movement-controller-enforcement-0566"
    and (tonumber(request.priority) or 0) >= 840
    and (dist_sq(request.ground_route_final_destination or request, pair.station.position) or math.huge) <= 0.04
  -- Release ONLY a prior 0566 home-return on a verified original paid
  -- ore-unload walk. The original movement owner still issues the walk.
  do
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    local mission=pair.remote_rail_outpost_0835
    local u=mission and mission.home_ore_0836
    if rail and u and type(rail.authorized_home_ore_walk_0836)=="function"then
      local reason=u.phase=="home-driver-ejected"
        and "original-home-wagon-pickup-0836"
        or "original-home-station-deposit-0836"
      local goal=reason=="original-home-wagon-pickup-0836"
        and mission.first_wagon_0836 and mission.first_wagon_0836.built_entity
        and mission.first_wagon_0836.built_entity.position
        or pair.station.position
      local active=request and request.owner=="rail-track-frontier-0836"
        and request.reason==reason
      local proof=active and request or {
        owner="rail-track-frontier-0836",reason=reason,
        ground_route_final_destination=goal}
      local point=active and pair.priest.position or goal
      local checked,allowed=pcall(
        rail.authorized_home_ore_walk_0836,pair,point,proof)
      if checked and allowed==true then
        if enforcement_return then
          M.stop(pair,"original-home-ore-paid-unload-handoff-0836")
          return true,"original-home-ore-paid-unload-handoff-0836"
        end
        if active then return false,"original-home-ore-unload-owned-0836" end
      end
    end
  end
  -- The controller alone releases its own priority-840 home return.
  -- A competing cargo or task lease is never preempted. Every call checks
  -- original priest/train identities, both counted stops and live fuel.
  if enforcement_return and request
      and (request.reason=="movement-enforcement-overleash-return-0566"
        or request.reason=="movement-enforcement-return-0566"
        or request.reason=="movement-enforcement-stale-return-0566") then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and
        type(rail.authorized_original_train_boarding_walk_0836)=="function"then
      local checked,ready=pcall(
        rail.authorized_original_train_boarding_walk_0836,
        pair,pair.priest.position,request)
      if checked and ready==true then
        M.stop(pair,"original-paid-train-boarding-safety-handoff-0836")
        root.stats.original_paid_train_boarding_safety_handoffs_0836=
          (root.stats.original_paid_train_boarding_safety_handoffs_0836 or 0)+1
        return true,"original-paid-train-boarding-safety-handoff-0836"
      end
    end
  end
  -- Release only our own overleash return when the original 0338 drill
  -- carries a real paid item and the same Magos was natively ejected.
  if enforcement_return then
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and type(rail.authorized_original_remote_drill_walk_0836)=="function"then
      local checked,allowed=pcall(
        rail.authorized_original_remote_drill_walk_0836,
        pair,pair.priest.position,request)
      if checked and allowed==true then
        M.stop(pair,"original-remote-drill-construction-safety-handoff-0836")
        return true,"original-remote-drill-construction-safety-handoff-0836"
      end
    end
  end
  -- After the ORIGINAL 0338 physically builds its paid remote drill, the
  -- original Magos must not be recalled 400 tiles before the expedition can
  -- acquire ore. No new movement owner or distance waiver is granted: this
  -- read-only native duty check expires and demands the same completed item.
  do
    local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if rail and
        type(rail.authorized_original_remote_drill_hold_0836)=="function"then
      local checked,authorized=pcall(
        rail.authorized_original_remote_drill_hold_0836,pair)
      if checked and authorized==true then
        if enforcement_return then
          M.stop(pair,"original-native-remote-drill-completion-safety-handoff-0836")
          return true,"original-native-remote-drill-completion-safety-handoff-0836"
        end
        return false,"original-native-remote-drill-paid-site-duty-owned-0836"
      end
    end
  end
  if distance > M.hard_leash(pair) then
    -- Sample actual native 0566/0338 contention before a return replaces
    -- the original movement. Observation only; no admission or custody change.
    local mission=pair.remote_rail_outpost_0835
    local remote=mission and mission.first_remote_drill_0836
    if remote and remote.disembark_confirmed==true
        and type(remote.disembark_tick)=="number"
        and now()-remote.disembark_tick<=15000
        and (not remote.last_0566_site_probe_tick_0836
          or now()-remote.last_0566_site_probe_tick_0836>=600)
        and type(log)=="function" then
      remote.last_0566_site_probe_tick_0836=now()
      local task=pair.construction_task_0338
      local req=pair.movement_request_0418
      log("[TP-0836-0566-BOUNDARY] tick="..tostring(now())..
        " dist="..tostring(distance)..
        " priest_x="..tostring(pair.priest.position.x)..
        " priest_y="..tostring(pair.priest.position.y)..
        " phase="..tostring(remote.phase)..
        " task_phase="..tostring(task and task.phase)..
        " task_owned="..tostring(task and task.request_value==remote.request)..
        " custody="..tostring(pair.construction_custody_0338~=nil)..
        " request_owner="..tostring(request and request.owner)..
        " request_reason="..tostring(request and request.reason)..
        " pair_owner="..tostring(req and req.owner)..
        " canonical_same="..tostring(request==req)..
        " enforcement_return="..tostring(enforcement_return)..
        " paid_receipt="..tostring(remote.paid_drill_completion_0836 and
          remote.paid_drill_completion_0836.native_0338_paid))
    end
    -- 0836 original paid rail construction is a physically verified track
    -- contact, not a general overleash exemption.  Require the same live
    -- 0338 owner and authentic last connected rail that 0574 checked.
    -- Revoked requests, completed tasks, foreign cargo and idle priests
    -- continue through the ordinary 0566 safety return below.
    local frontier=rawget(_G,"TechPriestsRailTrackFrontier0836")
    if request and request.owner=="construction-planner-0338"
      and request.reason=="construction-site-standoff-0338"
      and frontier
      and type(frontier.authorized_paid_rail_contact_0836)=="function"then
      local checked,authorized=pcall(
        frontier.authorized_paid_rail_contact_0836,pair,
        pair.priest.position,request.reason,{owner=request.owner})
      if checked and authorized==true then
        root.stats.original_paid_rail_contacts_preserved_0836=
          (root.stats.original_paid_rail_contacts_preserved_0836 or 0)+1
        return false,"original-paid-rail-contact-owned-0836"
      end
    end
    -- The physically ejected original Magos may walk ONLY from its real
    -- paid remote stop to the exact current 0338 drill site with counted cargo.
    if request and request.owner=="construction-planner-0338"
      and (request.reason=="construction-site-standoff-0338"
        or request.reason=="construction-clear-occupied-site-0338"
        or request.reason=="construction-clear-ghost-footprint-0338")
      and frontier
      and type(frontier.authorized_original_remote_drill_walk_0836)=="function"then
      local checked,authorized=pcall(
        frontier.authorized_original_remote_drill_walk_0836,pair,
        pair.priest.position,request)
      if checked and authorized==true then
        return false,"original-native-remote-drill-contact-owned-0836"
      end
    end
    -- Unlike a build-site contact, the *journey* can take many ticks
    -- outside a Magos' leash. Keep the original 0338 source/site route only
    -- while its pending physical rail writ, genuine source/cargo and nearby
    -- original native rail identities are all still valid. No other priest
    -- or ordinary work gains this exception.
    if request and request.owner=="construction-planner-0338"
      and frontier
      and type(frontier.authorized_paid_rail_transit_0836)=="function"then
      local checked,authorized=pcall(
        frontier.authorized_paid_rail_transit_0836,pair,
        pair.priest.position,request)
      if checked and authorized==true then
        root.stats.original_paid_rail_transits_preserved_0836=
          (root.stats.original_paid_rail_transits_preserved_0836 or 0)+1
        return false,"original-paid-rail-transit-owned-0836"
      end
    end
    -- Preserve the same live 0528 ORIGINAL fuel custody and native corridor
    -- while the priest physically walks beyond ordinary station leash.
    -- A cleared/foreign/stale task immediately returns to ordinary 0566.
    if request and request.owner=="logistics_machine_fulfillment_0528"
      and request.reason=="machine-logistics-move-to-machine-0528"
      and frontier and
      type(frontier.authorized_original_train_fuel_walk_0836)=="function"then
      local checked,authorized=pcall(
        frontier.authorized_original_train_fuel_walk_0836,pair,
        pair.priest.position,request)
      if checked and authorized==true then
        root.stats.original_paid_train_fuel_walk_preserved_0836=
          (root.stats.original_paid_train_fuel_walk_preserved_0836 or 0)+1
        return false,"original-paid-train-fuel-walk-owned-0836"
      end
    end
    -- Never turn a physically authorized original Magos boarding approach
    -- into a higher-priority 0566 return solely for crossing the home leash.
    if request and request.owner=="rail-track-frontier-0836"
        and request.reason=="original-train-physical-boarding-0836" then
      local rail=rawget(_G,"TechPriestsRailTrackFrontier0836")
      if rail and
          type(rail.authorized_original_train_boarding_walk_0836)=="function"then
        local checked,allowed=pcall(
          rail.authorized_original_train_boarding_walk_0836,
          pair,pair.priest.position,request)
        if checked and allowed==true then
          root.stats.original_paid_train_boarding_routes_preserved_0836=
            (root.stats.original_paid_train_boarding_routes_preserved_0836 or 0)+1
          return false,"original-paid-train-boarding-route-owned-0836"
        end
      end
    end
    local courier_ok,courier_authorized=pcall(
      ResourceReturnMovement0953.authorized,pair,request)
    if courier_ok and courier_authorized then
      if enforcement_return then
        M.stop(pair,"resource-courier-generic-overleash-handoff-0953")
        root.stats.resource_courier_safety_handoffs_0953=
          (root.stats.resource_courier_safety_handoffs_0953 or 0)+1
        return true,"resource-courier-safety-handoff"
      end
      root.stats.resource_courier_routes_preserved_0953=
        (root.stats.resource_courier_routes_preserved_0953 or 0)+1
      return false,"resource-courier-physical-route-owned"
    end
    if verified_first_junior_pickup_leg_0940(pair,request) then
      if enforcement_return then
        -- Release only the generic safety return. The original 0919 broker
        -- must submit the genuine priority-70 route again; no forced retarget.
        M.stop(pair,"first-junior-depot-generic-overleash-handoff-0940")
        root.stats.first_junior_pickup_safety_handoffs_0940=
          (root.stats.first_junior_pickup_safety_handoffs_0940 or 0)+1
        return true,"first-junior-pickup-safety-handoff"
      end
      root.stats.first_junior_pickup_routes_preserved_0940=
        (root.stats.first_junior_pickup_routes_preserved_0940 or 0)+1
      return false,"first-junior-pickup-physical-route-owned"
    end
    if verified_second_junior_pickup_leg_0946(pair,request) then
      if enforcement_return then
        M.stop(pair,"second-junior-depot-generic-overleash-handoff-0946")
        root.stats.second_junior_pickup_safety_handoffs_0946=
          (root.stats.second_junior_pickup_safety_handoffs_0946 or 0)+1
        return true,"second-junior-pickup-safety-handoff"
      end
      root.stats.second_junior_pickup_routes_preserved_0946=
        (root.stats.second_junior_pickup_routes_preserved_0946 or 0)+1
      return false,"second-junior-pickup-physical-route-owned"
    end
    local second_leg=verified_second_reversal_leg(pair,request)
    if second_leg then
      if enforcement_return and (tonumber(request.expires_tick) or 0)>=now() then
        M.stop(pair,"second-reversal-generic-overleash-handoff-0886")
        root.stats.second_reversal_safety_handoffs_0886=
          (root.stats.second_reversal_safety_handoffs_0886 or 0)+1
        return true,"second-reversal-safety-handoff"
      end
      root.stats.second_reversal_routes_preserved_0886=
        (root.stats.second_reversal_routes_preserved_0886 or 0)+1
      return false,"second-reversal-physical-"..second_leg.."-owned"
    end
    local verified_magos=verified_first_reversal_cargo_return(pair)
    if verified_magos then
      -- Release ONLY an earlier generic distance-to-home safety command.
      -- Combat, player, other emergency and custody owners are untouched.
      -- 0850 must still submit the genuine Magos return via canonical 0418.
      if enforcement_return and (tonumber(request.expires_tick) or 0)>=now() then
        M.stop(pair,"reversal-cargo-verified-physical-home-handoff-0873")
        root.stats.reversal_cargo_safety_handoffs_0873=
          (root.stats.reversal_cargo_safety_handoffs_0873 or 0)+1
        return true,"reversal-cargo-safety-handoff"
      end
      root.stats.reversal_cargo_routes_preserved_0873=
        (root.stats.reversal_cargo_routes_preserved_0873 or 0)+1
      return false,"reversal-physical-cargo-return-owned"
    end
    -- Preserve a live safety route instead of restarting Factorio pathing
    -- every enforcement tick; only expired or displaced routes are replaced.
    if enforcement_return and (tonumber(request.expires_tick) or 0) >= now() then
      request.expires_tick = now() + 600
      root.stats.overleash_returns_preserved_0566 = (root.stats.overleash_returns_preserved_0566 or 0) + 1
      return false, "overleash-return-in-progress"
    end
    M.stop(pair, "movement-overleash-0566")
    local moved = M.request(pair, pair.station.position, "movement-enforcement-overleash-return-0566", {
      radius = 1.0, owner = "movement-controller-enforcement-0566", priority = 840,
      ttl = 600, distraction = defines and defines.distraction and defines.distraction.none,
      bounds_exempt = true,
    })
    root.stats.overleash_returns_0566 = (root.stats.overleash_returns_0566 or 0) + 1
    return moved == true, "overleash-return"
  end
  -- Release priority 840 once the priest is back inside its work envelope.
  if enforcement_return and distance <= M.work_radius(pair) then
    M.stop(pair, "movement-overleash-return-complete-0566")
    return true, "overleash-return-released"
  end
  if request then
    local allowed = M.position_allowed(pair, request, request.reason or reason, {
      owner=request.owner,
      ground_route_chunked=request.ground_route_chunked,
      ground_route_final_destination=request.ground_route_final_destination,
    })
    if not allowed then
      M.stop(pair, "stale-far-movement-request-0566")
      M.request(pair, pair.station.position, "movement-enforcement-stale-return-0566", {
        radius = 1.0, owner = "movement-controller-enforcement-0566", priority = 840,
        ttl = 600, distraction = defines and defines.distraction and defines.distraction.none,
        bounds_exempt = true,
      })
      root.stats.stale_requests_rejected_0566 = (root.stats.stale_requests_rejected_0566 or 0) + 1
      return true, "stale-request-return"
    end
  end
  if valid(pair.combat_target) then
    local allowed = M.position_allowed(pair, pair.combat_target.position, "combat-target-0566", { owner = "combat-target" })
    if not allowed then
      if CombatSafety and type(CombatSafety.clear_invalid_combat_state) == "function" then
        pcall(CombatSafety.clear_invalid_combat_state, pair, "far-combat-target-0566")
      else
        pair.combat_target = nil
        pair.paused_by_combat = nil
      end
      root.stats.far_combat_targets_cleared_0566 = (root.stats.far_combat_targets_cleared_0566 or 0) + 1
      return true, "far-combat-target-cleared"
    end
  end
  return false, "clean"
end

function M.enforcement_service(event, budget)
  local root = ensure_root()
  local list = {}
  for key, pair in pairs(pairs_by_station()) do
    if pair and valid(pair.station) and valid(pair.priest) and not is_space_pair(pair) then list[#list + 1] = { key = tostring(key), pair = pair } end
  end
  table.sort(list, function(a, b) return a.key < b.key end)
  if #list == 0 then return { processed = 0, acted = 0, detail = "no-ground-pairs" } end
  local limit = math.max(1, math.min(#list, math.floor(tonumber(budget) or M.enforcement_budget)))
  local start = (tonumber(root.enforcement_cursor) or 0) % #list + 1
  local processed, acted = 0, 0
  for offset = 0, limit - 1 do
    local pair = list[((start + offset - 1) % #list) + 1].pair
    processed = processed + 1
    local ok, did = pcall(M.enforce_pair, pair, "broker-enforcement-0566")
    if ok and did == true then acted = acted + 1 end
    if not ok then root.stats.enforcement_errors_0566 = (root.stats.enforcement_errors_0566 or 0) + 1 end
  end
  root.enforcement_cursor = (start + limit - 2) % #list + 1
  root.stats.enforcement_processed_0566 = (root.stats.enforcement_processed_0566 or 0) + processed
  root.stats.enforcement_acted_0566 = (root.stats.enforcement_acted_0566 or 0) + acted
  return { processed = processed, acted = acted, exhausted = processed >= limit and processed < #list, detail = "ground-envelope-enforcement" }
end

-- A route is owned by a single objective waypoint. Measure persistent
-- divergence on that *accepted* route, never against a rejected retarget.
local function off_objective_route(req, position)
  local origin = req.recovery_route_origin
  if not (origin and position) then return false end
  local dx, dy = req.x - origin.x, req.y - origin.y
  local length_sq = dx * dx + dy * dy
  if length_sq < 0.25 then return false end
  local t = math.max(0, math.min(1,
    ((position.x - origin.x) * dx + (position.y - origin.y) * dy) / length_sq))
  local projected = { x = origin.x + dx * t, y = origin.y + dy * t }
  return (dist_sq(position, projected) or 0) > M.recovery_off_route_distance_sq
end

-- 0877: Physical station recovery is an acceptance-gated journey. A
-- waypoint recovery may reissue the real Factorio ground command, but must
-- never teleport the carrier or its original-priest custody through terrain.
-- 1510 applies the same native-only recovery to ordinary ground work.
local function physical_station_recovery_route(req)
  if not (req and type(req.owner)=="string") then return false end
  local suffix=req.owner:match("^station%-recovery%-(%d%d%d%d)$")
  if suffix~="0851" and suffix~="0853"
      and suffix~="0854" and suffix~="0855" then return false end
  return req.reason=="station-recovery-leaf-"..suffix
    or req.reason=="station-recovery-return-"..suffix
end

local function recover_bad_route(pair, req, reason)
  local priest = pair.priest
  if req.crossing_managed_1507 then
    -- A stale or incomplete learned route may only ask native movement to
    -- retry the authorized final goal. Never enter coordinate-teleport
    -- recovery, even if an obstacle appeared without a raised event.
    local goal=req.ground_route_final_destination or req
    if not M.position_allowed(pair,goal,req.reason,{owner=req.owner,
      ground_route_final_destination=goal}) then return false,"crossing-goal-not-authorized" end
    if not movement_command_budget_allowed(req) then return false,"crossing-native-budget-deferred" end
    req.x,req.y=goal.x,goal.y
    req.ground_route_chunked,req.crossing_token_1507=false,nil
    local accepted=direct_go_to(priest,req,req.radius,req.distraction)
    if accepted then
      req.last_command_tick,req.last_progress_tick=now(),now()
      req.last_progress_position={x=priest.position.x,y=priest.position.y}
      req.recovery_route_origin={x=priest.position.x,y=priest.position.y}
      req.recovery_last_position={x=priest.position.x,y=priest.position.y}
      req.recovery_last_motion_tick=now()
      req.recovery_wrong_direction_since,req.recovery_wrong_position_since=nil,nil
      pair.movement_controller_state_0418="crossing-native-repath"
    end
    return accepted,"crossing-native-repath"
  end
  local physical_courier = req.owner=="resource-return-courier-0953"
  local physical_surplus = req.owner=="station-surplus-relay-1208"
  if physical_station_recovery_route(req) or physical_courier
      or physical_surplus then
    -- An actual ore courier may only repath its still-authorized physical
    -- mission. Invalidated custody or route ownership must NEVER fall through
    -- to the legacy coordinate-teleport recovery.
    if physical_courier then
      local ok, authorized=pcall(ResourceReturnMovement0953.authorized,pair,req)
      if not(ok and authorized) then
        return false,"resource-courier-physical-route-unverified"
      end
    end
    if physical_surplus then
      local ok,authorized=pcall(StationSurplusResupply1208.authorized_movement,
        pair,req)
      if not(ok and authorized) then
        return false,"station-surplus-physical-custody-route-unverified"
      end
    end
    -- Reissue only the currently owned, already-authorized waypoint. If the
    -- engine or command budget refuses, retain the route and actual cargo.
    -- Neither failure nor success is a claim of physical arrival.
    if not movement_command_budget_allowed(req) then
      return false,physical_courier
        and "resource-courier-physical-repath-budget-deferred"
        or "station-recovery-physical-repath-budget-deferred"
    end
    -- A short straight-line waypoint can be unreachable even though the
    -- final Magos destination has a traversable detour. After an observed
    -- sustained route failure, ask Factorio's actual pathfinder for the full
    -- authorized goal; never substitute a coordinate jump or claim arrival.
    local final=req.ground_route_chunked and req.ground_route_final_destination
    local full_goal=type(final)=="table" and type(final.x)=="number"
      and type(final.y)=="number"
      and (dist_sq(final,req) or 0)>0.04
    local destination=full_goal and final or req
    local issued=direct_go_to(priest,destination,
      math.max(0.15,tonumber(req.radius) or M.default_radius),req.distraction)
    if not issued then
      return false,physical_courier
        and "resource-courier-physical-repath-refused"
        or "station-recovery-physical-repath-refused"
    end
    if full_goal then
      -- This is still the same approved request/owner. Store the new native
      -- destination so later status checks cannot mistake the old waypoint
      -- for physical arrival. Preserve final-goal provenance across reload.
      req.x=final.x
      req.y=final.y
      req.ground_route_chunked=false
    end
    local position={x=priest.position.x,y=priest.position.y}
    req.last_command_tick=now()
    req.last_progress_position=position
    req.last_progress_tick=now()
    req.recovery_route_origin=position
    req.recovery_last_position=position
    req.recovery_last_motion_tick=now()
    req.recovery_wrong_direction_since=nil
    req.recovery_wrong_position_since=nil
    pair.movement_controller_state_0418=physical_courier
      and "resource-courier-physical-repath-0969"
      or "station-recovery-physical-repath"
    local root=ensure_root()
    if physical_courier then
      root.stats.resource_courier_physical_repaths_0969=
        (root.stats.resource_courier_physical_repaths_0969 or 0)+1
    else
      root.stats.station_recovery_physical_repaths_0877=
        (root.stats.station_recovery_physical_repaths_0877 or 0)+1
    end
    return true
  end
  -- A character Magos is the original physical railway passenger. It may
  -- only walk through engine physics under 0418; no recovery teleport ever.
  if priest.type=="character" then
    return false,"original-character-native-walk-recovery-only"
  end
  -- Ordinary workers also recover by actual native navigation. A clear
  -- destination is not proof of a clear intervening path. Projecting a
  -- displaced worker onto an old route and teleporting it there could jump
  -- arbitrarily far, or across walls, and mask the jump from the sampler.
  local goal=req.ground_route_final_destination or req
  if not M.position_allowed(pair,goal,req.reason,{owner=req.owner,
      ground_route_chunked=req.ground_route_chunked,
      ground_route_final_destination=goal}) then
    return false,"native-recovery-goal-not-authorized"
  end
  if not movement_command_budget_allowed(req) then
    return false,"native-recovery-budget-deferred"
  end
  if not direct_go_to(priest,goal,math.max(.15,tonumber(req.radius) or M.default_radius),defines.distraction.none) then
    return false,"native-recovery-command-refused"
  end
  req.x,req.y=goal.x,goal.y
  req.ground_route_chunked=false
  local pos={x=priest.position.x,y=priest.position.y}
  req.recovery_route_origin=pos
  req.recovery_last_position=pos
  req.recovery_last_motion_tick=now()
  req.recovery_wrong_direction_since=nil
  req.recovery_wrong_position_since=nil
  req.recovery_last_attempt_tick=now()
  req.last_command_tick=now()
  req.last_progress_position=pos
  req.last_progress_tick=now()
  pair.movement_controller_state_0418="native-repath-1510"
  pair.movement_controller_last_recovery_0418={tick=now(),reason=reason,
    owner=req.owner,from=pos,to={x=goal.x,y=goal.y},native=true}
  local root=ensure_root()
  root.stats.waypoint_recovery_native_repaths_1510=(root.stats.waypoint_recovery_native_repaths_1510 or 0)+1
  metric("path_waypoint_recovery_native_repaths_1510",1)
  return true
end

local function watch_bad_route(pair, req)
  if M.recovery_enabled == false or (tonumber(req.last_command_tick) or 0) <= 0 then
    return false
  end
  local tick = now()
  local pos = pair.priest.position
  local previous = req.recovery_last_position
  if not previous then
    req.recovery_last_position = { x = pos.x, y = pos.y }
    req.recovery_last_motion_tick = tick
    return false
  end
  local moved_sq = dist_sq(previous, pos) or 0
  if moved_sq >= M.recovery_min_motion_sq then
    req.recovery_last_motion_tick = tick
    local toward = (pos.x - previous.x) * (req.x - previous.x)
      + (pos.y - previous.y) * (req.y - previous.y)
    if toward < -M.recovery_min_motion_sq then
      req.recovery_wrong_direction_since =
        req.recovery_wrong_direction_since or tick
    else
      req.recovery_wrong_direction_since = nil
    end
    req.recovery_last_position = { x = pos.x, y = pos.y }
  end
  if off_objective_route(req, pos) then
    req.recovery_wrong_position_since = req.recovery_wrong_position_since or tick
  else
    req.recovery_wrong_position_since = nil
  end
  local reason
  if req.recovery_wrong_direction_since and
    tick - req.recovery_wrong_direction_since >= M.recovery_wrong_direction_ticks
  then reason = "wrong-direction"
  elseif req.recovery_wrong_position_since and
    tick - req.recovery_wrong_position_since >= M.recovery_wrong_position_ticks
  then reason = "wrong-position"
  elseif tick - (req.recovery_last_motion_tick or tick) >= M.recovery_stalled_ticks
  then reason = "stalled-off-target" end
  if not reason or tick - (req.recovery_last_attempt_tick or -1000000)
    < M.recovery_retry_ticks then return false end
  req.recovery_last_attempt_tick = tick
  local recovered, why = recover_bad_route(pair, req, reason)
  if recovered then return true end
  local root = ensure_root()
  root.stats.waypoint_recovery_blocked =
    (root.stats.waypoint_recovery_blocked or 0) + 1
  req.last_recovery_blocker = why
  return false
end

-- Native command 6 (wander) was witnessed with unchanged active intent.
-- Stop that unowned command and retry the SAME goal under existing admission.
local function native_wander_recovery(pair,req)
  local p=pair.priest
  if p.type~="unit" or not(defines and defines.command and defines.command.wander) or req.last_command_tick==0 then return false end
  local ok,cmd=pcall(function()
    local c=p.commandable;return c and c.valid and c.command or nil
  end)
  if not ok or not cmd or cmd.type~=defines.command.wander then return false end
  if IntentTrace1512.watching(pair)then IntentTrace1512.note(pair,"native-wander-during-lease",
    {issued_tick=req.last_command_tick,owner=req.owner,reason=req.reason})end
  if direct_stop(p)then
    Contact1514.reject(req)
    req.last_command_tick=0;req.native_retry_tick_1513=now()+60
    req.last_progress_position={x=p.position.x,y=p.position.y};req.last_progress_tick=now()
    req.recovery_route_origin={x=p.position.x,y=p.position.y};req.recovery_last_position={x=p.position.x,y=p.position.y}
    req.recovery_last_motion_tick=now();req.recovery_wrong_direction_since=nil;req.recovery_wrong_position_since=nil
    pair.movement_controller_state_0418="native-wander-stopped-1513"
    local r=ensure_root();r.stats.native_wander_stops_1513=(r.stats.native_wander_stops_1513 or 0)+1
  end
  return true
end

local function apply_request(pair, req)
  if not (pair and pair.priest and pair.priest.valid and req) then return false end
  local priest = pair.priest
  local reason = clamp_reason(pair)
  if reason then
    pair.movement_controller_clamp_0418 = reason
    -- A stopped native command needs reissue when a legitimate clamp ends.
    if direct_stop(priest) then req.last_command_tick=0 end
    return false
  end
  pair.movement_controller_clamp_0418 = nil

  if req.crossing_token_1507 then
    local still_current=TraversableCrossings1507.validate(req.crossing_token_1507,pair)
    if not still_current then
      -- This also handles a temporarily exhausted validation budget. Continue
      -- the same job with native movement instead of idling or reusing advice
      -- whose chunk revisions were not fully checked this tick.
      local goal=req.ground_route_final_destination or req
      if not M.position_allowed(pair,goal,req.reason,
        {owner=req.owner,ground_route_final_destination=goal}) then
        direct_stop(priest)
        pair.movement_controller_state_0418="crossing-goal-no-longer-authorized"
        return false
      end
      req.x,req.y=goal.x,goal.y
      req.ground_route_chunked,req.crossing_token_1507=false,nil
      req.last_command_tick=0
    end
  end

  local d2 = dist_sq(priest.position, req) or 999999
  req.last_distance_sq = d2
  local radius = math.max(0.15, tonumber(req.radius) or M.default_radius)
  -- Service and read-only status must agree about physical arrival.
  -- Cargo transfers may not inherit the generic loiter allowance.
  local target,physical_reach,contact_error=Contact1514.resolve(pair,req)
  if contact_error then
    if (req.last_command_tick or 0)>0 then direct_stop(priest);req.last_command_tick=0 end
    pair.movement_controller_state_0418=contact_error
    return false
  end
  local loiter_pad = arrival_padding(pair, req)
  local reach=target and physical_reach or radius+loiter_pad
  if d2 <= reach*reach then
    local final = req.ground_route_chunked and req.ground_route_final_destination
    local remaining_sq = final and dist_sq(priest.position, final) or 0
    if final and remaining_sq > (radius + loiter_pad) * (radius + loiter_pad) then
      -- Advance a real route segment without waiting for another family to
      -- re-submit the goal. The engine is issued only the next short hop.
      if req.crossing_managed_1507 then
        local next_point,token=TraversableCrossings1507.select(pair,final,M.visible_ground_segment,req.radius)
        if next_point and not M.position_allowed(pair,next_point,req.reason,
          {owner=req.owner,ground_route_final_destination=final}) then next_point,token=nil,nil end
        req.x,req.y=(next_point or final).x,(next_point or final).y
        req.ground_route_chunked,req.crossing_token_1507=next_point~=nil,token
      else
        local remaining = math.sqrt(remaining_sq)
        local ratio = math.min(1, M.visible_ground_segment / remaining)
        req.x = priest.position.x + (final.x - priest.position.x) * ratio
        req.y = priest.position.y + (final.y - priest.position.y) * ratio
      end
      req.updated_tick = now()
      req.expires_tick = math.max(tonumber(req.expires_tick) or 0, now() + 600)
      req.last_command_tick = 0
      req.last_progress_position = nil
      req.last_progress_tick = now()
      req.recovery_route_origin = { x = priest.position.x, y = priest.position.y }
      req.recovery_last_position = { x = priest.position.x, y = priest.position.y }
      req.recovery_last_motion_tick = now()
      req.recovery_wrong_direction_since = nil
      req.recovery_wrong_position_since = nil
      pair.movement_controller_state_0418 = "ground-waypoint-advanced"
      local root = ensure_root()
      root.stats.ground_waypoints_advanced = (root.stats.ground_waypoints_advanced or 0) + 1
      return false
    end
    pair.movement_controller_state_0418 = "loitering"
    if (req.last_command_tick or 0)>0 or not target then
      if direct_stop(priest) then req.last_command_tick=0 end
    end
    return true
  end

  -- Native characters cannot use unit path commands. Re-steer their
  -- actual walking_state from the same authorized 0418 lease each pulse.
  if priest.type=="character" then
    local in_vehicle,vehicle=pcall(function() return priest.vehicle end)
    if in_vehicle and vehicle and vehicle.valid then
      pair.movement_controller_state_0418="native-original-character-onboard"
      return false
    end
    if not movement_command_budget_allowed(req) then
      pair.movement_controller_state_0418="character-walk-budget-deferred"
      return false
    end
    local walked=direct_go_to(priest,req,radius,req.distraction)
    if walked then
      req.last_command_tick=now()
      pair.movement_controller_state_0418="original-character-native-walking"
    end
    return walked
  end

  -- A sustained wrong position, direction or stall triggers a budgeted
  -- native repath to the authorized goal, never a coordinate relocation.
  if native_wander_recovery(pair,req)then return false end
  if (req.native_retry_tick_1513 or 0)>now()then return false end
  req.native_retry_tick_1513=nil
  if not target and watch_bad_route(pair, req) then return true end

  -- A fixed command refresh restarts Factorio's native pathfinding even
  -- while a unit is navigating correctly. Observe real movement, and only
  -- repath when the priest has stopped making physical progress.
  local last = req.last_progress_position
  if not last or (dist_sq(priest.position, last) or 0) >= 0.25 then
    req.last_progress_position = { x = priest.position.x, y = priest.position.y }
    req.last_progress_tick = now()
  end
  local stalled = now() - (tonumber(req.last_progress_tick) or now()) >= M.stall_repath_ticks
  local can_retry = now() - (tonumber(req.last_command_tick) or 0) >= M.stall_repath_ticks
  if req.last_command_tick == 0 or (stalled and can_retry) then
    if not movement_command_budget_allowed(req) then
      pair.movement_controller_state_0418 = "movement-budget-deferred-0577"
      local root = ensure_root()
      root.stats.movement_budget_deferred_0577 = (root.stats.movement_budget_deferred_0577 or 0) + 1
      metric("movement_budget_deferred_0577", 1)
      return false
    end
    local destination,command_radius=req,radius
    if target then
      if stalled and can_retry then Contact1514.reject(req) end
      local why
      destination,command_radius,why=Contact1514.select(ensure_root(),pair,req,target,physical_reach)
      if not destination then
        pair.movement_controller_state_0418=why
        return false
      end
      if not M.position_allowed(pair,destination,req.reason,{owner=req.owner,
        ground_route_final_destination=req.ground_route_final_destination or req}) then
        Contact1514.reject(req);return false
      end
    end
    local ok = direct_go_to(priest,destination,command_radius,req.distraction)
    if not ok and target then Contact1514.reject(req) end
    if ok then
      if req.last_command_tick ~= 0 then
        local root = ensure_root()
        root.stats.stalled_repaths = (root.stats.stalled_repaths or 0) + 1
      end
      req.last_command_tick = now()
      req.last_progress_tick = now()
      req.last_progress_position = { x = priest.position.x, y = priest.position.y }
      pair.movement_controller_state_0418 = "moving"
      pair.movement_controller_last_command_0418 = { tick = now(), x = destination.x, y = destination.y, reason = req.reason }
      local root = ensure_root()
      root.stats.commands = (root.stats.commands or 0) + 1; metric("path_engine_commands",1)
      return true
    end
  end
  return false
end

function M.service(event, budget)
  local root=ensure_root()
  local processed,acted=0,0
  local max_count=math.max(0,math.floor(tonumber(budget) or 24))
  local seen={}
  while processed<max_count do
    local key=active_visit(root,"service_cursor_1510",seen)
    if not key then break end
    processed=processed+1
    local pair=pair_by_request_key(key)
    local req=root.requests[key] or (pair and pair.movement_request_0418)
    if not (pair and valid(pair.priest) and valid(pair.station) and not is_space_pair(pair)) then
      if pair and valid(pair.priest) and not is_space_pair(pair) then direct_stop(pair.priest) end
      root.requests[key]=nil
      clear_active_request(root,key)
      root.stats.invalid_request_pruned=(root.stats.invalid_request_pruned or 0)+1
    elseif req and req.expires_tick and req.expires_tick<now() then
      -- Never leave an engine go-to running after its authority expired.
      if direct_stop(pair.priest) then
        root.requests[key]=nil
        clear_active_request(root,key)
        pair.movement_request_0418=nil
        root.stats.expired_request_pruned=(root.stats.expired_request_pruned or 0)+1
      else
        root.stats.native_stop_refused_1510=(root.stats.native_stop_refused_1510 or 0)+1
      end
    elseif req then
      if apply_request(pair,req) then acted=acted+1 end
    else
      if direct_stop(pair.priest) then clear_active_request(root,key)
      else root.stats.native_stop_refused_1510=(root.stats.native_stop_refused_1510 or 0)+1 end
      root.stats.empty_request_pruned=(root.stats.empty_request_pruned or 0)+1
    end
  end
  local exhausted=processed>=max_count and next(root.active_request_ids)~=nil
    and not seen[root.service_cursor_1510]
  if exhausted then
    root.stats.service_budget_exhausted=(root.stats.service_budget_exhausted or 0)+1
    metric("movement_service_budget_exhausted",1)
  end
  root.stats.service_active_processed=(root.stats.service_active_processed or 0)+processed
  metric("movement_active_requests_processed",processed)
  return {processed=processed,acted=acted,exhausted=exhausted,
    detail=processed==0 and "empty" or "active-requests"}
end

local function on_native_train(priest)
  if priest.type~="character" then return false end
  local ok,vehicle=pcall(function()return priest.vehicle end)
  return ok and vehicle and vehicle.valid==true
end

function M.sample(event,budget)
  local root=ensure_root()
  local processed,acted=0,0
  local max_count=math.max(0,math.floor(tonumber(budget) or 32))
  local seen={}
  while processed<max_count do
    local active_key=active_visit(root,"sample_cursor_1510",seen)
    if not active_key then break end
    processed=processed+1
    local pair=pair_by_request_key(active_key)
    if pair and valid(pair.priest) and valid(pair.station) and not is_space_pair(pair) then
      local priest=pair.priest
      local key=pair_key(pair)
      local pos=priest.position
      local prev=key and root.samples[key]
      local aboard=on_native_train(priest)
      if not aboard and prev and not prev.aboard_1510
          and prev.surface==priest.surface.index and prev.priest_unit==priest.unit_number then
        local d2=dist_sq(prev,pos) or 0
        local dt=math.max(1,now()-(prev.tick or now()))
        local allowed_step=math.max(.16,(tonumber(M.max_tiles_per_second) or 2.2)*dt/60)
        local allowed_sq=math.max(tonumber(M.snap_distance_sq) or .04,allowed_step*allowed_step)
        if dt<=90 and d2>math.max(36,allowed_sq) then
          local req=root.requests[active_key] or pair.movement_request_0418
          if IntentTrace1512.watching(pair) then IntentTrace1512.note(pair,"governor-before-stop",
            {from={x=prev.x,y=prev.y},to={x=pos.x,y=pos.y},dt=dt,distance=math.sqrt(d2)}) end
          local stopped=direct_stop(priest)
          root.stats.snaps=(root.stats.snaps or 0)+1
          root.stats.speed_violations=(root.stats.speed_violations or 0)+1
          if stopped then
            root.stats.high_speed_suppressed=(root.stats.high_speed_suppressed or 0)+1
            acted=acted+1
          else
            root.stats.native_stop_refused_1510=(root.stats.native_stop_refused_1510 or 0)+1
          end
          local rec={tick=now(),station=pair.station.unit_number,priest=priest.unit_number,
            from={x=prev.x,y=prev.y},to={x=pos.x,y=pos.y},dist=math.sqrt(d2),dt=dt,
            allowed=math.sqrt(math.max(36,allowed_sq)),mode=tostring(pair.mode),
            reason=req and req.reason or pair.movement_controller_reason_0418,
            owner=req and req.owner,native_stop=stopped==true}
          root.last_snap=rec
          pair.last_ground_snap_0418=rec
          root.stats.maximum_sampled_jump_1510=math.max(root.stats.maximum_sampled_jump_1510 or 0,rec.dist)
          pair.movement_stabilize_until_0418=now()+M.stabilize_ticks
          -- Preserve the valid lease, actual cargo and original identity.
          -- A stop invalidates the engine command, not the work owner's goal.
          -- After the bounded stabilization interval, issue a fresh command.
          if req then
            req.last_command_tick=0
            req.last_progress_position={x=pos.x,y=pos.y}
            req.last_progress_tick=now()
            req.recovery_route_origin={x=pos.x,y=pos.y}
            req.recovery_last_position={x=pos.x,y=pos.y}
            req.recovery_last_motion_tick=now()
            req.recovery_wrong_direction_since=nil
            req.recovery_wrong_position_since=nil
            req.recovery_last_attempt_tick=now()
          end
          pair.movement_controller_state_0418="speed-governed"
          pair.movement_controller_clamp_0418="ground-speed-governor"
          -- Use the existing leash/custody authority, including its verified
          -- rail and courier exceptions, immediately after an actual jump.
          -- Do not wait 89 ticks to discover a lost ordinary worker.
          if (dist_sq(pos,pair.station.position) or 0)>M.hard_leash(pair)^2 then
            M.enforce_pair(pair,"native-displacement-1510")
          end
          -- Count every violation, but stop flooding the log on every pulse.
          pair.speed_snap_log_count_1510=(pair.speed_snap_log_count_1510 or 0)+1
          if log and now()>=(pair.next_speed_snap_log_tick_1510 or 0) then
            log("[Tech-Priests 1510] ground-displacement station="..tostring(rec.station)
              .." priest="..tostring(rec.priest).." from="..rec.from.x..","..rec.from.y
              .." to="..rec.to.x..","..rec.to.y.." dist="..rec.dist.." dt="..dt
              .." stop="..tostring(rec.native_stop).." owner="..tostring(rec.owner)
              .." reason="..tostring(rec.reason).." violations="..pair.speed_snap_log_count_1510)
            pair.next_speed_snap_log_tick_1510=now()+M.snap_log_interval_1510
            pair.speed_snap_log_count_1510=0
          end
        end
      end
      if key then root.samples[key]={x=pos.x,y=pos.y,tick=now(),
        surface=priest.surface.index,priest_unit=priest.unit_number,aboard_1510=aboard or nil} end
    else
      clear_active_request(root,active_key)
    end
  end
  local exhausted=processed>=max_count and next(root.active_request_ids)~=nil
    and not seen[root.sample_cursor_1510]
  if exhausted then
    root.stats.sample_budget_exhausted=(root.stats.sample_budget_exhausted or 0)+1
    metric("movement_sample_budget_exhausted",1)
  end
  root.stats.sample_active_processed=(root.stats.sample_active_processed or 0)+processed
  metric("movement_active_samples_processed",processed)
  return {processed=processed,acted=acted,exhausted=exhausted,
    detail=processed==0 and "empty" or "active-samples"}
end

local function destination_from_entity_or_position(target)
  if not target then return nil end
  if target.valid and target.position then return target.position end
  if target.position then return target.position end
  if target.x and target.y then return target end
  return nil
end


local function route_command_impl(priest, command, owner, opts)
  opts = opts or {}
  local root = ensure_root()
  root.stats.route_command_attempts = (root.stats.route_command_attempts or 0) + 1
  metric("movement_route_command_attempts", 1)
  if not (priest and priest.valid and command and defines and defines.command) then
    root.stats.route_command_invalid = (root.stats.route_command_invalid or 0) + 1
    return false
  end
  local pair = opts.pair or pair_for_priest(priest)
  if pair then
    if command.type == defines.command.go_to_location and command.destination then
      root.stats.route_command_go_to = (root.stats.route_command_go_to or 0) + 1
      if not is_space_pair(pair) then root.stats.route_command_ground = (root.stats.route_command_ground or 0) + 1 end
      return M.request(pair, command.destination, owner or command.reason or "legacy-routed-command", {
        radius = command.radius,
        distraction = command.distraction,
        owner = owner or opts.owner or "legacy-command-route-0429",
        priority = opts.priority or 50,
        ttl = opts.ttl or M.default_request_ttl
      })
    end
    if command.type == defines.command.attack and command.target and not is_space_pair(pair) then
      root.stats.route_command_ground = (root.stats.route_command_ground or 0) + 1
      root.stats.route_command_attack = (root.stats.route_command_attack or 0) + 1
      return M.combat_intent(pair, command.target, owner or "legacy-routed-attack-0429", {
        distraction = command.distraction,
        owner = owner or opts.owner or "legacy-attack-route-0429",
        priority = opts.priority or 85,
        ttl = opts.ttl or 60 * 4,
        fire_range = opts.fire_range,
        radius = opts.radius
      })
    end
    if command.type == defines.command.stop then
      root.stats.route_command_stop = (root.stats.route_command_stop or 0) + 1
      return M.stop(pair, owner or "legacy-routed-stop-0429")
    end
  end

  root.stats.route_command_direct_fallback = (root.stats.route_command_direct_fallback or 0) + 1
  metric("movement_route_command_direct_fallback", 1)

  -- Space-platform handling and non-ground exceptions intentionally fall through
  -- to the engine command path.  The controller governs ground priests; hover,
  -- platform-tether, and proxy exceptions are documented by the 0.1.429 audit.
  local ok_any = false
  pcall(function()
    local commandable = priest.commandable
    if commandable and commandable.valid then commandable.set_command(command); ok_any = true end
  end)
  if not ok_any then pcall(function() if priest.set_command then priest.set_command(command); ok_any = true end end) end
  return ok_any
end

function M.route_command(priest,command,owner,opts)
  if not IntentTrace1512.watching_priest(priest) then return route_command_impl(priest,command,owner,opts) end
  local before=IntentTrace1512.native_snapshot(priest)
  local accepted,detail=route_command_impl(priest,command,owner,opts)
  IntentTrace1512.native_order(priest,"routed-command",command,accepted,IntentTrace1512.site(3),before,owner)
  return accepted,detail
end

function M.patch_globals()
  _G.TECH_PRIESTS_MOVEMENT_CONTROLLER_0418 = M
  _G.tech_priests_request_movement_0418 = function(pair, destination, reason, opts)
    return M.request(pair, destination, reason, opts)
  end
  _G.tech_priests_stop_movement_0418 = function(pair, reason)
    return M.stop(pair, reason)
  end
  _G.tech_priests_release_owned_movement_1514=function(pair,owner,reason)
    local req=pair and pair.movement_request_0418
    if req and req.owner==owner then return M.stop(pair,reason) end
    return false
  end
  _G.tech_priests_movement_status_0418 = function(pair, owner)
    return M.request_status(pair, owner)
  end
  _G.tech_priests_route_ground_command_0429 = function(priest, command, owner, opts)
    return M.route_command(priest, command, owner, opts)
  end
  _G.TECH_PRIESTS_COMBAT_MOVEMENT_LEFTOVER_PASS_0429 = true

  if _G.issue_priest_command and not _G.TECH_PRIESTS_0418_PREVIOUS_ISSUE_PRIEST_COMMAND then
    _G.TECH_PRIESTS_0418_PREVIOUS_ISSUE_PRIEST_COMMAND = _G.issue_priest_command
    _G.issue_priest_command = function(priest, command)
      local pair = pair_for_priest(priest)
      if command and defines and command.type == defines.command.attack and not valid_hostile_target(priest or pair, command.target) then
        local root = ensure_root()
        root.stats.friendly_attack_commands_blocked = (root.stats.friendly_attack_commands_blocked or 0) + 1
        if pair and not is_space_pair(pair) then
          M.route_command(priest, { type = defines.command.stop }, "friendly-fire-blocked-attack-0418", { pair = pair, owner = "combat-safety", priority = 100, ttl = 60 })
        end
        if CombatSafety and type(CombatSafety.clear_invalid_combat_state) == "function" and pair then
          pcall(CombatSafety.clear_invalid_combat_state, pair, "movement-controller-attack-rejected")
        end
        return false
      end
      if command and defines and (command.type == defines.command.go_to_location or command.type == defines.command.attack or command.type == defines.command.stop) then
        if pair and (command.type ~= defines.command.attack or not is_space_pair(pair)) then
          return M.route_command(priest, command, "legacy-issue-priest-command", {
            pair = pair,
            radius = command.radius,
            distraction = command.distraction,
            owner = "legacy-command",
            ttl = 60 * 10,
            priority = command.type == defines.command.attack and 85 or 45
          })
        end
      end
      return _G.TECH_PRIESTS_0418_PREVIOUS_ISSUE_PRIEST_COMMAND(priest, command)
    end
  end

  if _G.move_priest_to and not _G.TECH_PRIESTS_0418_PREVIOUS_MOVE_PRIEST_TO then
    _G.TECH_PRIESTS_0418_PREVIOUS_MOVE_PRIEST_TO = _G.move_priest_to
    _G.move_priest_to = function(priest, target)
      local pair = pair_for_priest(priest)
      local destination = nil
      if _G.find_priest_service_position then
        local ok, result = pcall(_G.find_priest_service_position, priest, target)
        if ok then destination = result end
      end
      destination = destination or destination_from_entity_or_position(target)
      if pair and destination then
        return M.request(pair, destination, "move-priest-to", { radius = 0.75, owner = "move_priest_to", priority = 50 })
      end
      return _G.TECH_PRIESTS_0418_PREVIOUS_MOVE_PRIEST_TO(priest, target)
    end
  end

  if _G.return_to_station and not _G.TECH_PRIESTS_0418_PREVIOUS_RETURN_TO_STATION then
    _G.TECH_PRIESTS_0418_PREVIOUS_RETURN_TO_STATION = _G.return_to_station
    _G.return_to_station = function(subject, maybe_station)
      local pair, priest, station = nil, nil, nil
      if type(subject) == "table" and subject.priest and subject.station then
        pair = subject; priest = subject.priest; station = subject.station
      else
        priest = subject
        pair = pair_for_priest(priest)
        station = maybe_station or (pair and pair.station) or nil
      end
      if pair and valid(priest) and valid(station) then
        return M.request(pair, station.position, "return-to-station", { radius = 2.0, owner = "return_to_station", priority = 40 })
      end
      return _G.TECH_PRIESTS_0418_PREVIOUS_RETURN_TO_STATION(subject, maybe_station)
    end
  end

  -- 0.1.419: combat functions may still issue attack commands.  Rather than
  -- letting character AI path independently, make the proxy turret the weapon
  -- and the movement controller the only positioning owner.  These wrappers are
  -- intentionally late, after legacy combat functions have been declared.
  local function combat_opts_after_proxy(pair, priority)
    local opts = { priority = priority or 88 }
    local last = pair and pair.last_combat_fallback_0312 or nil
    if last and last.tick == now() and pair and type(pair.mode) == "string" and string.find(pair.mode, "laser%-fallback", 1, false) then
      local point_blank = tonumber(_G.TECH_PRIESTS_POINT_BLANK_LASER_RANGE) or tonumber(last.point_blank) or 1.5
      opts.fire_range = point_blank
      opts.radius = math.max(0.55, point_blank * 0.65)
      opts.owner = "fallback-combat-laser-0423"
    end
    return opts
  end

  if _G.tech_priests_0292_prime_proxy_attack and not _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0292 then
    _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0292 = _G.tech_priests_0292_prime_proxy_attack
    _G.tech_priests_0292_prime_proxy_attack = function(pair, target, reason)
      if not valid_hostile_target(pair and (pair.priest or pair.station or pair), target) then
        ensure_root().stats.invalid_proxy_prime_blocked = (ensure_root().stats.invalid_proxy_prime_blocked or 0) + 1
        if CombatSafety and type(CombatSafety.clear_invalid_combat_state) == "function" then pcall(CombatSafety.clear_invalid_combat_state, pair, "0292-prime-rejected-0419") end
        return false
      end
      local result = _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0292(pair, target, reason)
      if pair and target and target.valid and pair.priest and pair.priest.valid and not is_space_pair(pair) then
        M.combat_intent(pair, target, reason or "prime-proxy-0292", combat_opts_after_proxy(pair, 88))
      end
      return result
    end
  end
  if _G.tech_priests_0293_prime_proxy_attack and not _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0293 then
    _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0293 = _G.tech_priests_0293_prime_proxy_attack
    _G.tech_priests_0293_prime_proxy_attack = function(pair, target, reason)
      if not valid_hostile_target(pair and (pair.priest or pair.station or pair), target) then
        ensure_root().stats.invalid_proxy_prime_blocked = (ensure_root().stats.invalid_proxy_prime_blocked or 0) + 1
        if CombatSafety and type(CombatSafety.clear_invalid_combat_state) == "function" then pcall(CombatSafety.clear_invalid_combat_state, pair, "0293-prime-rejected-0419") end
        return false
      end
      if not proxy_prime_allowed(pair, target) then return true end
      local result = _G.TECH_PRIESTS_0419_PREVIOUS_PRIME_PROXY_0293(pair, target, reason)
      if pair and target and target.valid and pair.priest and pair.priest.valid and not is_space_pair(pair) then
        M.combat_intent(pair, target, reason or "prime-proxy-0293", combat_opts_after_proxy(pair, 88))
      end
      return result
    end
  end
end

function M.commands()
  if not (commands and commands.add_command) then return end
  pcall(function() commands.remove_command("tp-movement-0418") end)
  pcall(function() commands.remove_command("tp-movement-0419") end)
  pcall(function() commands.remove_command("tp-movement-0429") end)
  pcall(function() commands.remove_command("tp-movement-trace") end)
  commands.add_command("tp-movement-trace",
    "Bounded original-priest intent diagnostics: start [ticks] (selected), all [ticks], status, stop, dump.",function(event)
    local player=event and event.player_index and game.get_player(event.player_index)
    if player and not player.admin then player.print("Administrator required for trace.");return end
    local action,ticks=tostring(event.parameter or "status"):match("^(%S+)%s*(%d*)")
    local ok,result
    if action=="start" or action=="all" then
      local rows={}
      if action=="start" then local p=selected_pair(player);if p and not is_space_pair(p) then rows[1]=p end
      else
        for _,p in pairs(pairs_by_station())do
          if valid(p.station) and valid(p.priest) and not is_space_pair(p) then
            rows[#rows+1]=p
            if #rows>=IntentTrace1512.max_workers then break end
          end
        end
      end
      ok,result=IntentTrace1512.start(rows,tonumber(ticks))
    elseif action=="stop" then IntentTrace1512.stop();ok,result=true,"recording stopped"
    elseif action=="dump" then ok,result=IntentTrace1512.begin_export()
    else ok,result=true,helpers.table_to_json(IntentTrace1512.summary()) end
    local msg="[tp-movement-trace] "..tostring(ok).." "..tostring(result)
    if player then player.print(msg) elseif game and game.print then game.print(msg) end
  end)
  commands.add_command("tp-movement-0429", "Tech Priests 0.1.429 unified movement controller diagnostic for selected station/priest.", function(event)
    local player = event and event.player_index and game.get_player(event.player_index) or nil
    if not (player and player.valid) then return end
    local pair = selected_pair(player)
    local root = ensure_root()
    if not pair then
      player.print("[tp-movement-0429] Select a Cogitator Station or Tech-Priest.")
      player.print("  stats requests=" .. tostring(root.stats.requests or 0) .. " collapsed=" .. tostring(root.stats.request_collapsed or 0) .. " commands=" .. tostring(root.stats.commands or 0) .. " snaps=" .. tostring(root.stats.snaps or 0))
      return
    end
    local req = pair.movement_request_0418
    player.print("[tp-movement-0429] mode=" .. tostring(pair.mode) .. " state=" .. tostring(pair.movement_controller_state_0418 or "nil") .. " clamp=" .. tostring(clamp_reason(pair) or pair.movement_controller_clamp_0418 or "none") .. " station=" .. tostring(pair.station and pair.station.unit_number) .. " priest=" .. tostring(pair.priest and pair.priest.valid and pair.priest.unit_number))
    if pair.priest and pair.priest.valid then player.print("  priest_pos=" .. string.format("%.2f,%.2f", pair.priest.position.x, pair.priest.position.y)) end
    if req then
      player.print("  request owner=" .. tostring(req.owner) .. " reason=" .. tostring(req.reason) .. " target=" .. string.format("%.2f,%.2f", req.x, req.y) .. " radius=" .. tostring(req.radius) .. " last_cmd=" .. tostring(req.last_command_tick or "nil") .. " d2=" .. tostring(req.last_distance_sq or "nil"))
    else
      player.print("  request=nil")
    end
    local mstatus = M.request_status(pair)
    if mstatus then
      player.print("  status=" .. tostring(mstatus.status or "nil") .. " owner=" .. tostring(mstatus.owner or "nil") .. " match=" .. tostring(mstatus.owner_match) .. " expires=" .. tostring(mstatus.expires_tick or "nil") .. " d2=" .. tostring(mstatus.distance_sq or "nil") .. " clamp=" .. tostring(mstatus.clamp or "none"))
    end
    local snap = pair.last_ground_snap_0418 or root.last_snap
    if snap then player.print("  last_snap tick=" .. tostring(snap.tick) .. " dist=" .. tostring(snap.dist) .. " dt=" .. tostring(snap.dt) .. " allowed=" .. tostring(snap.allowed or "?") .. " reason=" .. tostring(snap.reason)) end
    player.print("  stats requests=" .. tostring(root.stats.requests or 0) .. " collapsed=" .. tostring(root.stats.request_collapsed or 0) .. " held=" .. tostring(root.stats.retargets_held or 0) .. " commands=" .. tostring(root.stats.commands or 0) .. " stops=" .. tostring(root.stats.stops or 0) .. " snaps=" .. tostring(root.stats.snaps or 0) .. " governed=" .. tostring(root.stats.high_speed_suppressed or 0))
  end)
end

function M.report_lines()
  local root = ensure_root()
  return {
    "[tp-runtime-report] movement-controller-0611 active_requests=" .. tostring(count_table(root.active_request_ids)) ..
      " stored_requests=" .. tostring(count_table(root.requests)) ..
      " requests=" .. tostring((root.stats or {}).requests or 0) ..
      " collapsed=" .. tostring((root.stats or {}).request_collapsed or 0) ..
      " retargets_held=" .. tostring((root.stats or {}).retargets_held or 0) ..
      " lower_priority_denied=" .. tostring((root.stats or {}).lower_priority_retargets_denied or 0) ..
      " stalled_repaths=" .. tostring((root.stats or {}).stalled_repaths or 0) ..
      " ground_waypoints_advanced=" .. tostring((root.stats or {}).ground_waypoints_advanced or 0) ..
      " overleash_preserved=" .. tostring((root.stats or {}).overleash_returns_preserved_0566 or 0) ..
      " lease_retargets_held=" .. tostring((root.stats or {}).lease_retargets_held or 0) ..
      " cadence_integrated=true" ..
      " engine_commands=" .. tostring((root.stats or {}).commands or 0) ..
      " route_attempts=" .. tostring((root.stats or {}).route_command_attempts or 0) ..
      " route_ground=" .. tostring((root.stats or {}).route_command_ground or 0) ..
      " route_direct_fallback=" .. tostring((root.stats or {}).route_command_direct_fallback or 0) ..
      " active_processed=" .. tostring((root.stats or {}).service_active_processed or 0) ..
      " invalid_pruned=" .. tostring((root.stats or {}).invalid_request_pruned or 0) ..
      " expired_pruned=" .. tostring((root.stats or {}).expired_request_pruned or 0) ..
      " enforcement_acted=" .. tostring((root.stats or {}).enforcement_acted_0566 or 0) ..
      " enforcement_rejected=" .. tostring((root.stats or {}).destinations_rejected_0566 or 0) ..
      " corridor_planner_integrated=true" ..
      " request_budget_integrated=true" ..
      " ground_route_chunking_integrated=true" ..
      " retired_route_state_cleared=" .. tostring((root.stats or {}).retired_state_cleared_0632_0633 or 0) ..
      " budget_deferred=" .. tostring((root.stats or {}).movement_budget_deferred_0577 or 0) ..
      " budget_exhausted=" .. tostring(((root.stats or {}).service_budget_exhausted or 0) + ((root.stats or {}).sample_budget_exhausted or 0))
  }
end

function M.cleanup_retired_pair_state()
  local root = ensure_root()
  local cleared = 0
  for _, pair in pairs(pairs_by_station()) do
    if type(pair) == "table" then
      if pair.ground_route_lease_0633 ~= nil then pair.ground_route_lease_0633 = nil; cleared = cleared + 1 end
      if pair.ground_route_status_0633 ~= nil then pair.ground_route_status_0633 = nil; cleared = cleared + 1 end
      if pair.movement_rejected_0566 ~= nil then pair.movement_rejected_0566 = nil; cleared = cleared + 1 end
      local state = pair.dispatcher_direct_0513
      if type(state) == "table" and state.phase == "paused-by-movement-enforcement" then
        state.phase = "none"
        state.detail = "retired-0632-recall-state-cleared"
        state.tick = now()
        cleared = cleared + 1
      end
    end
  end
  root.stats.retired_state_cleared_0632_0633 = (root.stats.retired_state_cleared_0632_0633 or 0) + cleared
  return cleared
end

function M.install()
  ensure_root()
  M.cleanup_retired_pair_state()
  M.patch_globals()
  M.commands()
  local broker = rawget(_G, "TechPriestsRuntimeTickBroker0600")
  if not broker then pcall(function() broker = require("scripts.core.runtime_tick_broker") end) end
  if not (broker and type(broker.register_service) == "function") then return false end
  local crossing_ok,crossing_enabled=pcall(TraversableCrossings1507.install)
  if not (crossing_ok and crossing_enabled) and log then
    log("[Tech-Priests] crossing learning unavailable; native movement remains installed")
  end
  local service = broker.register_service({ name = "movement_controller_service_0611", category = "movement", priority = 42, interval = M.service_ticks, budget = 24, fn = function(event, budget) return M.service(event, budget) end, note = "service only active movement requests; cadence and long-action leases integrated" })
  local sample = broker.register_service({ name = "movement_controller_sample_0611", category = "movement", priority = 80, interval = M.snap_sample_ticks, budget = 32, fn = function(event, budget) return M.sample(event, budget) end, note = "sample only active movement requests" })
  local enforcement = broker.register_service({ name = "movement_controller_enforcement_0566", category = "movement", priority = 70, interval = M.enforcement_service_ticks, budget = M.enforcement_budget, fn = function(event, budget) return M.enforcement_service(event, budget) end, note = "canonical ground envelope, stale-request, and overleash enforcement" })
  if not (service and sample and enforcement) then return false end
  -- Diagnostic observation only. Off by default; no roster walk when inactive.
  local registry=rawget(_G,"TechPriestsRuntimeEventRegistry")
  if not registry then pcall(function()registry=require("scripts.core.runtime_event_registry")end)end
  if registry and defines and defines.events and defines.events.on_tick then
    local registered=registry.on_event(defines.events.on_tick,IntentTrace1512.tick,nil,
      {owner="movement_controller",route="opt-in-intent-trace-1512",category="diagnostic",priority=3000})
    if defines.events.on_ai_command_completed then
      registry.on_event(defines.events.on_ai_command_completed,IntentTrace1512.completed,nil,
        {owner="movement_controller",route="opt-in-native-command-completion-1513",category="diagnostic",priority=3000})
    end
    if not registered and log then log("[Tech-Priests] movement intent trace registration refused")end
  end
  if log then log("[Tech-Priests recovery] canonical movement controller installed; ground envelope enforcement integrated and void backend delegated") end
  return true
end

return M
