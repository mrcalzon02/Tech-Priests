-- 1512: bounded opt-in, read-only movement provenance.
-- No commands, moves, scans, gameplay decisions, or elapsed-time scheduling.
-- Capture original identities even when their active lease disappears.
local M={max_workers=16,history=512,post=128,max_ticks=18000,
  default_ticks=3600,export_rows=24,away_ticks=12,away_tiles=2}
local KEY="movement_intent_trace_1512"
local function now()return game and game.tick or 0 end
local function state()
 return storage and storage.tech_priests and storage.tech_priests[KEY]
end
local function valid(e)return e and e.valid end
local function read(o,k)
 if not o then return nil end
 local ok,v=pcall(function()return o[k]end)
 if ok then return v end
end
local function pos(p)
 if p and type(p.x)=="number" and type(p.y)=="number" then return {x=p.x,y=p.y} end
end
local function scalar(v)
 local t=type(v)
 if t=="number" or t=="boolean" or t=="string" then return v end
end
local function entity_id(e)
 if valid(e) then return read(e,"unit_number") end
end
local function station_of(p)
 return p and valid(p.station) and p.station.unit_number
end
local function request_snapshot(r)
 if type(r)~="table" then return nil end
 return {owner=scalar(r.owner),reason=scalar(r.reason),priority=scalar(r.priority),
  goal=pos(r),final=pos(r.ground_route_final_destination),corridor_final=pos(r.corridor_final_destination),
  issued=scalar(r.issued_tick),updated=scalar(r.updated_tick),expires=scalar(r.expires_tick),
  command_tick=scalar(r.last_command_tick),lease=scalar(r.lease_until),radius=scalar(r.radius),
  physical_goal=pos(r.physical_contact_1514 and r.physical_contact_1514.goal),
  chunked=r.ground_route_chunked==true,crossing=r.crossing_managed_1507==true}
end
local function command_snapshot(c)
 if not c then return nil end
 local target=read(c,"destination_entity") or read(c,"target")
 return {type=scalar(read(c,"type")),goal=pos(read(c,"destination")) or (valid(target) and pos(target.position) or nil),
  radius=scalar(read(c,"radius")),distraction=scalar(read(c,"distraction")),
  target=entity_id(target)}
end
local function native(p,extra)
 if not valid(p) then return {valid=false} end
 local c=read(p,"commandable")
 local n={valid=true,position=pos(p.position),surface=p.surface and p.surface.index,
  speed=scalar(read(p,"speed")),effective_speed=scalar(read(p,"effective_speed")),
  prototype_speed=scalar(read(read(p,"prototype"),"speed")),
  orientation=scalar(read(p,"orientation")),direction=scalar(read(p,"direction")),
  active=scalar(read(p,"active"))}
 if valid(c) then
  n.command=command_snapshot(read(c,"command"))
  n.distraction=command_snapshot(read(c,"distraction_command"))
  n.moving_state=scalar(read(c,"moving_state"))
  local group=read(c,"parent_group")
  if valid(group) then
   n.group={id=scalar(read(group,"unique_id")),position=pos(read(group,"position")),
    command=command_snapshot(read(group,"command")),state=scalar(read(group,"state"))}
  end
 elseif p.type=="character" then
  local walking=read(p,"walking_state")
  if walking then n.walking={walking=scalar(read(walking,"walking")),direction=scalar(read(walking,"direction"))} end
  local vehicle=read(p,"vehicle");n.vehicle=entity_id(vehicle)
 end
 if extra then
  n.stickers={}
  local stickers=read(p,"stickers")
  if stickers then
   for i=1,math.min(#stickers,8) do
    local st=stickers[i]
    if valid(st) then n.stickers[#n.stickers+1]={name=scalar(read(st,"name")),unit=entity_id(st)}end
   end
  end
  n.sticker_count=stickers and #stickers or nil
 end
 return n
end
function M.site(level)
 local f=debug and debug.getinfo
 if type(f)~="function" then return "unavailable" end
 -- Do not use pcall(getinfo,level): the pcall frame shifts the level.
 local ok,v=pcall(function()return f((level or 3)+2,"Sl")end)
 if not ok or not v then return "unavailable" end
 return tostring(v.short_src or v.source or "?")..":"..tostring(v.currentline or "?")
end
local function ring()
 return {rows={},head=1,count=0}
end
local function push(r,row,cap)
 r.rows[r.head]=row;r.head=r.head%cap+1;r.count=math.min(r.count+1,cap)
end
local function append(t,w,kind,data)
 if not(t and w)then return end
 t.sequence=t.sequence+1
 local row=data or {}
 row.seq=t.sequence;row.tick=now();row.kind=kind;row.station=w.station;row.priest=w.id
 push(w.history,row,M.history)
 -- Preserve a bounded immediate aftermath for both first incidents.
 for _,key in ipairs({"away","excess"}) do
  local incident=w.incidents[key]
  if incident and now()<=incident.tick+60 and #incident.after<M.post
      and row.seq>incident.seq then incident.after[#incident.after+1]=row end
 end
 return row
end
local function watched(id)
 local t=state()
 if not(t and t.enabled and now()<=t.until_tick and id)then return nil end
 local w=t.workers[id]
 return w and t or nil,w
end
function M.watching(pair)
 local t=state()
 if not(t and t.enabled and now()<=t.until_tick and pair)then return false end
 return t.workers[entity_id(pair.priest)]~=nil
end
function M.watching_priest(p)
 local t=state()
 if not(t and t.enabled and now()<=t.until_tick)then return false end
 return t.workers[entity_id(p)]~=nil
end
function M.start(pairs_list,ticks)
 local tp=storage.tech_priests
 if not tp then return false,"no-station-state" end
 local previous=state()
 if previous and previous.export then return false,"export-in-progress" end
 local t={enabled=true,start=now(),until_tick=now()+math.max(60,math.min(M.max_ticks,
  math.floor(tonumber(ticks) or M.default_ticks))),workers={},order={},sequence=0}
 for _,pair in ipairs(pairs_list or {})do
  if #t.order>=M.max_workers then break end
  local p=pair and pair.priest
  local id=entity_id(p);local station=station_of(pair)
  if id and station and not t.workers[id] then
   local w={id=id,station=station,priest=p,history=ring(),incidents={},stats={}}
   t.workers[id]=w;t.order[#t.order+1]=id
   append(t,w,"start",{native=native(p,true),intent=request_snapshot(pair.movement_request_0418),
     home=pos(pair.station.position),mode=scalar(pair.mode)})
  end
 end
 if #t.order==0 then return false,"no-original-priests-selected" end
 tp[KEY]=t
 return true,#t.order
end
function M.stop()
 local t=state();if t then t.enabled=false end
end
function M.offer(pair,dest,reason,opts,site)
 local t,w=watched(entity_id(pair and pair.priest));if not w then return nil end
 opts=opts or {}
 local row=append(t,w,"intent-offered",{caller=site,requested=pos(dest),owner=scalar(opts.owner),
  reason=scalar(reason),priority=scalar(opts.priority),ttl=scalar(opts.ttl),radius=scalar(opts.radius),
  bounds_exempt=opts.bounds_exempt==true,force_retarget=opts.force_retarget==true,
  from=pos(pair.priest.position),incumbent=request_snapshot(pair.movement_request_0418),
  mode=scalar(pair.mode),dispatcher=scalar(pair.dispatcher_phase)})
 return row.seq
end
function M.planned(pair,offer,dest,reason,opts,allowed,distance,maximum)
 if not offer then return end
 local t,w=watched(entity_id(pair and pair.priest));if not w then return end
 append(t,w,"intent-planned",{offer=offer,goal=pos(dest),final=pos(opts.ground_route_final_destination),
  corridor_final=pos(opts.corridor_final_destination),owner=scalar(opts.owner),reason=scalar(reason),
  allowed=allowed==true,distance=scalar(distance),maximum=scalar(maximum),chunked=opts.ground_route_chunked==true})
end
function M.result(pair,offer,accepted,detail)
 if not offer then return end
 local t,w=watched(entity_id(pair and pair.priest));if not w then return end
 local req=pair.movement_request_0418
 append(t,w,"intent-result",{offer=offer,accepted=accepted==true,
  detail=type(detail)=="table" and "new-request" or scalar(detail),
  live=request_snapshot(req),mode=scalar(pair.mode),state=scalar(pair.movement_controller_state_0418)})
end
function M.stop_intent(pair,reason,site)
 local t,w=watched(entity_id(pair and pair.priest));if not w then return end
 append(t,w,"stop-intent",{reason=scalar(reason),caller=site,live=request_snapshot(pair.movement_request_0418),
  mode=scalar(pair.mode)})
end
function M.native_order(priest,kind,requested,accepted,site,before,extra)
 local t,w=watched(entity_id(priest));if not w then return end
 append(t,w,kind,{caller=site,requested=command_snapshot(requested),
  accepted=accepted==true,before=before,after=native(priest,false),detail=scalar(extra)})
end
function M.native_snapshot(priest)
 return native(priest,false)
end
function M.completed(event)
 local t,w=watched(event and event.unit_number)
 if not w then return end
 local p=w.priest;local pair=storage.tech_priests.pairs_by_station[w.station]
 if not(valid(p) and pair and pair.priest==p)then return end
 append(t,w,"native-command-completed",{result=scalar(event.result),was_distracted=event.was_distracted==true,
  intent=request_snapshot(pair.movement_request_0418),native=native(p,false)})
end
function M.note(pair,kind,detail)
 local t,w=watched(entity_id(pair and pair.priest));if not w then return end
 append(t,w,kind,{detail=detail,live=request_snapshot(pair.movement_request_0418),native=native(pair.priest,true)})
end
local function same_pos(a,b)
 if not a or not b then return a==b end
 return a.x==b.x and a.y==b.y
end
local function same_command(a,b)
 if not a or not b then return a==b end
 return a.type==b.type and a.target==b.target and same_pos(a.goal,b.goal)
end
local function distance(a,b)
 if not(a and b)then return nil end
 local x,y=a.x-b.x,a.y-b.y;return math.sqrt(x*x+y*y)
end
local function incident(t,w,key,row)
 if w.incidents[key] then return end
 -- Freeze the existing ring by reference; no synchronous history copy.
 w.incidents[key]={kind=key,tick=row.tick,seq=row.seq,pre=w.history,after={},trigger=row}
 w.history=ring()
 if log then
  log("[TP-MOVE-TRACE-1512] first-"..key.." station="..w.station.." priest="..w.id..
   " tick="..row.tick.." step="..tostring(row.step).." away="..tostring(row.distance_change)..
   " owner="..tostring(row.intent and row.intent.owner)..
   " native-speed="..tostring(row.native and row.native.speed)..
   " effective-speed="..tostring(row.native and row.native.effective_speed))
 end
end
local function sample_one(t,w)
 local tp=storage.tech_priests
 local pair=tp.pairs_by_station and tp.pairs_by_station[w.station]
 local p=w.priest
 if not valid(p) or not pair or not valid(pair.station) or pair.priest~=p then
  if not w.lost then append(t,w,"identity-changed",{valid=valid(p)==true,
    current=entity_id(pair and pair.priest)});w.lost=true end
  return
 end
 local n=native(p,false)
 local req=request_snapshot(pair.movement_request_0418)
 local old=w.previous
 local row={native=n,intent=req,home=pos(pair.station.position),mode=scalar(pair.mode),
  dispatcher=scalar(pair.dispatcher_phase),state=scalar(pair.movement_controller_state_0418),
  clamp=scalar(pair.movement_controller_clamp_0418),
  custody=pair.direct_acquisition_custody_0513~=nil or pair.construction_custody_0338~=nil
    or pair.machine_logistics_custody_0528~=nil}
 row.home_distance=distance(n.position,row.home)
 if old and old.native.surface==n.surface then
  row.dt=now()-old.tick
  row.step=distance(old.native.position,n.position)
  -- Only attribute signed progress to an unchanged accepted waypoint.
  -- A native detour may move away legitimately; this is evidence, not a verdict.
  local stable=old.intent and req and old.intent.owner==req.owner
    and old.intent.issued==req.issued and same_pos(old.intent.goal,req.goal)
  row.intent_changed=not stable and (old.intent~=nil or req~=nil)
  row.native_changed=not same_command(old.native.command,n.command)
    or not same_command(old.native.distraction,n.distraction)
  if stable and req.goal then
   local before,after=distance(old.native.position,req.goal),distance(n.position,req.goal)
   row.distance_change=after-before
   local dx,dy=n.position.x-old.native.position.x,n.position.y-old.native.position.y
   row.dot=dx*(req.goal.x-old.native.position.x)+dy*(req.goal.y-old.native.position.y)
   if row.distance_change>.01 then
    w.away_ticks=(w.away_ticks or 0)+math.max(1,row.dt)
    w.away_distance=(w.away_distance or 0)+row.distance_change
    if not w.away_start then w.away_start=old.tick end
   elseif row.distance_change<-.01 then
    w.away_ticks,w.away_distance,w.away_start=0,0,nil
   end
   row.away_ticks=w.away_ticks;row.away_distance=w.away_distance;row.away_start=w.away_start
  else
   w.away_ticks,w.away_distance,w.away_start=0,0,nil
  end
  local prior_goal=old.native.command and old.native.command.goal
  if prior_goal and same_command(old.native.command,n.command) then
   row.native_distance_change=distance(n.position,prior_goal)-distance(old.native.position,prior_goal)
  end
  row.goal_mismatch=req and req.goal and n.command and n.command.goal
    and not same_pos(req.physical_goal or req.goal,n.command.goal) or false
  if old.native.speed~=nil and n.speed~=nil and old.native.speed~=n.speed then
   row.speed_change=n.speed-old.native.speed
   w.stats.speed_changes=(w.stats.speed_changes or 0)+1
   if not w.first_speed_change then w.first_speed_change={tick=now(),from=old.native.speed,to=n.speed,prototype=n.prototype_speed}end
  end
  w.stats.max_runtime_speed=math.max(w.stats.max_runtime_speed or 0,n.speed or 0)
  w.stats.max_effective_speed=math.max(w.stats.max_effective_speed or 0,n.effective_speed or 0)
  row.step_per_tick=row.step/math.max(1,row.dt)
  if row.step_per_tick>1 then w.stats.excess_steps=(w.stats.excess_steps or 0)+1 end
  w.stats.max_step=math.max(w.stats.max_step or 0,row.step_per_tick)
  w.stats.max_home=math.max(w.stats.max_home or 0,row.home_distance or 0)
 end
 append(t,w,"sample",row)
 w.previous={tick=now(),native=n,intent=req}
 if row.step_per_tick and not n.vehicle and not old.native.vehicle then
  if row.step_per_tick>1 and not w.incidents.excess then
   row.native=native(p,true);incident(t,w,"excess",row)
  end
  if (row.away_ticks or 0)>=M.away_ticks and (row.away_distance or 0)>=M.away_tiles
      and not w.incidents.away then
   row.native=native(p,true);incident(t,w,"away",row)
  end
 end
end
function M.tick()
 local t=state();if not t then return end
 if t.export then M.export_step(t);return end
 if not t.enabled then return end
 if now()>t.until_tick then t.enabled=false;return end
 for _,id in ipairs(t.order)do
  local w=t.workers[id]
  if not w.lost then sample_one(t,w)end
 end
end
function M.summary()
 local t=state()
 if not t then return {enabled=false,workers=0} end
 local rows={}
 for _,id in ipairs(t.order)do
  local w=t.workers[id]
  rows[#rows+1]={station=w.station,priest=id,lost=w.lost==true,
   first_away=w.incidents.away and w.incidents.away.tick,
   first_excess=w.incidents.excess and w.incidents.excess.tick,
   max_step=w.stats.max_step,max_home=w.stats.max_home,excess_steps=w.stats.excess_steps or 0,
   max_runtime_speed=w.stats.max_runtime_speed,max_effective_speed=w.stats.max_effective_speed,
   speed_changes=w.stats.speed_changes or 0,first_speed_change=w.first_speed_change}
 end
 return {enabled=t.enabled==true,workers=#t.order,start=t.start,until_tick=t.until_tick,
  sequence=t.sequence,exporting=t.export~=nil,path=t.export_path,rows=rows}
end
local function at(r,i,cap)
 local first=(r.head-r.count-1)%cap+1
 return r.rows[(first+i-2)%cap+1]
end
function M.begin_export()
 local t=state()
 if not t then return false,"no-trace" end
 if t.export then return false,"export-in-progress" end
 if not(helpers and helpers.write_file and helpers.table_to_json)then return false,"native-file-api-unavailable" end
 t.enabled=false
 local path="tech-priests/movement-intent-1512-"..t.start..".jsonl"
 t.export_path=path
 local sections={}
 for _,id in ipairs(t.order)do
  local w=t.workers[id]
  for _,kind in ipairs({"away","excess"})do
   local inc=w.incidents[kind]
   if inc then
    sections[#sections+1]={name="first-"..kind.."-pre",id=id,ring=inc.pre}
    sections[#sections+1]={name="first-"..kind.."-post",id=id,rows=inc.after}
   end
  end
  sections[#sections+1]={name="recent",id=id,ring=w.history}
 end
 helpers.write_file(path,helpers.table_to_json({kind="trace-header",schema="tech-priests.movement-intent.v1",
  summary=M.summary()}).."\n",false)
 t.export={sections=sections,section=1,row=1,written=0}
 return true,path
end
function M.export_step(t)
 local e=t.export
 local lines,processed={},0
 while processed<M.export_rows do
  local s=e.sections[e.section]
  if not s then break end
  local n=s.ring and s.ring.count or #s.rows
  if e.row>n then e.section=e.section+1;e.row=1
  else
   local row=s.ring and at(s.ring,e.row,M.history) or s.rows[e.row]
   lines[#lines+1]=helpers.table_to_json({section=s.name,record=row})
   e.row=e.row+1;e.written=e.written+1;processed=processed+1
  end
 end
 if #lines>0 then helpers.write_file(t.export_path,table.concat(lines,"\n").."\n",true)end
 if not e.sections[e.section] then
  helpers.write_file(t.export_path,helpers.table_to_json({kind="trace-end",rows=e.written}).."\n",true)
  t.export=nil
  if log then log("[TP-MOVE-TRACE-1512] export complete "..t.export_path.." rows="..e.written)end
 end
end
return M
