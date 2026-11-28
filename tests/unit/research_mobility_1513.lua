package.path="tech-priests_src/?.lua;tech-priests_src/?/init.lua;"..package.path
local M=require("scripts.core.research_mobility_1513")
local force={index=1};local exo={exoskeleton=true};local none={exoskeleton=false}
local function row(i,base,type_,name)
 return {priest={valid=true,type=type_ or "unit",name=name or "junior-tech-priest-belt-immune",unit_number=i,force=force,prototype={speed=base},speed=base}}
end
local p=row(1,.18);p.priest.speed=24
assert(M.apply(p,exo));assert(math.abs(p.priest.speed-.243)<.000001)
for _=1,10000 do assert(not M.apply(p,exo))end
assert(p.priest.speed==.18*1.35)
assert(M.apply(p,none) and p.priest.speed==.18)
assert(not M.apply(row(2,.001,"unit","void-tech-priest"),exo))
assert(not M.apply(row(3,.15,"character","planetary-magos-tech-priest-rail-character"),exo))
local root,roster={},{};for i=1,100 do roster[i]=row(i,.18);roster[i].priest.speed=3 end
local reads=0
for _=1,2 do assert(M.service(root,roster,function()reads=reads+1;return exo end,64)<=64)end
for _,x in pairs(roster)do assert(math.abs(x.priest.speed-.243)<.000001)end
assert(reads==2)
local total=root.research_mobility_applied_1513
for _=1,1000 do M.service(root,roster,function()return exo end,64)end
assert(root.research_mobility_applied_1513==total and total==100)
print("[research_mobility_1513] PASS saved speed normalization, fixed research bonus, 10000 repeats, revocation, original character/Void untouched, fair 100-worker service")
