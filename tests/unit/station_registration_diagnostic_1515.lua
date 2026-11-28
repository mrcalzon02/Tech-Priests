-- Execute the actual registration wrapper fragment, not an imitation.
local path="tech-priests_src/scripts/generated/control_legacy_part_013.lua"
local f=assert(io.open(path));local text=f:read("*a");f:close()
local first=assert(text:find("function tech_priests_0247_report_station_registration",1,true))
local last=assert(text:find("-- 0.1.674-dev / 0793:",first,true))
local scans,creates=0,0
storage={tech_priests={pairs_by_station={}}}
function ensure_storage()end
function get_station_config()return {tier="junior"}end
function get_priest_name_for_force()return "junior-tech-priest"end
function tech_priests_0247_diag()end
function tech_priests_0247_count_nearby_machine_categories()scans=scans+1;return {entities=0,damaged=0,assemblers=0,furnaces=0,miners=0,turrets=0,belts=0}end
function create_pair(e)creates=creates+1;storage.tech_priests.pairs_by_station[e.unit_number]={station=e};return true end
assert(load(text:sub(first,last-1)))()
local e={valid=true,name="junior-cogitator-station",unit_number=7}
assert(create_pair(e) and creates==1 and scans==0,"placement ran neighborhood diagnostics")
tech_priests_0247_report_station_registration(e,"explicit",true)
assert(scans==1)
print("[station_registration_diagnostic_1515] PASS real registration wrapper performs zero implicit neighborhood scans")
