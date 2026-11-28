-- 1514: physical contact for an existing logical entity-center intent.
-- No task selection, custody mutation, world scan, teleport, or extra owner.
local M={probe_budget=16,visit_budget=4,retry_ticks=120,native_radius=.15}
local OFFSETS={{1,0},{0,1},{-1,0},{0,-1},{.70710678,.70710678},{-.70710678,.70710678},{-.70710678,-.70710678},{.70710678,-.70710678}}
local function valid(e)return e and e.valid end
local function now()return game and game.tick or 0 end
local function d2(a,b)local x,y=a.x-b.x,a.y-b.y;return x*x+y*y end
local STATIONARY={container=true,["logistic-container"]=true,["assembling-machine"]=true,furnace=true,lab=true,["mining-drill"]=true,["ammo-turret"]=true,["electric-turret"]=true,["fluid-turret"]=true,["rocket-silo"]=true,roboport=true,["artillery-turret"]=true}
function M.target_allowed(e)
 return valid(e) and STATIONARY[e.type]==true and e.surface and type(e.surface.can_place_entity)=="function"
end
local HOME_OWNERS={["movement-controller-enforcement-0566"]=true,["return_to_station"]=true,
 ["direct-acquisition-0513"]=true,["logistics-fetch-0527"]=true,["item-family-logistics-0702"]=true}
function M.resolve(pair,req)
 if not(pair and valid(pair.priest) and pair.priest.type=="unit" and req) then return nil end
 local target=req.contact_target_1514
 local reach=req.contact_reach_1514
 if target then
  if not M.target_allowed(target) or target.surface~=pair.priest.surface then return nil,nil,"contact-target-invalid" end
  local logical=req.ground_route_final_destination or req
  if d2(logical,target.position)>.04 then return nil,nil,"contact-target-moved" end
  if d2(req,target.position)>.04 then return nil end
 elseif HOME_OWNERS[req.owner] and M.target_allowed(pair.station)
    and pair.station.surface==pair.priest.surface and d2(req,pair.station.position)<=.04 then
  target=pair.station
  reach=(req.owner=="logistics-fetch-0527" or req.owner=="item-family-logistics-0702")and 1.6 or 2
 else return nil end
 return target,math.max(.5,tonumber(reach)or 1.6)
end
function M.reject(req)
 local r=req.physical_contact_1514
 if r then r.goal=nil end
end
local function ordered(target,p,reach)
 local base=target.position
 local rows={}
 for ring,rad in ipairs({reach-.20,reach-.38,reach-.56})do
  if rad>.25 then
   for i,d in ipairs(OFFSETS)do
    local q={x=base.x+rad*d[1],y=base.y+rad*d[2]}
    rows[#rows+1]={q=q,score=d2(p.position,q),rank=(ring-1)*8+i}
   end
  end
 end
 table.sort(rows,function(a,b)if a.score==b.score then return a.rank<b.rank end;return a.score<b.score end)
 local out={}
 for i,r in ipairs(rows)do out[i]=r.q end
 return out
end
function M.select(root,pair,req,target,reach)
 local p=pair.priest;local base=target.position;local tick=now()
 local r=req.physical_contact_1514
 if not r or r.unit~=target.unit_number or r.priest~=p.unit_number
   or r.x~=base.x or r.y~=base.y or r.reach~=reach then
  r={unit=target.unit_number,priest=p.unit_number,x=base.x,y=base.y,reach=reach,
   candidates=ordered(target,p,reach),cursor=1}
  req.physical_contact_1514=r
 end
 if r.goal then return r.goal,M.native_radius end
 if (r.retry or 0)>tick then return nil,nil,"contact-backoff"end
 if root.contact_probe_tick_1514~=tick then root.contact_probe_tick_1514=tick;root.contact_probe_count_1514=0 end
 local spent=0
 while spent<M.visit_budget and (root.contact_probe_count_1514 or 0)<M.probe_budget do
  local q=r.candidates[r.cursor]
  if not q then
   r.cursor=1;r.retry=tick+M.retry_ticks
   return nil,nil,"no-clear-contact"
  end
  r.cursor=r.cursor+1;spent=spent+1;root.contact_probe_count_1514=root.contact_probe_count_1514+1
  root.stats.contact_probes_1514=(root.stats.contact_probes_1514 or 0)+1
  local ok,clear=pcall(function()return p.surface.can_place_entity{name=p.name,position=q,force=p.force}end)
  if ok and clear==true then
   r.goal=q
   root.stats.contact_selected_1514=(root.stats.contact_selected_1514 or 0)+1
   return q,M.native_radius
  end
 end
 return nil,nil,"contact-budget-deferred"
end
return M
