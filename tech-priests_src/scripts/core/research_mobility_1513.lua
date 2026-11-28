-- Researched mobility uses the prototype baseline, never current speed.
local M={max_pairs=64}
local function valid(e)return e and e.valid end
function M.apply(pair,profile)
 if not(pair and valid(pair.priest) and type(profile)=="table")then return false,"invalid"end
 local p=pair.priest
 if p.type~="unit" or p.name=="void-tech-priest" or p.name=="void-tech-priest-belt-immune"then return false,"not-ground-unit"end
 local base=p.prototype and p.prototype.speed
 if type(base)~="number" or base<=0 then return false,"missing-prototype-speed"end
 local multiplier=profile.exoskeleton and 1.35 or 1
 local wanted=base*multiplier
 local stamp=pair.research_mobility_1513
 local force=p.force and p.force.index
 if stamp and stamp.unit==p.unit_number and stamp.force==force and stamp.base==base and stamp.multiplier==multiplier then return false,"unchanged"end
 local current=p.speed
 if type(current)~="number" then return false,"native-speed-unavailable"end
 if math.abs(current-wanted)>0.000001 then p.speed=wanted end
 pair.research_mobility_1513={unit=p.unit_number,force=force,base=base,multiplier=multiplier}
 return true,"absolute-profile"
end
function M.service(root,roster,profile_reader,budget)
 if not(roster and root and type(profile_reader)=="function")then return 0,0 end
 local limit=math.max(0,math.min(M.max_pairs,math.floor(tonumber(budget)or M.max_pairs)))
 local processed,applied,profiles,first=0,0,{},nil
 while processed<limit do
  local cursor=root.research_mobility_cursor_1513
  if cursor~=nil and roster[cursor]==nil then cursor=nil end
  local key,pair=next(roster,cursor)
  if key==nil then key,pair=next(roster)end
  if key==nil or key==first then break end
  first=first or key;root.research_mobility_cursor_1513=key;processed=processed+1
  if pair and valid(pair.priest)then
   local force=pair.priest.force
   local identity=force and(force.index or force.name)
   local profile=identity and profiles[identity]
   if not profile then profile=profile_reader(force);if identity then profiles[identity]=profile end end
   pair.research_bonuses_0313=profile
   local ok,changed=pcall(M.apply,pair,profile)
   if ok and changed then applied=applied+1 elseif not ok then
    root.research_mobility_errors_1513=(root.research_mobility_errors_1513 or 0)+1
    if log and root.research_mobility_errors_1513<=3 then log("[TP-MOBILITY-1513] "..tostring(changed))end
   end
  end
 end
 root.research_mobility_visits_1513=(root.research_mobility_visits_1513 or 0)+processed
 root.research_mobility_applied_1513=(root.research_mobility_applied_1513 or 0)+applied
 return processed,applied
end
return M
