-- Native UI getters only. No RequestOperation, setters, RNG or CoreFix calls.
include("GSVCore")
local R={}
local TABLES={"Yields","GlobalParameters","GameSpeeds","Difficulties","Eras","StartEras","Continents","TerrainClasses","TerrainClass_Terrains","Terrains","Features","Resources","Resources_XP2","Resource_Consumption",
 "Terrain_YieldChanges","Feature_YieldChanges","Feature_AdjacentYields","Resource_YieldChanges","Resource_Harvests","Feature_Removes",
 "AppealHousingChanges","District_BuildChargeProductions","Building_BuildChargeProductions","Project_ResourceCosts",
 "TechnologyRandomCosts","CivicRandomCosts","RandomEvents","RandomEvent_Yields",
 "Buildings","Buildings_XP2","Building_YieldChanges","Building_YieldChangesBonusWithPower","Building_YieldDistrictCopies","Building_TourismBombs_XP2",
 "Building_CitizenYieldChanges","Building_GreatWorks","GreatWorks","GreatWork_YieldChanges",
 "Building_YieldsPerEra","Building_GreatPersonPoints","BuildingModifiers","BuildingPrereqs","BuildingPrereqsOr",
 "BuildingReplaces","BuildingConditions","MutuallyExclusiveBuildings","Districts","Districts_XP2","DistrictReplaces",
 "District_Adjacencies","District_GreatPersonPoints","District_CitizenYieldChanges","District_CitizenGreatPersonPoints",
 "DistrictModifiers","District_TradeRouteYields","Adjacency_YieldChanges","Improvements","Improvement_YieldChanges","Improvement_BonusYieldChanges",
 "Improvement_Adjacencies","ImprovementModifiers","Improvement_ValidTerrains","Improvement_ValidFeatures",
 "Improvement_ValidResources","Improvement_ValidBuildUnits","Improvement_Tourism","Improvement_YieldChangesBonusWithPower",
 "Projects","Projects_XP2","Project_YieldConversions","Project_GreatPersonPoints","Project_BuildingCosts","ProjectModifiers","ProjectCompletionModifiers",
 "Units","Units_XP2","UnitOperations","Unit_BuildingPrereqs","Unit_ResourceCosts","UnitAbilities","UnitAbilityModifiers",
 "Technologies","TechnologyPrereqs","TechnologyModifiers","Boosts","Civics","CivicPrereqs","CivicModifiers",
 "Policies","PolicyModifiers","ObsoletePolicies","Governments","GovernmentModifiers","GovernmentSlots","Government_SlotCounts",
 "Governors","GovernorPromotions","GovernorPromotionModifiers","GovernorPromotionPrereqs","GovernorPromotionSets",
 "Beliefs","BeliefModifiers","Religions","GreatPersonClasses","GreatPersonIndividuals","GreatPersonIndividualActionModifiers",
 "GreatPersonIndividualBirthModifiers","GreatPersonIndividualIconModifiers","Civilizations","CivilizationTraits",
 "Leaders","LeaderTraits","Traits","TraitModifiers","GameModifiers","TypeTags","DiplomaticActions","Happinesses","Happinesses_XP1",
 "Modifiers","ModifierArguments","DynamicModifiers","Requirements","RequirementArguments","RequirementSets",
 "RequirementSetRequirements","Types"}
local rules,rulesHash
-- Limits apply before recursive copies or JSON conversion. Official GS in the
-- current local cache uses over 25,000 rows across the listed tables; a larger or
-- malformed runtime view fails closed instead of consuming unbounded memory.
local MAX_RULE_ROWS,MAX_TABLE_ROWS,MAX_RULE_BYTES=40000,10000,8*1024*1024
local MAX_ROW_FIELDS,MAX_FIELD_BYTES=80,4096
local MAX_PLOTS,MAX_CITIES,MAX_DISTRICTS_PER_CITY=25000,256,128
local MAX_ROUTES_PER_CITY=256
local MAX_GREAT_WORK_SLOTS_PER_BUILDING,MAX_GREAT_WORKS_PER_CITY=16,128
local MAX_GREAT_WORK_SLOTS_TOTAL=1024
local MAX_POLICY_SLOTS,MAX_CANDIDATES=128,8192
-- GameInfo rows can carry Lua metadata alongside SQL columns. These fields
-- must stay out of the plain rule snapshot, while the keys used by readers and
-- candidate enumeration must survive projection.
local REQUIRED_RULE_COLUMNS={
    Yields={Index="number",YieldType="string"},
    GameSpeeds={GameSpeedType="string",CostMultiplier="number"},
    -- Difficulty order is optional evidence for its condition handler. If a
    -- runtime row lacks Index, keep the snapshot and leave that condition unknown.
    Difficulties={DifficultyType="string"},
    Eras={Index="number",EraType="string"},
    Continents={Index="number",ContinentType="string"},
    Terrains={Index="number",TerrainType="string"},
    Features={Index="number",FeatureType="string"},
    Resources={Index="number",Hash="number",ResourceType="string"},
    Buildings={Index="number",Hash="number",BuildingType="string"},
    Districts={Index="number",Hash="number",DistrictType="string"},
    Improvements={Index="number",Hash="number",ImprovementType="string"},
    Projects={Index="number",Hash="number",ProjectType="string"},
    Units={Index="number",Hash="number",UnitType="string"},
    Technologies={Index="number",TechnologyType="string"},
    Civics={Index="number",CivicType="string"},
    Policies={Hash="number",PolicyType="string"},
    Governments={Hash="number",GovernmentType="string"},
    Governors={Index="number",Hash="number",GovernorType="string"},
    GovernorPromotions={Hash="number",GovernorPromotionType="string"},
    Beliefs={BeliefType="string"},
    GreatPersonClasses={Index="number",GreatPersonClassType="string"},
    GreatPersonIndividuals={Index="number",GreatPersonIndividualType="string"},
    Civilizations={CivilizationType="string"},
    Leaders={LeaderType="string"},
    Types={Type="string"}
}
local function call(object,method,...)
    local fn=object and object[method]
    if type(fn)~="function" then return nil end
    local ok,a,b,c,d=pcall(fn,object,...)
    if ok then return a,b,c,d end
end
local function static(object,method,...)
    local fn=object and object[method]
    if type(fn)~="function" then return nil end
    local ok,a,b,c=pcall(fn,...)
    if ok then return a,b,c end
end
function R.LocalPlayerID()
    local id=static(Game,"GetLocalPlayer")
    if type(id)=="number" and id==math.floor(id) and id>=0 and id<=63 then return id end
end
local function playerScope(playerID)
    local localID=R.LocalPlayerID()
    if localID==nil then
        return nil,{code="PLAYER_SCOPE_UNAVAILABLE",message="Local decision player is unavailable"}
    end
    if playerID~=localID then
        return nil,{code="PLAYER_SCOPE_DENIED",message="Only the local decision player may be read"}
    end
    return true
end
local function plain(value,seen,budget,depth)
    budget=budget or {nodes=0,entries=0,bytes=0}
    depth=depth or 0
    if depth>6 then return nil,"plain_depth_limit" end
    local t=type(value)
    if t=="number" then if value==value and math.abs(value)<math.huge then return value end
    elseif t=="string" then
        budget.bytes=budget.bytes+#value
        if budget.bytes>65536 then return nil,"plain_byte_limit" end
        return value
    elseif t=="boolean" then return value
    elseif t=="table" then
        seen=seen or {};if seen[value] then return nil,"plain_cycle" end;seen[value]=true
        budget.nodes=budget.nodes+1
        if budget.nodes>4096 then seen[value]=nil;return nil,"plain_node_limit" end
        local out={}
        for k,v in pairs(value) do
            budget.entries=budget.entries+1
            if budget.entries>4096 then seen[value]=nil;return nil,"plain_entry_limit" end
            if type(k)=="number" or type(k)=="string" then
                if type(k)=="string" then
                    budget.bytes=budget.bytes+#k
                    if budget.bytes>65536 then seen[value]=nil;return nil,"plain_byte_limit" end
                end
                local copied,err=plain(v,seen,budget,depth+1)
                if err then seen[value]=nil;return nil,err end
                out[k]=copied
            end
        end
        seen[value]=nil;return out
    end
end
local function flag(v) return v==true or v==1 end
local function typeName(tableName,index,field)
    if index==nil then return nil end
    local row=GameInfo[tableName] and GameInfo[tableName][index]
    return row and row[field]
end
local function scalarRow(row,tableName)
    if type(row)~="table" then return nil,"non_table_row" end
    local out,fields,bytes={},0,0
    local function keep(key,value)
        fields=fields+1
        if fields>MAX_ROW_FIELDS then return nil,"row_field_limit" end
        bytes=bytes+#key
        local kind=type(value)
        if kind=="string" then
            if #value>MAX_FIELD_BYTES then return nil,"row_value_limit" end
            bytes=bytes+#value;out[key]=value
        elseif kind=="number" then
            if value~=value or math.abs(value)==math.huge then return nil,"non_finite_rule_value" end
            bytes=bytes+24;out[key]=value
        elseif kind=="boolean" then bytes=bytes+1;out[key]=value
        else return nil,"non_scalar_rule_value:"..key end
        return true
    end
    for key,value in pairs(row) do
        local kind=type(value)
        if type(key)=="string" and (kind=="string" or kind=="number" or kind=="boolean") then
            local ok,reason=keep(key,value)
            if not ok then return nil,reason end
        end
    end
    for key,kind in pairs(REQUIRED_RULE_COLUMNS[tableName] or {}) do
        local value=row[key]
        if type(value)~=kind or (kind=="string" and value=="") then return nil,"invalid_rule_key:"..key end
        if out[key]==nil then
            local ok,reason=keep(key,value)
            if not ok then return nil,reason end
        end
    end
    if fields==0 then return nil,"empty_rule_row" end
    return out,bytes
end
local function each(tableName)
    local out={};local info=GameInfo and GameInfo[tableName]
    if info then
        local bytes=0
        local ok,err=pcall(function()
            for row in info() do
                if #out>=MAX_TABLE_ROWS then error("table_row_limit:"..tableName) end
                local scalar,size=scalarRow(row,tableName)
                if not scalar then error("rule_projection:"..tableName..":"..tostring(size)) end
                bytes=bytes+size
                if bytes>MAX_RULE_BYTES then error("table_byte_limit:"..tableName) end
                out[#out+1]=scalar
            end
        end)
        if not ok then return nil,err end
        return out,bytes
    end
    return out,0
end
local function ensureRules()
    if rules then return true end
    local loaded,totalRows,totalBytes={},0,0
    for _,name in ipairs(TABLES) do
        local rows,bytes=each(name)
        if not rows then return nil,{code="RULES_UNAVAILABLE",message=tostring(bytes)} end
        totalRows=totalRows+#rows;totalBytes=totalBytes+bytes
        if totalRows>MAX_RULE_ROWS or totalBytes>MAX_RULE_BYTES then
            return nil,{code="RULES_LIMIT_EXCEEDED",message="rule row or byte budget exceeded"}
        end
        loaded[name]=rows
    end
    local ok,hash=pcall(GSVCore.Fingerprint,loaded)
    if not ok then return nil,{code="RULE_FINGERPRINT_FAILED",message=tostring(hash)} end
    rules=loaded;rulesHash=hash
    return true
end
function R.Rules()
    local ok,err=ensureRules()
    if not ok then return nil,err end
    local copied,copy=pcall(GSVCore.Copy,rules)
    if not copied then return nil,{code="RULE_COPY_FAILED",message=tostring(copy)} end
    return copy
end
local function ownCity(owner,id)
    local p=Players and Players[owner]
    return p and call(call(p,"GetCities"),"FindID",id)
end
local function yvalues(object,method,...)
    local out={}
    for _,y in ipairs((rules or {}).Yields or {}) do
        local v=call(object,method,y.Index,...)
        if type(v)=="number" then out[y.YieldType]=v end
    end
    return out
end
-- The official CitySupport reads the six city yields through YieldTypes.
-- Use that same enum for city totals; projected GameInfo indices remain a
-- fallback when the enum is unavailable in a test or UI context.
local CITY_YIELDS={"FOOD","PRODUCTION","GOLD","SCIENCE","CULTURE","FAITH"}
local function cityYields(city)
    local out={}
    for _,name in ipairs(CITY_YIELDS) do
        local index=YieldTypes and YieldTypes[name]
        if GSVCore.Finite(index) and index>=0 and index==math.floor(index) then
            local value=call(city,"GetYield",index)
            if GSVCore.Finite(value) then out["YIELD_"..name]=value end
        end
    end
    for _,row in ipairs((rules or {}).Yields or {}) do
        if out[row.YieldType]==nil and GSVCore.Finite(row.Index)
            and row.Index>=0 and row.Index==math.floor(row.Index) then
            local value=call(city,"GetYield",row.Index)
            if GSVCore.Finite(value) then out[row.YieldType]=value end
        end
    end
    return out
end
local function issue(snapshot,code,message)
    snapshot.issues[#snapshot.issues+1]={code=code,message=message}
end
local function members(collection,fn)
    if not collection or not collection.Members then return nil,"city_collection_unavailable" end
    local count=0
    local ok,err=pcall(function()
        for _,item in collection:Members() do
            count=count+1
            if count>MAX_CITIES then error("city_count_limit") end
            fn(item)
        end
    end)
    if not ok then return nil,tostring(err) end
    return true
end
local function config()
    local rawMods=static(Modding,"GetActiveMods")
    local mods,modsError=plain(rawMods)
    local mode={}
    for _,key in ipairs({"GAMEMODE_SECRET_SOCIETIES","GAMEMODE_HEROES","GAMEMODE_MONOPOLIES",
        "GAMEMODE_DRAMATICAGES","GAMEMODE_APOCALYPSE","GAMEMODE_BARBARIAN_CLANS","GAMEMODE_ZOMBIES",
        "GAMEMODE_TECH_CIVIC_SHUFFLE"}) do mode[key]=static(GameConfiguration,"GetValue",key) end
    return {ruleset=static(GameConfiguration,"GetRuleSet"),gameSpeed=static(GameConfiguration,"GetGameSpeedType"),
        startEra=typeName("Eras",static(GameConfiguration,"GetStartEra"),"EraType"),
        startTurn=static(GameConfiguration,"GetStartTurn"),
        mods=mods,modsReadError=modsError or (rawMods==nil and "active_mods_unavailable" or nil),
        modes=mode,gameVersion=static(UI,"GetAppVersion")}
end
-- Native diagnostics must not materialize the public full-map snapshot. These
-- readers use only bounded own-city headers and one requested page of plots.
-- Pages are live observations, not a pinned or complete state snapshot.
local function nativeInteger(n,maximum)
    return GSVCore.Finite(n) and n==math.floor(n) and n>=0 and n<=maximum
end
local function nativeBoolean(v)
    return v==true or v==false or v==0 or v==1
end
function R.NativeSummary(playerID)
    local scoped,scopeError=playerScope(playerID)
    if not scoped then return nil,scopeError end
    local player=Players and Players[playerID]
    local visibility=PlayersVisibility and PlayersVisibility[playerID]
    if not player or not visibility then
        return nil,{code="NATIVE_READ_UNAVAILABLE",message="Local player visibility is unavailable"}
    end
    local turn=static(Game,"GetCurrentGameTurn")
    local plotCount=static(Map,"GetPlotCount")
    if not nativeInteger(turn,1000000) or not nativeInteger(plotCount,MAX_PLOTS) then
        return nil,{code="NATIVE_READ_UNAVAILABLE",message="Turn or map size is unavailable"}
    end
    local cityHeaders={}
    local ok=members(call(player,"GetCities"),function(city)
        local id,owner=call(city,"GetID"),call(city,"GetOwner")
        local x,y,population=call(city,"GetX"),call(city,"GetY"),call(city,"GetPopulation")
        if not nativeInteger(id,65535) or owner~=playerID
            or not nativeInteger(x,MAX_PLOTS) or not nativeInteger(y,MAX_PLOTS)
            or not nativeInteger(population,1000) then error("native_city_header_unavailable") end
        cityHeaders[#cityHeaders+1]={id=id,x=x,y=y,population=population}
    end)
    if not ok then
        return nil,{code="NATIVE_CITY_HEADERS_UNAVAILABLE",message="Own city headers are unavailable"}
    end
    table.sort(cityHeaders,function(a,b) return a.id<b.id end)
    for i=2,#cityHeaders do
        if cityHeaders[i-1].id==cityHeaders[i].id then
            return nil,{code="NATIVE_CITY_HEADERS_UNAVAILABLE",message="Own city IDs are ambiguous"}
        end
    end
    local cfg=config()
    local okConfig,configHash=pcall(GSVCore.Fingerprint,cfg)
    local configComplete=type(cfg.ruleset)=="string" and type(cfg.gameSpeed)=="string"
        and type(cfg.gameVersion)=="string" and type(cfg.mods)=="table"
        and cfg.modsReadError==nil and okConfig
    return {schemaVersion=1,playerID=playerID,turn=turn,plotCount=plotCount,
        cityHeaders=cityHeaders,
        configurationFingerprint=configComplete and configHash or nil,
        configurationStatus=configComplete and "read" or "unknown",
        visibilityScope="player",completeness="partial",consistency="live_pages_unpinned",
        rulesStatus="not_read",visiblePlotCountStatus="not_read"}
end
function R.NativePage(playerID,kind,offset,count,summary)
    local scoped,scopeError=playerScope(playerID)
    if not scoped then return nil,scopeError end
    if type(summary)~="table" or summary.playerID~=playerID then
        return nil,{code="NATIVE_SUMMARY_REQUIRED",message="A local native summary is required"}
    end
    local maximum=kind=="plots" and 64 or kind=="cities" and 8
    local total=kind=="plots" and summary.plotCount
        or kind=="cities" and #(summary.cityHeaders or {})
    local totalLimit=kind=="plots" and MAX_PLOTS or MAX_CITIES
    if not maximum or not nativeInteger(total,totalLimit)
        or not nativeInteger(offset,total)
        or not nativeInteger(count,maximum) or count<1 then
        return nil,{code="INVALID_PAGE_RANGE",message="Native page range is unavailable"}
    end
    local items={}
    if kind=="cities" then
        local player=Players and Players[playerID]
        local cities=call(player,"GetCities")
        if not cities then
            return nil,{code="NATIVE_CITY_HEADERS_UNAVAILABLE",message="Own cities are unavailable"}
        end
        for i=offset+1,math.min(total,offset+count) do
            local header=summary.cityHeaders[i]
            local city=call(cities,"FindID",header.id)
            if not city or call(city,"GetOwner")~=playerID
                or call(city,"GetPopulation")~=header.population then
                return nil,{code="STALE_SNAPSHOT",message="Own city header changed"}
            end
            items[#items+1]={id=header.id,x=header.x,y=header.y,
                population=header.population,owner=playerID,fields="basic_header_only"}
        end
    else
        local visibility=PlayersVisibility and PlayersVisibility[playerID]
        if not visibility then
            return nil,{code="NATIVE_READ_UNAVAILABLE",message="Local player visibility is unavailable"}
        end
        for id=offset,math.min(total-1,offset+count-1) do
            local plot=static(Map,"GetPlotByIndex",id)
            if not plot or call(plot,"GetIndex")~=id then
                return nil,{code="NATIVE_PLOT_UNAVAILABLE",message="Requested plot is unavailable"}
            end
            local x,y=call(plot,"GetX"),call(plot,"GetY")
            if not nativeInteger(x,MAX_PLOTS) or not nativeInteger(y,MAX_PLOTS) then
                return nil,{code="NATIVE_PLOT_UNAVAILABLE",message="Plot coordinates are unavailable"}
            end
            local visible=call(visibility,"IsVisible",x,y)
            local revealed=call(visibility,"IsRevealed",x,y)
            if not nativeBoolean(visible) or not nativeBoolean(revealed) then
                return nil,{code="NATIVE_VISIBILITY_UNAVAILABLE",message="Plot visibility is unavailable"}
            end
            local item={id=id,visible=flag(visible),revealed=flag(revealed)}
            if item.visible then
                item.x=x;item.y=y;item.revealed=true
                item.owner=call(plot,"GetOwner")
                if item.owner==playerID then
                    local city=static(Cities,"GetPlotPurchaseCity",plot)
                    if city and call(city,"GetOwner")==playerID then
                        item.cityID=call(city,"GetID")
                    end
                end
            elseif item.revealed then item.x=x;item.y=y end
            items[#items+1]=item
        end
    end
    return items
end
function R.Capabilities()
    return {source="official_ui",readOnly=true,nativeEnabled=false,coreFixEnabled=false,
        decisionPlayerScope="Game.GetLocalPlayer_only",nonLocalAIValidated=false,
        gameVersion=static(UI,"GetAppVersion"),previewValidation="not_runtime_verified",
        activeModifiersComplete=false,configuration=config()}
end
local function collectOwnReligionBeliefs(snapshot,religionID)
    if not GSVCore.Finite(religionID) or religionID~=math.floor(religionID)
        or religionID<0 then return end
    -- ReligionScreen uses this same public UI list for the local founder's
    -- beliefs. Retain only the founded religion matching the decision player.
    local religions=call(static(Game,"GetReligion"),"GetReligions")
    if type(religions)~="table" or #religions>64 then
        issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion belief list unavailable")
        return
    end
    local own
    for _,entry in ipairs(religions) do
        if type(entry)=="table" and entry.Founder==snapshot.playerID
            and entry.Religion==religionID then
            if own then
                issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion entry is ambiguous")
                return
            end
            own=entry
        end
    end
    if not own or type(own.Beliefs)~="table" then
        issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion beliefs unavailable")
        return
    end
    local count=0
    for key in pairs(own.Beliefs) do
        if type(key)~="number" or key~=math.floor(key) or key<1 then
            issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion belief list is incomplete")
            return
        end
        count=count+1
    end
    if count>8 then
        issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion belief limit exceeded")
        return
    end
    local beliefs={}
    for i=1,count do
        local index=own.Beliefs[i]
        local row=GSVCore.Finite(index) and index==math.floor(index)
            and index>=0 and GameInfo.Beliefs and GameInfo.Beliefs[index]
        if not row or type(row.BeliefType)~="string" or row.BeliefType=="" then
            issue(snapshot,"RELIGION_BELIEFS_UNAVAILABLE","Own religion belief type unavailable")
            return
        end
        beliefs[row.BeliefType]=true
    end
    snapshot.player.religionBeliefs=beliefs
    snapshot.player.religionBeliefsComplete=true
end
-- @supports-table GreatWork_YieldChanges
local greatWorkBaseIndex,greatWorkBaseError
local sixYields={}
for _,yieldType in ipairs(GSVCore.YIELDS) do sixYields[yieldType]=true end
local function greatWorkBaseRules()
    if greatWorkBaseIndex or greatWorkBaseError then
        return greatWorkBaseIndex,greatWorkBaseError
    end
    local rows=rules and rules.GreatWork_YieldChanges
    if type(rows)~="table" or #rows==0 then
        greatWorkBaseError="great_work_base_rows_unavailable"
        return nil,greatWorkBaseError
    end
    local index={}
    for _,row in ipairs(rows) do
        local work,yieldType,change=row.GreatWorkType,row.YieldType,row.YieldChange
        if type(work)~="string" or not work:match("^GREATWORK_[A-Z0-9_]+$")
            or not sixYields[yieldType] or not GSVCore.Finite(change) then
            greatWorkBaseError="great_work_base_row_invalid"
            return nil,greatWorkBaseError
        end
        local byYield=index[work] or {}
        if byYield[yieldType]~=nil then
            greatWorkBaseError="great_work_base_row_duplicate"
            return nil,greatWorkBaseError
        end
        byYield[yieldType]=change
        index[work]=byYield
    end
    greatWorkBaseIndex=index
    return index
end
local function baseRuleIssue(snapshot,reason)
    if snapshot._greatWorkBaseRuleIssue then return end
    snapshot._greatWorkBaseRuleIssue=true
    issue(snapshot,"GREAT_WORK_BASE_RULE_UNAVAILABLE",reason)
end
local function collectGreatWorks(cityBuildings,c,snapshot)
    -- The official Great Works panel uses these CityBuildings getters. Only
    -- buildings already observed in the decision player's own city are read.
    local byBuilding,byObjectType={},{}
    local baseRules,baseError=greatWorkBaseRules()
    local baseYields,baseComplete={},c.buildingsComplete==true
    local observedWorkCount=0
    local worksComplete=c.buildingsComplete==true
    local yieldsComplete=worksComplete
    local workCount,tourism=0,0
    if not cityBuildings then worksComplete=false;yieldsComplete=false;baseComplete=false end
    for _,building in ipairs(rules.Buildings) do
        if c.buildings[building.BuildingType]==true then
            local slots=call(cityBuildings,"GetNumGreatWorkSlots",building.Index)
            if not GSVCore.Finite(slots) or slots~=math.floor(slots) or slots<0
                or slots>MAX_GREAT_WORK_SLOTS_PER_BUILDING then
                worksComplete=false;yieldsComplete=false;baseComplete=false
                if GSVCore.Finite(slots) and slots>MAX_GREAT_WORK_SLOTS_PER_BUILDING then
                    issue(snapshot,"GREAT_WORK_READ_LIMIT","Great work slots exceed per-building limit")
                end
            elseif slots>0 and snapshot._greatWorkSlotsRead+slots>MAX_GREAT_WORK_SLOTS_TOTAL then
                worksComplete=false;yieldsComplete=false;baseComplete=false
                issue(snapshot,"GREAT_WORK_READ_LIMIT","Great work slots exceed snapshot limit")
                break
            elseif slots>0 then
                snapshot._greatWorkSlotsRead=snapshot._greatWorkSlotsRead+slots
                local observed={slots=slots,works={},yields={},
                    source="official_ui",validation="not_runtime_verified"}
                local buildingBase,buildingBaseComplete={},true
                byBuilding[building.BuildingType]=observed
                for slot=0,slots-1 do
                    workCount=workCount+1
                    if workCount>MAX_GREAT_WORKS_PER_CITY then
                        worksComplete=false;yieldsComplete=false;baseComplete=false
                        buildingBaseComplete=false
                        issue(snapshot,"GREAT_WORK_READ_LIMIT","Great work slots exceed city limit")
                        break
                    end
                    local index=call(cityBuildings,"GetGreatWorkInSlot",building.Index,slot)
                    if not GSVCore.Finite(index) or index~=math.floor(index) or index< -1 then
                        worksComplete=false;baseComplete=false;buildingBaseComplete=false
                    elseif index>=0 then
                        observedWorkCount=observedWorkCount+1
                        local typeIndex=call(cityBuildings,"GetGreatWorkTypeFromIndex",index)
                        local row=type(typeIndex)=="number" and GameInfo.GreatWorks
                            and GameInfo.GreatWorks[typeIndex]
                        if row and type(row.GreatWorkType)=="string"
                            and type(row.GreatWorkObjectType)=="string" then
                            local work={index=index,type=row.GreatWorkType,
                                objectType=row.GreatWorkObjectType}
                            observed.works[#observed.works+1]=work
                            GSVCore.Add(byObjectType,row.GreatWorkObjectType,1)
                            local base=baseRules and baseRules[row.GreatWorkType]
                            if base then
                                work.baseRuleYields=GSVCore.Copy(base)
                                work.baseRuleStatus="static_base_not_settled"
                                GSVCore.Merge(buildingBase,base)
                            else
                                buildingBaseComplete=false;baseComplete=false
                                work.baseRuleStatus="unknown"
                                baseRuleIssue(snapshot,baseError or "great_work_base_row_missing")
                            end
                        else worksComplete=false;baseComplete=false;buildingBaseComplete=false end
                    end
                end
                if buildingBaseComplete then
                    observed.baseRuleYields=buildingBase
                    observed.baseRuleStatus="static_base_not_settled"
                    GSVCore.Merge(baseYields,buildingBase)
                else
                    observed.baseRuleStatus="unknown"
                end
                for _,yieldRow in ipairs(rules.Yields) do
                    local value=call(cityBuildings,"GetBuildingYieldFromGreatWorks",yieldRow.Index,building.Index)
                    if GSVCore.Finite(value) then observed.yields[yieldRow.YieldType]=value
                    else yieldsComplete=false end
                end
                local regular=call(cityBuildings,"GetBuildingTourismFromGreatWorks",false,building.Index)
                local religious=call(cityBuildings,"GetBuildingTourismFromGreatWorks",true,building.Index)
                if GSVCore.Finite(regular) and GSVCore.Finite(religious) then
                    observed.tourismRegular=regular;observed.tourismReligious=religious
                    tourism=tourism+regular+religious
                else yieldsComplete=false end
                local themed=call(cityBuildings,"IsBuildingThemedCorrectly",building.Index)
                if themed~=nil then observed.themed=flag(themed) end
            end
        elseif c.buildings[building.BuildingType]==nil then
            worksComplete=false;yieldsComplete=false;baseComplete=false
        end
    end
    c.greatWorkBuildings=byBuilding
    if worksComplete then c.greatWorkCountByObjectType=byObjectType;c.greatWorksComplete=true
    else issue(snapshot,"GREAT_WORK_READ_UNAVAILABLE","Own-city great work slots or types unavailable") end
    if yieldsComplete then c.greatWorkYieldsComplete=true;c.greatWorkTourismTotal=tourism end
    if baseComplete and worksComplete then
        c.greatWorkBaseRuleYields=baseYields
        c.greatWorkBaseRuleStatus="static_base_not_settled"
    else
        c.greatWorkBaseRuleStatus="unknown"
        if baseError and observedWorkCount>0 then baseRuleIssue(snapshot,baseError) end
    end
end
local function collectCity(city,snapshot)
    local id=city:GetID()
    local center=static(Map,"GetPlot",city:GetX(),city:GetY())
    local c={id=id,owner=snapshot.playerID,originalOwner=call(city,"GetOriginalOwner"),
        x=city:GetX(),y=city:GetY(),plotID=center and center:GetIndex(),
        continent=center and typeName("Continents",call(center,"GetContinentType"),"ContinentType"),
        population=call(city,"GetPopulation"),yields=cityYields(city),buildings={},districts={},
        workedPlots={},buildingPillaged={},districtInstances={},buildingLocations={},productionQuotes={}}
    c.production=c.yields.YIELD_PRODUCTION
    local growth=call(city,"GetGrowth")
    c.housing=call(growth,"GetHousing")
    c.housingFromWater=call(growth,"GetHousingFromWater")
    c.amenities=call(growth,"GetAmenities")
    c.amenitiesNeeded=call(growth,"GetAmenitiesNeeded")
    if c.amenities and c.amenitiesNeeded then c.netAmenities=c.amenities-c.amenitiesNeeded end
    c.foodSurplus=call(growth,"GetFoodSurplus");c.foodStored=call(growth,"GetFood")
    c.growthThreshold=call(growth,"GetGrowthThreshold")
    local growthTurns=call(growth,"GetTurnsUntilGrowth")
    if type(growthTurns)=="number" and growthTurns==math.floor(growthTurns) and growthTurns>=-1 then
        -- The official UI uses -1 for a city that is currently not growing.
        c.turnsUntilGrowth=growthTurns
    else issue(snapshot,"GROWTH_TURNS_UNAVAILABLE","City growth turn estimate unavailable") end
    c.overallGrowthModifier=call(growth,"GetOverallGrowthModifier")
    c.loyaltyGrowthModifier=call(growth,"GetLoyaltyGrowthModifier")
    c.housingGrowthModifier=call(growth,"GetHousingGrowthModifier")
    c.happinessGrowthModifier=call(growth,"GetHappinessGrowthModifier")
    c.otherGrowthModifier=call(growth,"GetOtherGrowthModifier")
    c.happinessYieldModifier=call(growth,"GetHappinessNonFoodYieldModifier")
    c.isCapital=call(city,"IsCapital");c.isOccupied=call(city,"IsOccupied")
    local identity=call(city,"GetCulturalIdentity")
    c.loyalty=call(identity,"GetLoyalty");c.loyaltyPerTurn=call(identity,"GetLoyaltyPerTurn")
    local power=call(city,"GetPower")
    c.powered=call(power,"IsFullyPowered");c.powerRequired=call(power,"GetRequiredPower")
    local free,temporary=call(power,"GetFreePower"),call(power,"GetTemporaryPower")
    if GSVCore.Finite(free) then c.powerFree=free end
    if GSVCore.Finite(temporary) then c.powerTemporary=temporary end
    if c.powerFree~=nil and c.powerTemporary~=nil then
        c.powerSupply=c.powerFree+c.powerTemporary
    end
    local activeProject=call(power,"IsFullyPoweredByActiveProject")
    if activeProject~=nil then c.poweredByActiveProject=flag(activeProject) end
    local buildings=call(city,"GetBuildings")
    local buildingsComplete=#rules.Buildings>0
    for _,row in ipairs(rules.Buildings) do
        local held=call(buildings,"HasBuilding",row.Index)
        if held~=nil then
            c.buildings[row.BuildingType]=flag(held)
            if flag(held) then
                local pillaged=call(buildings,"IsPillaged",row.Hash)
                if pillaged==nil then pillaged=call(buildings,"IsPillaged",row.BuildingType) end
                c.buildingPillaged[row.BuildingType]=pillaged
                local location=call(buildings,"GetBuildingLocation",row.Index)
                if type(location)=="number" and location==math.floor(location) then
                    c.buildingLocations[row.BuildingType]=location
                end
            end
        else buildingsComplete=false end
    end
    if buildingsComplete then c.buildingsComplete=true end
    collectGreatWorks(buildings,c,snapshot)
    local districts=call(city,"GetDistricts")
    c.districtSlotsUsed=call(districts,"GetNumZonedDistrictsRequiringPopulation")
    c.specialtyDistrictsZoned=c.districtSlotsUsed
    c.districtSlotsAllowed=call(districts,"GetNumAllowedDistrictsRequiringPopulation")
    if not districts or type(districts.Members)~="function" then
        issue(snapshot,"DISTRICT_READ_UNAVAILABLE","City district iterator unavailable")
    else
        local expected=call(districts,"GetNumDistricts")
        local seen=0
        local districtsComplete=true
        local ok=pcall(function()
            for _,d in districts:Members() do
                seen=seen+1
                if seen>MAX_DISTRICTS_PER_CITY then error("district_count_limit") end
                if d then
                    local typeIndex=call(d,"GetType")
                    local key=typeName("Districts",typeIndex,"DistrictType")
                    local plot=static(Map,"GetPlot",call(d,"GetX"),call(d,"GetY"))
                    local plotID=plot and call(plot,"GetIndex")
                    if key then
                        local complete=call(d,"IsComplete")
                        if complete~=nil then c.districts[key]=flag(complete)
                        else districtsComplete=false end
                        local atPlot=plotID and call(buildings,"GetBuildingsAtLocation",plotID)
                        local specialistBuildings,buildingsAtPlotComplete={},type(atPlot)=="table"
                        if buildingsAtPlotComplete then
                            for _,buildingIndex in ipairs(atPlot) do
                                if #specialistBuildings>=64 then buildingsAtPlotComplete=false;break end
                                local buildingKey=typeName("Buildings",buildingIndex,"BuildingType")
                                if buildingKey then specialistBuildings[#specialistBuildings+1]=buildingKey
                                else buildingsAtPlotComplete=false;break end
                            end
                        end
                        c.districtInstances[#c.districtInstances+1]={id=call(d,"GetID"),key=key,
                            plotID=plotID,complete=complete,
                            pillaged=call(districts,"IsPillaged",typeIndex,plotID),
                            adjacency=yvalues(d,"GetAdjacencyYield"),yields=yvalues(d,"GetYield"),
                            extraRegionalRange=call(d,"GetExtraRegionalRange"),
                            extraRegionalEntertainment=call(d,"GetExtraRegionalEntertainment"),
                            -- The official city panel reads specialist workers from
                            -- the district's plot, not the district object.
                            specialistWorkers=plot and call(plot,"GetWorkerCount"),
                            specialistBuildings=specialistBuildings,
                            specialistBuildingsComplete=buildingsAtPlotComplete}
                    else districtsComplete=false;issue(snapshot,"DISTRICT_TYPE_UNAVAILABLE","City district type unavailable") end
                else districtsComplete=false end
            end
        end)
        if not ok then
            c.districts={};c.districtInstances={}
            issue(snapshot,seen>MAX_DISTRICTS_PER_CITY and "DISTRICT_READ_LIMIT" or "DISTRICT_READ_UNAVAILABLE",
                seen>MAX_DISTRICTS_PER_CITY and "City district count exceeds snapshot limit" or "City district iterator failed")
        elseif type(expected)=="number" and expected>=0 and expected~=seen then
            issue(snapshot,"DISTRICT_READ_UNAVAILABLE","City district iterator count mismatch")
        elseif districtsComplete then
            c.districtsComplete=true
            local completed,known=0,true
            for _,instance in ipairs(c.districtInstances) do
                local district=GameInfo.Districts and GameInfo.Districts[instance.key]
                if not district or district.RequiresPopulation==nil then known=false
                elseif flag(district.RequiresPopulation) and flag(instance.complete) then completed=completed+1 end
            end
            if known then c.specialtyDistrictsCompleted=completed end
        end
    end
    local gov
    -- A successful nil getter means the city has no governor. Keep nil only
    -- when this API is absent or throws, so requirements stay three-valued.
    if type(city.GetAssignedGovernor)=="function" then
        local ok,value=pcall(city.GetAssignedGovernor,city)
        if ok then gov=value;if value==nil then c.governor=false end end
    end
    if gov then
        c.governor={id=call(gov,"GetID"),type=typeName("Governors",call(gov,"GetType"),"GovernorType"),
            established=call(gov,"IsEstablished"),promotions={}}
        local promotionsComplete=#rules.GovernorPromotions>0
        for _,row in ipairs(rules.GovernorPromotions) do
            local held=call(gov,"HasPromotion",row.Hash)
            if held~=nil then c.governor.promotions[row.GovernorPromotionType]=flag(held)
            else promotionsComplete=false end
        end
        if promotionsComplete then c.governor.promotionsComplete=true;c.governorPromotionsComplete=true end
    elseif c.governor==false then c.governorPromotionsComplete=true
    end
    local religion=call(city,"GetReligion")
    c.majorityReligion=call(religion,"GetMajorityReligion")
    local queue=call(city,"GetBuildQueue")
    c.currentProduction=call(queue,"GetCurrentProductionTypeHash")
    c.currentProductionTurns=call(queue,"GetTurnsLeft")
    local rawRoutes=call(call(city,"GetTrade"),"GetOutgoingRoutes")
    -- Do not copy route-owned engine graphs. Keep only four public endpoints
    -- from this player's outgoing routes, with a strict per-city bound.
    if type(rawRoutes)=="table" then
        local count=#rawRoutes
        if count>MAX_ROUTES_PER_CITY then issue(snapshot,"TRADE_ROUTE_READ_LIMIT","route_count_limit")
        else
            local routes,valid={},true
            for i=1,count do
                local route=rawRoutes[i]
                if type(route)~="table" then valid=false;break end
                local originOwner,originID=route.OriginCityPlayer,route.OriginCityID
                local destOwner,destID=route.DestinationCityPlayer,route.DestinationCityID
                if not GSVCore.Finite(originOwner) or not GSVCore.Finite(originID)
                    or not GSVCore.Finite(destOwner) or not GSVCore.Finite(destID)
                    or originOwner~=snapshot.playerID then valid=false;break end
                routes[#routes+1]={OriginCityPlayer=originOwner,OriginCityID=originID,
                    DestinationCityPlayer=destOwner,DestinationCityID=destID}
            end
            if valid then c.routes=routes
            else issue(snapshot,"TRADE_ROUTE_READ_UNAVAILABLE","route_endpoint_unavailable") end
        end
    end
    snapshot.cities[id]=c
end
local function collectPlot(plot,snapshot,visibility,resources)
    local id,x,y=plot:GetIndex(),plot:GetX(),plot:GetY()
    local visible=call(visibility,"IsVisible",x,y)
    local revealed=call(visibility,"IsRevealed",x,y)
    if not flag(visible) then
        -- No dynamic getters are invoked for a fogged plot, including ownership.
        if flag(revealed) then snapshot.plots[id]={id=id,x=x,y=y,visible=false,revealed=true} end
        return
    end
    local featureIndex=call(plot,"GetFeatureType")
    local improvementIndex=call(plot,"GetImprovementType")
    local districtIndex=call(plot,"GetDistrictType")
    local p={id=id,x=x,y=y,visible=true,revealed=true,owner=call(plot,"GetOwner"),
        terrain=typeName("Terrains",call(plot,"GetTerrainType"),"TerrainType"),
        continent=typeName("Continents",call(plot,"GetContinentType"),"ContinentType"),
        feature=typeName("Features",featureIndex,"FeatureType"),
        improvement=typeName("Improvements",improvementIndex,"ImprovementType"),
        district=typeName("Districts",districtIndex,"DistrictType"),
        neighbors={},hills=call(plot,"IsHills"),water=call(plot,"IsWater"),mountain=call(plot,"IsMountain"),
        isHills=call(plot,"IsHills"),isWater=call(plot,"IsWater"),isRiver=call(plot,"IsRiver"),
        lake=call(plot,"IsLake"),river=call(plot,"IsRiver"),freshWater=call(plot,"IsFreshWater"),
        appeal=call(plot,"GetAppeal"),isImpassable=call(plot,"IsImpassable"),
        isNationalPark=call(plot,"IsNationalPark"),
        improvementPillaged=call(plot,"IsImprovementPillaged")}
    if type(featureIndex)=="number" and featureIndex<0 then p.feature=false end
    if type(improvementIndex)=="number" and improvementIndex<0 then p.improvement=false end
    if type(districtIndex)=="number" and districtIndex<0 then p.district=false end
    if p.district=="DISTRICT_CITY_CENTER" then
        local center=static(Cities,"GetCityInPlot",x,y)
        if center and call(center,"GetX")==x and call(center,"GetY")==y then
            local centerOwner,centerID=call(center,"GetOwner"),call(center,"GetID")
            if centerOwner==p.owner and type(centerID)=="number" then
                p.cityCenterOwner=centerOwner;p.cityCenterID=centerID
            end
        end
    end
    local resourceIndex=call(plot,"GetResourceType")
    local resource=type(resourceIndex)=="number" and resourceIndex>=0 and GameInfo.Resources[resourceIndex]
    if resource then
        local seen=call(resources,"IsResourceVisible",resource.Hash)
        if flag(seen) then p.resource=resource.ResourceType;p.resourceClass=resource.ResourceClassType
        end
    end
    -- Match the official UI's plot-yield capability gate. The absence of a
    -- visible resource is always nil, whether the plot is empty or contains
    -- an undiscovered resource; no result field encodes that distinction.
    if p.owner==snapshot.playerID then
        if flag(static(GameCapabilities,"HasCapability","CAPABILITY_DISPLAY_PLOT_YIELDS")) then
            p.yields=yvalues(plot,"GetYield")
        else p.yieldVisibility="display_capability_unavailable" end
        local city=static(Cities,"GetPlotPurchaseCity",plot)
        if city and call(city,"GetOwner")==snapshot.playerID then p.cityID=call(city,"GetID") end
        p.worked=call(plot,"GetWorkerCount")
        if p.cityID and snapshot.cities[p.cityID] and p.worked then snapshot.cities[p.cityID].workedPlots[id]=p.worked end
    end
    for direction=0,5 do
        local neighbor=static(Map,"GetAdjacentPlot",x,y,direction)
        if neighbor then p.neighbors[#p.neighbors+1]=neighbor:GetIndex() end
    end
    snapshot.plots[id]=p
end
-- Only project distances between our own regional sources and city centres.
-- Engine distance handles wrapped maps. Never substitute planar coordinates.
local function regionalDistances(s)
    local regional,remaining={},4096
    for _,row in ipairs(rules.Buildings) do
        if row.PrereqDistrict and (tonumber(row.RegionalRange) or 0)>0 then regional[row.PrereqDistrict]=true end
    end
    for _,row in ipairs(rules.DistrictReplaces or {}) do
        if regional[row.ReplacesDistrictType] and row.CivUniqueDistrictType then regional[row.CivUniqueDistrictType]=true end
    end
    local ids=GSVCore.Keys(s.cities)
    for _,id in ipairs(ids) do
        for _,district in ipairs(s.cities[id].districtInstances or {}) do
            local p=s.plots[district.plotID]
            if regional[district.key] and p and p.visible and p.owner==s.playerID and p.cityID==id then
                district.cityDistances={}
                for _,target in ipairs(ids) do
                    if remaining<=0 then issue(s,"REGIONAL_DISTANCE_LIMIT","City distance budget reached");return end
                    remaining=remaining-1
                    local center=s.cities[target]
                    local distance=static(Map,"GetPlotDistance",p.x,p.y,center.x,center.y)
                    if GSVCore.Finite(distance) and distance>=0 and distance==math.floor(distance) then
                        district.cityDistances[tostring(target)]=distance
                    end
                end
            end
        end
    end
end
local function metMinorStates(owner)
    local out={}
    local player=Players[owner]
    local diplomacy,influence=call(player,"GetDiplomacy"),call(player,"GetInfluence")
    local minors=static(PlayerManager,"GetAliveMinors")
    if type(minors)~="table" or #minors>128 then return out end
    for _,minor in ipairs(minors) do
        local id=call(minor,"GetID")
        if id and flag(call(diplomacy,"HasMet",id)) then
            local system=call(minor,"GetInfluence")
            local suzerain=call(system,"GetSuzerain")
            local known=suzerain==owner or suzerain==-1 or
                (type(suzerain)=="number" and flag(call(diplomacy,"HasMet",suzerain)))
            local state={tokens=call(system,"GetTokensReceived",owner),
                leaderType=call(PlayerConfigurations and PlayerConfigurations[id],"GetLeaderTypeName"),
                suzerainStatus=suzerain==owner and "self" or suzerain==-1 and "none"
                    or known and type(suzerain)=="number" and "other" or "unknown"}
            if known then state.suzerainPlayerID=suzerain end
            local war=call(diplomacy,"IsAtWarWith",id)
            if war==true or war==false or war==0 or war==1 then state.atPeace=not flag(war) end
            out[#out+1]={id=id,baseline=state,canGive=call(influence,"CanGiveTokensToPlayer",id)}
        end
    end
    table.sort(out,function(a,b) return a.id<b.id end)
    return out
end
function R.Snapshot(playerID,options)
    local scoped,scopeError=playerScope(playerID)
    if not scoped then return nil,scopeError end
    local loaded,loadError=ensureRules()
    if not loaded then return nil,loadError end
    local player=Players and Players[playerID]
    if not player then return nil,{code="UNKNOWN_PLAYER",message="Requested player does not exist"} end
    local cfg=config()
    if cfg.ruleset and cfg.ruleset~="RULESET_EXPANSION_2" then return nil,{code="UNSUPPORTED_RULESET",message=cfg.ruleset} end
    if cfg.modsReadError then return nil,{code="CONFIGURATION_UNAVAILABLE",message=cfg.modsReadError} end
    local s={schemaVersion=1,playerID=playerID,turn=static(Game,"GetCurrentGameTurn"),phase="query",
        metadata={rulesFingerprint=rulesHash,configurationFingerprint=GSVCore.Fingerprint(cfg),gameVersion=cfg.gameVersion,
            visibilityScope="player",labelSource="observed",configuration=cfg,runtimeValidation="not_runtime_verified"},
        cities={},plots={},player={policies={},policySlots={},traits={},resources={},governors={}},
        knownTechs={},knownCivics={},capabilities=R.Capabilities(),issues={},
        _greatWorkSlotsRead=0}
    -- The official InGame options menu reads the local player's handicap ID
    -- through PlayerConfigurations and indexes GameInfo.Difficulties with it.
    local playerConfig=PlayerConfigurations and PlayerConfigurations[playerID]
    local difficultyID=call(playerConfig,"GetHandicapTypeID")
    if GSVCore.Finite(difficultyID) and difficultyID==math.floor(difficultyID)
        and difficultyID>=0 then
        local difficulty=typeName("Difficulties",difficultyID,"DifficultyType")
        if type(difficulty)=="string" then
            s.player.difficulty=difficulty
            s.player.difficultyIndex=difficultyID
        else issue(s,"DIFFICULTY_READ_UNAVAILABLE","Player difficulty type unavailable") end
    else issue(s,"DIFFICULTY_READ_UNAVAILABLE","Player difficulty ID unavailable") end
    local speed=GameInfo.GameSpeeds and GameInfo.GameSpeeds[cfg.gameSpeed]
    s.speedCostMultiplier=speed and speed.CostMultiplier
    s.gameSpeedType=speed and speed.GameSpeedType
    if not s.speedCostMultiplier then issue(s,"GAME_SPEED_UNKNOWN","Missing active game-speed cost multiplier") end
    for name,value in pairs(cfg.modes) do if flag(value) then issue(s,"UNSUPPORTED_GAME_MODE",name) end end
    local techs,culture,religion=call(player,"GetTechs"),call(player,"GetCulture"),call(player,"GetReligion")
    local unlockCost=call(culture,"GetCostToUnlockPolicies")
    if GSVCore.Finite(unlockCost) and unlockCost>=0 then s.player.policyUnlockCost=unlockCost end
    local unknownTech,unknownCivic=false,false
    -- Capture rates and available quotes once per snapshot, including in
    -- its signature. Locked subjects must not expose hidden random costs.
    s.player.researchRates={}
    local science,cultureRate=call(techs,"GetScienceYield"),call(culture,"GetCultureYield")
    if GSVCore.Finite(science) then s.player.researchRates.YIELD_SCIENCE=science end
    if GSVCore.Finite(cultureRate) then s.player.researchRates.YIELD_CULTURE=cultureRate end
    local randomKeys,quotes={},{}
    for _,kind in ipairs({"Technology","Civic"}) do
        for _,rule in ipairs(rules[kind.."RandomCosts"] or {}) do
            local key=rule[kind.."Type"]
            if type(key)=="string" then randomKeys[key]=true end
        end
    end
    local count=0
    local function recordQuote(system,row,tech)
        local key=row.TechnologyType or row.CivicType
        count=count+1
        if count>256 then issue(s,"RESEARCH_QUOTE_LIMIT","Too many research subjects");return end
        local allowed=call(system,tech and "CanResearch" or "CanProgress",row.Index)
        local quote={}
        quotes[key]=quote
        if randomKeys[key] then s.player.randomResearchQuotes[key]=quote end
        if allowed==true or allowed==false or allowed==0 or allowed==1 then quote.allowed=flag(allowed) end
        if quote.allowed then
            local cost=call(system,tech and "GetResearchCost" or "GetCultureCost",row.Index)
            local progress=call(system,tech and "GetResearchProgress" or "GetCulturalProgress",row.Index)
            if GSVCore.Finite(cost) and cost>0 and GSVCore.Finite(progress) and progress>=0 then
                quote.cost=cost;quote.progress=progress
            end
        end
    end
    s.player.randomResearchQuotes={}
    s.player.researchQuotes=quotes
    -- Limit additional local-player reads to technologies referenced by public actions.
    local actionIDs,targets={},{}
    for _,action in ipairs(rules.GreatPersonIndividualActionModifiers or {}) do
        if action.ModifierId then actionIDs[action.ModifierId]=true end
    end
    for _,arg in ipairs(rules.ModifierArguments or {}) do
        if actionIDs[arg.ModifierId] and arg.Name=="TechType" and type(arg.Value)=="string" then
            targets[arg.Value]=true
        end
    end
    s.techBoosts={}
    for _,row in ipairs(rules.Technologies) do
        recordQuote(techs,row,true)
        local held=call(techs,"HasTech",row.Index)
        if held==true or held==false or held==1 or held==0 then
            s.knownTechs[row.TechnologyType]=flag(held)
        else unknownTech=true end
        if targets[row.TechnologyType] then
            local triggered=call(techs,"HasBoostBeenTriggered",row.Index)
            if triggered==true or triggered==false or triggered==1 or triggered==0 then
                s.techBoosts[row.TechnologyType]=flag(triggered)
            end
        end
    end
    for _,row in ipairs(rules.Civics) do
        recordQuote(culture,row,false)
        local held=call(culture,"HasCivic",row.Index)
        if held==nil then unknownCivic=true else s.knownCivics[row.CivicType]=flag(held) end
    end
    if unknownTech then issue(s,"TECH_READ_UNAVAILABLE","At least one technology status is unknown") end
    if unknownCivic then issue(s,"CIVIC_READ_UNAVAILABLE","At least one civic status is unknown") end
    local governmentIndex=call(culture,"GetCurrentGovernment")
    s.player.government=typeName("Governments",governmentIndex,"GovernmentType")
    s.player.governmentReadComplete=GSVCore.Finite(governmentIndex)
        and governmentIndex==math.floor(governmentIndex)
        and (governmentIndex==-1 or governmentIndex>=0 and type(s.player.government)=="string")
    local policySlotCount=call(culture,"GetNumPolicySlots")
    s.player.policyAccess={}
    for i,row in ipairs(rules.Policies) do
        if i>256 then issue(s,"POLICY_ACCESS_LIMIT","Too many policy subjects");break end
        local access={}
        for k,method in pairs({unlocked="IsPolicyUnlocked",obsolete="IsPolicyObsolete"}) do
            local v=call(culture,method,row.Hash)
            if v==false or v==true or v==0 or v==1 then access[k]=flag(v) end
        end
        s.player.policyAccess[row.PolicyType]=access
    end
    if type(policySlotCount)=="number" and policySlotCount==math.floor(policySlotCount)
        and policySlotCount>=0 and policySlotCount<=MAX_POLICY_SLOTS then
        local slotsComplete=true
        for i=0,policySlotCount-1 do
            local policyIndex=call(culture,"GetSlotPolicy",i)
            local key=typeName("Policies",policyIndex,"PolicyType")
            if not GSVCore.Finite(policyIndex) or policyIndex~=math.floor(policyIndex)
                or policyIndex< -1 or policyIndex>=0 and not key then
                slotsComplete=false
            end
            local slotType=call(culture,"GetSlotType",i)
            s.player.policySlots[#s.player.policySlots+1]={slot=i,policy=key,slotType=slotType,
                slotTypeName=typeName("GovernmentSlots",slotType,"GovernmentSlotType")}
            if key then s.player.policies[key]=true end
        end
        s.player.policySlotsComplete=slotsComplete
    else issue(s,"POLICY_SLOTS_UNAVAILABLE","Policy slot count unavailable or exceeds limit") end
    s.player.currentTechnology=typeName("Technologies",call(techs,"GetResearchingTech"),"TechnologyType")
    s.player.currentCivic=typeName("Civics",call(culture,"GetProgressingCivic"),"CivicType")
    s.player.pantheon=typeName("Beliefs",call(religion,"GetPantheon"),"BeliefType")
    s.player.religion=call(religion,"GetReligionTypeCreated")
    collectOwnReligionBeliefs(s,s.player.religion)
    s.player.gold=call(call(player,"GetTreasury"),"GetGoldBalance")
    s.player.faith=call(religion,"GetFaithBalance")
    local tourism=call(call(player,"GetStats"),"GetTourism")
    if GSVCore.Finite(tourism) then s.player.tourismPerTurn=tourism end
    s.player.envoys=call(call(player,"GetInfluence"),"GetTokensToGive")
    local diplomacy=call(player,"GetDiplomacy")
    local majors=static(Game,"GetPlayers",{Major=true,Alive=true})
    if type(majors)=="table" and #majors>0 and #majors<=64 then
        local atPeace,known=true,true
        for _,major in ipairs(majors) do
            local otherID=call(major,"GetID")
            if type(otherID)~="number" then known=false
            elseif otherID~=playerID then
                -- The roster is global. Do not ask about an unmet player's
                -- war state or export a global peace assertion in that case.
                local met=call(diplomacy,"HasMet",otherID)
                if met==nil or not flag(met) then
                    known=false
                    break
                end
                local atWar=call(diplomacy,"IsAtWarWith",otherID)
                if atWar==nil then known=false
                elseif flag(atWar) then atPeace=false end
            end
        end
        if known then s.player.isAtPeaceWithAllMajors=atPeace;s.player.atPeace=atPeace end
    end
    s.player.isHuman=call(player,"IsHuman");s.player.isMinor=call(player,"IsMinor")
    s.player.currentEra=typeName("Eras",call(player,"GetEra"),"EraType")
    local gameEras=static(Game,"GetEras")
    s.gameEra=typeName("Eras",call(gameEras,"GetCurrentEra"),"EraType")
    local golden,dark=call(gameEras,"HasGoldenAge",playerID),call(gameEras,"HasDarkAge",playerID)
    if golden~=nil then s.player.isGoldenAge=flag(golden) end
    if dark~=nil then s.player.isDarkAge=flag(dark) end
    local governors=call(player,"GetGovernors")
    local titles,spent=call(governors,"GetGovernorPoints"),call(governors,"GetGovernorPointsSpent")
    if GSVCore.Finite(titles) and GSVCore.Finite(spent) then
        s.player.governorTitlesAvailable=math.max(0,titles-spent)
    end
    local personPoints=call(player,"GetGreatPeoplePoints")
    s.player.greatPersonPoints={}
    local pointsComplete=#rules.GreatPersonClasses>0
    for _,row in ipairs(rules.GreatPersonClasses) do
        local total,perTurn=call(personPoints,"GetPointsTotal",row.Index),call(personPoints,"GetPointsPerTurn",row.Index)
        if GSVCore.Finite(total) and GSVCore.Finite(perTurn) then
            s.player.greatPersonPoints[row.GreatPersonClassType]={total=total,perTurn=perTurn}
        else pointsComplete=false end
    end
    if pointsComplete then s.player.greatPersonPointsComplete=true end
    local pc=PlayerConfigurations and PlayerConfigurations[playerID]
    s.player.civilization=call(pc,"GetCivilizationTypeName");s.player.leader=call(pc,"GetLeaderTypeName")
    for _,row in ipairs(rules.CivilizationTraits) do if row.CivilizationType==s.player.civilization then s.player.traits[row.TraitType]=true end end
    for _,row in ipairs(rules.LeaderTraits) do if row.LeaderType==s.player.leader then s.player.traits[row.TraitType]=true end end
    local resources=call(player,"GetResources")
    s.player.powerResourceDemandPerTurn={}
    local powerDemandComplete=true
    for _,row in ipairs(rules.Resources) do
        if flag(call(resources,"IsResourceVisible",row.Hash)) then
            s.player.resources[row.ResourceType]=call(resources,"GetResourceAmount",row.Index)
            if row.ResourceClassType=="RESOURCECLASS_STRATEGIC" then
                local demand=call(resources,"GetPowerResourceDemandPerTurn",row.ResourceType)
                if GSVCore.Finite(demand) and demand>=0 then
                    s.player.powerResourceDemandPerTurn[row.ResourceType]=demand
                else powerDemandComplete=false end
            end
        end
    end
    if powerDemandComplete and resources then s.player.powerDemandVisibleResourcesComplete=true end
    if not powerDemandComplete then
        issue(s,"POWER_RESOURCE_DEMAND_UNAVAILABLE","Visible strategic power demand read incomplete")
    end
    local citiesOk,citiesError=members(call(player,"GetCities"),function(city) collectCity(city,s) end)
    if not citiesOk then return nil,{code="CITY_SNAPSHOT_UNAVAILABLE",message=citiesError} end
    s.capabilities.ownCitiesComplete=true
    s.player.metMinors=metMinorStates(playerID)
    for _,city in pairs(s.cities) do
        if city.isCapital==true and city.continent then s.player.capitalContinent=city.continent;break end
    end
    local visibility=PlayersVisibility and PlayersVisibility[playerID]
    if not visibility then issue(s,"VISIBILITY_UNAVAILABLE","No map details collected without player visibility")
    else
        local count=static(Map,"GetPlotCount")
        if type(count)~="number" or count~=math.floor(count) or count<0 or count>MAX_PLOTS then
            return nil,{code="MAP_SIZE_UNAVAILABLE",message="plot count missing or exceeds snapshot limit"}
        end
        local allVisible=count>0
        for i=0,count-1 do
            local plot=static(Map,"GetPlotByIndex",i)
            if plot then collectPlot(plot,s,visibility,resources) end
            if not s.plots[i] or s.plots[i].visible~=true then allVisible=false end
        end
        if allVisible then s.capabilities.allMapPlotsVisible=true;s.capabilities.allOwnedPlotsVisible=true end
        for _,plot in pairs(s.plots) do
            if plot.visible==true and plot.owner==playerID and plot.isNationalPark==true
                and plot.cityID and s.cities[plot.cityID] then s.cities[plot.cityID].hasNationalPark=true end
        end
        if s.capabilities.allOwnedPlotsVisible==true then
            for _,city in pairs(s.cities) do
                if city.hasNationalPark==nil then city.hasNationalPark=false end
            end
        end
    end
    regionalDistances(s)
    -- This global getter may materialize a large engine-owned graph, and its
    -- membership is incomplete anyway. Do not enumerate it on the hot path.
    s.player.activeModifiersObserved={}
    issue(s,"ACTIVE_MODIFIERS_INCOMPLETE","Full effective modifier membership and numeric yield bases are not yet verified")
    s._greatWorkSlotsRead=nil
    s._greatWorkBaseRuleIssue=nil
    return s
end
function R.StateSignature(playerID)
    local snapshot=R.Snapshot(playerID,{signature=true})
    return snapshot and GSVCore.Fingerprint(snapshot)
end

local CATALOG={Building={"Buildings","BuildingType"},Wonder={"Buildings","BuildingType"},District={"Districts","DistrictType"},
 Improvement={"Improvements","ImprovementType"},Project={"Projects","ProjectType"},Technology={"Technologies","TechnologyType"},
 Civic={"Civics","CivicType"},Policy={"Policies","PolicyType"},Government={"Governments","GovernmentType"},
 Governor={"GovernorPromotions","GovernorPromotionType"},GovernorAppointment={"Governors","GovernorType"},
 Belief={"Beliefs","BeliefType"}}
local function legal(value,source)
    return {status=value==nil and "unknown" or (flag(value) and "legal" or "illegal"),source=source}
end
local sixYield={}
for _,yieldType in ipairs(GSVCore.YIELDS) do sixYield[yieldType]=true end
local function exactRuleFields(row,required)
    if type(row)~="table" then return false end
    for key,value in pairs(row) do
        if not required[key] then
            if (key~="Index" and key~="Hash") or not GSVCore.Finite(value) then
                return false
            end
        end
    end
    for key in pairs(required) do if row[key]==nil then return false end end
    return true
end
-- @supports-table Building_TourismBombs_XP2
-- @supports-table Building_YieldDistrictCopies
local function buildingBaseRules(preview,buildingType)
    local bombs=GSVCore.Rows(rules,"Building_TourismBombs_XP2","BuildingType",buildingType)
    if #bombs>0 then
        preview.tourismBombRuleStatus="rule_rows_incomplete"
        preview.tourismBombActual="unknown"
        local row=bombs[1]
        local value=row and row.TourismBombValue
        if #bombs==1 and exactRuleFields(row,{BuildingType=true,TourismBombValue=true})
            and row.BuildingType==buildingType and GSVCore.Finite(value)
            and value==math.floor(value) and value>=0 then
            preview.tourismBombRule={source="Building_TourismBombs_XP2",
                buildingType=buildingType,baseValue=value,status="base_rule_not_settled"}
            preview.tourismBombRuleStatus="base_rule_only"
        end
    end
    local copies=GSVCore.Rows(rules,"Building_YieldDistrictCopies","BuildingType",buildingType)
    if #copies>0 then
        preview.districtYieldCopyStatus="rule_rows_incomplete"
        preview.districtYieldCopyActual="unknown"
        local rows,seen={},{}
        local valid=true
        for _,row in ipairs(copies) do
            local old,new=row.OldYieldType,row.NewYieldType
            local identity=tostring(old)..":"..tostring(new)
            if not exactRuleFields(row,{BuildingType=true,OldYieldType=true,NewYieldType=true})
                or row.BuildingType~=buildingType or not sixYield[old]
                or not sixYield[new] or seen[identity] then
                valid=false;break
            end
            seen[identity]=true
            rows[#rows+1]={source="Building_YieldDistrictCopies",
                buildingType=buildingType,oldYieldType=old,newYieldType=new,
                status="mapping_only_unmodified_base_unknown"}
        end
        if valid then
            preview.districtYieldCopyRules=rows
            preview.districtYieldCopyStatus="base_mapping_only"
        end
    end
end
local function quoteProduction(city,row,kind)
    local queue=call(city,"GetBuildQueue")
    local method=kind=="District" and "GetDistrictCost" or kind=="Project" and "GetProjectCost" or "GetBuildingCost"
    local progressMethod=kind=="District" and "GetDistrictProgress" or kind=="Project" and "GetProjectProgress" or "GetBuildingProgress"
    local cost,progress=call(queue,method,row.Index),call(queue,progressMethod,row.Index)
    local turns=call(queue,"GetTurnsLeft",row.BuildingType or row.DistrictType or row.ProjectType)
    local out={costs={},preview={validation="not_runtime_verified",source="official_ui"},
        legality=legal(call(queue,"CanProduce",row.Hash,false,true),"BuildQueue.CanProduce"),
        completionTurns=type(turns)=="number" and turns>=0 and turns or nil,parameters={}}
    out.productionCost=cost;out.productionProgress=progress
    if GSVCore.Finite(cost) and GSVCore.Finite(progress) and cost>=0 and progress>=0 then
        out.costs.YIELD_PRODUCTION=math.max(0,cost-progress)
    end
    if kind=="Building" or kind=="Wonder" or kind=="District" then
        local gold=call(city,"GetGold")
        out.preview.purchaseQuotes={}
        for _,yieldType in ipairs({"YIELD_GOLD","YIELD_FAITH"}) do
            local yieldRow=GameInfo.Yields and GameInfo.Yields[yieldType]
            local quote=yieldRow and call(gold,"GetPurchaseCost",yieldRow.Index,row.Hash)
            if GSVCore.Finite(quote) and quote>0 then out.preview.purchaseQuotes[yieldType]=quote end
        end
    end
    if kind=="Building" or kind=="Wonder" then
        out.preview.buildingYields={}
        local power=call(city,"GetPower")
        local xp=GameInfo.Buildings_XP2 and GameInfo.Buildings_XP2[row.BuildingType]
        local requiredPower=xp and xp.RequiredPower
        local needed=requiredPower==nil and 0 or tonumber(requiredPower)
        if not GSVCore.Finite(needed) or needed<0 then needed=nil end
        local free,temporary,required=call(power,"GetFreePower"),call(power,"GetTemporaryPower"),call(power,"GetRequiredPower")
        local poweredAfter
        if needed~=nil and GSVCore.Finite(free) and GSVCore.Finite(temporary)
            and GSVCore.Finite(required) then
            poweredAfter=free+temporary>=required+needed
            out.preview.poweredAfter=poweredAfter
            out.preview.powerAssessment="current_supply_only"
        else out.preview.powerAssessment=needed==nil and "invalid_required_power_rule" or "unknown" end
        for _,y in ipairs(rules.Yields) do
            if poweredAfter~=nil then
                out.preview.buildingYields[y.YieldType]=call(city,"GetBuildingPotentialYield",row.Hash,y.YieldType,poweredAfter)
            else out.preview.buildingYields[y.YieldType]=call(city,"GetBuildingPotentialYield",row.Hash,y.YieldType) end
        end
        out.preview.includesModifiers="unknown"
        buildingBaseRules(out.preview,row.BuildingType)
    end
    return out
end
local function visibleRoute(snapshot,city,dest,path)
    if type(path)~="table" or #path<2 or #path>256 or city.plotID==nil or path[1]~=city.plotID then return end
    local previous,water=nil,0
    for i=1,#path do
        local p=snapshot.plots[path[i]]
        if not p or p.id~=path[i] or p.visible~=true then return end
        if previous then
            local adjacent=false
            for _,id in ipairs(previous.neighbors or {}) do if id==p.id then adjacent=true;break end end
            if not adjacent then return end
        end
        if i>1 and i<#path then
            if type(p.water)~="boolean" then return end
            if p.water then water=water+1 end
        end
        previous=p
    end
    if previous.cityCenterOwner~=dest.owner or previous.cityCenterID~=dest.id then return end
    return {edges=#path-1,water=water}
end
local function add(out,candidate)
    if #out>=MAX_CANDIDATES then return false end
    candidate.legality=candidate.legality or legal(nil,"unavailable")
    out[#out+1]=candidate
    return true
end
local function candidateLimit()
    return {code="CANDIDATE_LIMIT_EXCEEDED",message="Candidate catalogue exceeds the bounded limit"}
end
local function ownedUnit(player,unitID)
    if type(unitID)~="number" or unitID~=math.floor(unitID) then return nil end
    return call(call(player,"GetUnits"),"FindID",unitID)
end
local function routeYield(manager,player,originOwner,originID,destinationOwner,destinationID,yieldIndex,atOrigin)
    local side=atOrigin and "Origin" or "Destination"
    local route=call(manager,"Calculate"..side.."YieldFromPotentialRoute",
        originOwner,originID,destinationOwner,destinationID,yieldIndex)
    local path=call(manager,"Calculate"..side.."YieldFromPath",
        originOwner,originID,destinationOwner,destinationID,yieldIndex)
    local modifier=call(manager,"Calculate"..side.."YieldFromModifiers",
        originOwner,originID,destinationOwner,destinationID,yieldIndex,-1)
    local multiplier=1
    if originOwner~=destinationOwner then
        local beneficiary=atOrigin and player or (Players and Players[destinationOwner])
        multiplier=call(call(beneficiary,"GetTrade"),"GetInternationalYieldModifier",yieldIndex)
    end
    local components={route=route,path=path,modifier=modifier,multiplier=multiplier}
    if GSVCore.Finite(route) and GSVCore.Finite(path) and GSVCore.Finite(modifier)
        and GSVCore.Finite(multiplier) then
        return (route+path+modifier)*multiplier,components
    end
    return nil,components
end
function R.Candidates(snapshot,kind,subject)
    local owner=snapshot.playerID
    local scoped,scopeError=playerScope(owner)
    if not scoped then return nil,scopeError end
    local player=Players and Players[owner]
    if not player then return nil,{code="UNKNOWN_PLAYER",message="Player disappeared"} end
    local params=type(subject)=="table" and subject or {cityID=subject}
    local cityID=params.cityID
    local city=cityID~=nil and ownCity(owner,cityID)
    if cityID~=nil and not city then return nil,{code="UNKNOWN_CITY",message="City is not owned by this player"} end
    local out={}
    local catalogReason
    local spec=CATALOG[kind]
    if spec then
        for _,row in ipairs(rules[spec[1]] or {}) do
            local key=row[spec[2]]
            local skip=(kind=="Building" and flag(row.IsWonder)) or (kind=="Wonder" and not flag(row.IsWonder))
                or (kind=="Governor" and flag(row.BaseAbility))
            if not skip then
                local c={kind=kind,key=key,cityID=cityID,plotID=params.plotID,parameters={},costs={}}
                if kind=="Building" or kind=="Wonder" or kind=="District" or kind=="Project" then
                    if city then
                        for k,v in pairs(quoteProduction(city,row,kind)) do c[k]=v end
                        if kind=="Project" then
                            -- These are database base points. Progression, game speed,
                            -- completion timing and active modifiers still determine
                            -- the points actually awarded by the engine.
                            local pointRows=GSVCore.Rows(rules,"Project_GreatPersonPoints","ProjectType",key)
                            if #pointRows>0 then
                                c.preview.projectGreatPersonPointRules={}
                                c.preview.projectGreatPersonPointsStatus="base_rules_only"
                                c.preview.actualGreatPersonPoints="unknown"
                                for _,rule in ipairs(pointRows) do
                                    local points=tonumber(rule.Points)
                                    local progression=tonumber(rule.PointProgressionParam1)
                                    local valid=type(rule.GreatPersonClassType)=="string"
                                        and rule.GreatPersonClassType~=""
                                        and GSVCore.Finite(points)
                                        and type(rule.PointProgressionModel)=="string"
                                        and rule.PointProgressionModel~=""
                                        and GSVCore.Finite(progression)
                                    if not valid then c.preview.projectGreatPersonPointsStatus="rule_rows_incomplete" end
                                    c.preview.projectGreatPersonPointRules[#c.preview.projectGreatPersonPointRules+1]={
                                        greatPersonClassType=rule.GreatPersonClassType,
                                        basePoints=GSVCore.Finite(points) and points or nil,
                                        progressionModel=rule.PointProgressionModel,
                                        progressionParam1=GSVCore.Finite(progression) and progression or nil,
                                        ruleStatus=valid and "base_only" or "invalid_rule_row"}
                                end
                            end
                            local consumed=GSVCore.Rows(rules,"Project_BuildingCosts","ProjectType",key)
                            if #consumed>0 then
                                local observed=snapshot.cities[cityID]
                                local active,unread={},false
                                c.preview.consumedBuildingOptions={}
                                for _,rule in ipairs(consumed) do
                                    local building=rule.ConsumedBuildingType
                                    c.preview.consumedBuildingOptions[#c.preview.consumedBuildingOptions+1]=building
                                    if type(building)~="string" or not observed or not observed.buildings then
                                        unread=true
                                    elseif observed.buildings[building]==true then
                                        active[#active+1]=building
                                    elseif observed.buildings[building]~=false then
                                        unread=true
                                    end
                                end
                                if #active==1 and not unread then
                                    c.preview.consumedBuilding=active[1]
                                    c.costs.buildingConsumption={[active[1]]=1}
                                elseif #active==0 and not unread and observed.buildingsComplete==true then
                                    if c.legality.status=="legal" then
                                        c.preview.consumedBuildingReadState="conflicts_with_CanProduce"
                                        c.legality=legal(nil,"project_consumed_building_state_conflict")
                                    else
                                        c.legality=legal(false,"project_consumed_building_not_owned")
                                    end
                                elseif c.legality.status~="illegal" then
                                    c.legality=legal(nil,"project_consumed_building_ambiguous")
                                end
                            end
                        end
                        if kind=="Building" and snapshot.cities[cityID]
                            and snapshot.cities[cityID].buildingPillaged[key]==true then c.parameters.repair=true end
                        if kind=="Wonder" and params.plotID~=nil and (tonumber(row.RegionalRange) or 0)>0 then
                            local p=snapshot.plots[params.plotID]
                            if p and p.visible and p.owner==owner and p.cityID==cityID then
                                c.preview.cityDistances={}
                                for id,target in pairs(snapshot.cities) do
                                    local d=static(Map,"GetPlotDistance",p.x,p.y,target.x,target.y)
                                    if GSVCore.Finite(d) and d>=0 and d==math.floor(d) then
                                        c.preview.cityDistances[tostring(id)]=d
                                    end
                                end
                            end
                        end
                        if kind=="District" and params.plotID~=nil then
                            local known=snapshot.plots[params.plotID]
                            if known and known.visible then
                                local plot=static(Map,"GetPlotByIndex",params.plotID)
                                local placement=call(plot,"CanHaveDistrict",row.Index,owner,cityID)
                                if placement==false or placement==0 then c.legality=legal(false,"Plot.CanHaveDistrict")
                                elseif c.legality.status=="legal" then c.legality=legal(placement,"Plot.CanHaveDistrict+CanProduce") end
                                c.preview.adjacency={}
                                for _,y in ipairs(rules.Yields) do c.preview.adjacency[y.YieldType]=call(plot,"GetAdjacencyYield",owner,cityID,row.Index,y.Index) end
                            else c.legality=legal(nil,"plot_not_visible") end
                        elseif kind=="District" or kind=="Wonder" then c.legality=legal(nil,"placement_required") end
                    end
                elseif kind=="Technology" or kind=="Civic" then
                    local quote=(snapshot.player.researchQuotes or {})[c.key] or {}
                    c.legality=legal(quote.allowed,"official_research_query")
                    if quote.allowed and quote.cost and quote.progress then
                        c.costs[kind=="Technology" and "YIELD_SCIENCE" or "YIELD_CULTURE"]=math.max(0,quote.cost-quote.progress)
                        c.preview={researchCost=quote.cost,researchProgress=quote.progress}
                    end
                elseif kind=="Policy" then
                    local access=(snapshot.player.policyAccess or {})[key] or {}
                    local unlocked,obsolete=access.unlocked,access.obsolete
                    c.parameters.slotID=params.slotID
                    c.parameters.replaces=params.replaces
                    if unlocked==false or obsolete==true then c.legality=legal(false,"policy_unlock_or_obsolete")
                    else c.legality=legal(nil,"slot_and_change_cost_require_validation") end
                    if type(params.replaces)=="string" and params.replaces~="" then
                        local active=snapshot.player.policies[params.replaces]==true
                        if not active then
                            for _,slot in ipairs(snapshot.player.policySlots or {}) do
                                if slot.policy==params.replaces then active=true;break end
                            end
                        end
                        if active then c.parameters.replacementActivity="active"
                        elseif snapshot.player.policySlotsComplete==true then
                            c.parameters.replacementActivity="inactive"
                            c.legality=legal(false,"replacement_not_active")
                        else c.parameters.replacementActivity="unknown" end
                    end
                elseif kind=="Government" then
                    local unlocked=call(call(player,"GetCulture"),"IsGovernmentUnlocked",row.Hash)
                    c.legality=legal(unlocked==false and false or nil,"government_change_requirements_unverified")
                    c.parameters.replaces=params.replaces
                    if type(params.replaces)=="string" and params.replaces~="" then
                        if snapshot.player.government==params.replaces then
                            c.parameters.replacementActivity="active"
                        elseif snapshot.player.governmentReadComplete==true then
                            c.parameters.replacementActivity="inactive"
                            c.legality=legal(false,"replacement_not_active")
                        else c.parameters.replacementActivity="unknown" end
                    end
                elseif kind=="Improvement" then
                    local p=params.plotID and snapshot.plots[params.plotID]
                    c.parameters.unitID=params.unitID
                    if not p or not p.visible then c.legality=legal(nil,"plot_not_visible")
                    elseif p.owner~=owner then c.legality=legal(nil,"outside_owned_plot_requires_rule_check")
                    else
                        local plot=static(Map,"GetPlotByIndex",params.plotID)
                        local placement=static(ImprovementBuilder,"CanHaveImprovement",plot,row.Index,call(player,"GetTeam"))
                        -- Placement is not sufficient: unit, charge, unlock and action checks differ.
                        c.parameters.placementAllowed=placement
                        if placement==false then c.legality=legal(false,"ImprovementBuilder.CanHaveImprovement")
                        else c.legality=legal(nil,"worker_operation_not_validated") end
                    end
                    local unit=ownedUnit(player,params.unitID)
                    if unit and p and p.visible then
                        local x,y=call(unit,"GetX"),call(unit,"GetY")
                        local atPlot=GSVCore.Finite(x) and GSVCore.Finite(y)
                            and x==p.x and y==p.y
                        c.parameters.unitAtPlot=atPlot
                        local charges,moves=call(unit,"GetBuildCharges"),call(unit,"GetMovesRemaining")
                        if GSVCore.Finite(charges) and charges>=0 then
                            c.parameters.builderChargesRemaining=charges
                            if charges>=1 then c.costs.BUILDER_CHARGES=1 end
                        end
                        if GSVCore.Finite(moves) and moves>=0 then c.parameters.movesRemaining=moves end
                        local op=UnitOperationTypes and UnitOperationTypes.BUILD_IMPROVEMENT
                        local px=UnitOperationTypes and UnitOperationTypes.PARAM_X
                        local py=UnitOperationTypes and UnitOperationTypes.PARAM_Y
                        local pi=UnitOperationTypes and UnitOperationTypes.PARAM_IMPROVEMENT_TYPE
                        if atPlot and op and px and py and pi and row.Hash then
                            local args={[px]=x,[py]=y,[pi]=row.Hash}
                            local allowed=static(UnitManager,"CanStartOperation",unit,op,nil,args,true)
                            c.parameters.unitOperationAllowed=allowed
                            if allowed==false then
                                c.legality=legal(false,"UnitManager.CanStartOperation.BUILD_IMPROVEMENT")
                            elseif allowed==true and c.parameters.placementAllowed~=false
                                and GSVCore.Finite(charges) and charges>=1
                                and GSVCore.Finite(moves) and moves>0 then
                                c.legality=legal(true,"unit_operation_charges_and_moves")
                            else
                                c.legality=legal(nil,"unit_operation_or_resource_state_unverified")
                            end
                        end
                    end
                elseif kind=="Belief" then
                    c.parameters.beliefClass=row.BeliefClassType
                    c.legality=legal(nil,"belief_availability_unverified")
                elseif kind=="Governor" then
                    c.parameters.governorType=row.GovernorType;c.parameters.assignmentCityID=cityID
                    c.costs.GOVERNOR_TITLE=1
                    c.legality=legal(nil,"governor_prerequisites_and_assignment_unverified")
                elseif kind=="GovernorAppointment" then
                    c.parameters.governorType=row.GovernorType;c.parameters.assignmentCityID=cityID
                    c.costs.GOVERNOR_TITLE=1
                    local base,count=nil,0
                    for _,set in ipairs(rules.GovernorPromotionSets or {}) do
                        if set.GovernorType==row.GovernorType then
                            local promotion=GameInfo.GovernorPromotions and GameInfo.GovernorPromotions[set.GovernorPromotion]
                            if promotion and flag(promotion.BaseAbility) then base=set.GovernorPromotion;count=count+1 end
                        end
                    end
                    if count==1 then c.parameters.basePromotion=base end
                    local governors=call(player,"GetGovernors")
                    local held=call(governors,"HasGovernor",row.Hash)
                    local ever=call(governors,"CanEverAppointGovernor",row.Hash)
                    local can=call(governors,"CanAppoint")
                    if held==true or ever==false or can==false then
                        c.legality=legal(false,"governor_appointment_query")
                    else c.legality=legal(nil,"governor_appointment_and_assignment_unverified") end
                end
                local expanded=false
                if kind=="Policy" and c.legality.status~="illegal" then
                    local slots,active=GSVCore.PolicySlots(rules,snapshot.player,row)
                    if active then c.legality=legal(false,"policy_already_active")
                    elseif slots then
                        for _,slot in ipairs(slots) do
                            if (params.slotID==nil or slot.slotID==params.slotID)
                                and (params.replaces==nil or params.replaces==slot.replaces) then
                                local option=GSVCore.Copy(c)
                                option.parameters=slot
                                if slot.replaces then option.parameters.replacementActivity="active" end
                                if not add(out,option) then return nil,candidateLimit() end
                                expanded=true
                            end
                        end
                        if not expanded then c.legality=legal(false,"no_compatible_single_slot") end
                    end
                end
                if not expanded and not add(out,c) then return nil,candidateLimit() end
            end
        end
    elseif kind=="Population" then
        if not city then return nil,{code="CITY_REQUIRED",message="Population needs a city"} end
        for plotID,plot in pairs(snapshot.plots) do
            if plot.visible and plot.cityID==cityID and plot.district==false then
                if not add(out,{kind=kind,key="ASSIGN_CITIZEN",cityID=cityID,plotID=plotID,
                    parameters={fromPlotID=params.fromPlotID,toPlotID=plotID},
                    legality=legal(nil,"citizen_slot_capacity_unverified")}) then
                    return nil,candidateLimit()
                end
            end
        end
        local observed=snapshot.cities and snapshot.cities[cityID]
        for _,instance in ipairs(observed and observed.districtInstances or {}) do
            if instance.plotID~=nil and instance.complete==true then
                local district=GSVCore.Row(rules,"Districts","DistrictType",instance.key)
                local districtYieldRows=GSVCore.Rows(rules,"District_CitizenYieldChanges",
                    "DistrictType",instance.key)
                local districtPointRows=GSVCore.Rows(rules,"District_CitizenGreatPersonPoints",
                    "DistrictType",instance.key)
                local function slotCount(raw)
                    if raw==nil then return 0 end
                    local n=tonumber(raw)
                    if GSVCore.Finite(n) and n>=0 and n==math.floor(n) then return n end
                end
                local staticCapacity=district and slotCount(district.CitizenSlots) or nil
                local capacityStatus=instance.specialistBuildingsComplete and staticCapacity~=nil
                    and "static_rules_only" or "building_location_unavailable"
                if district and staticCapacity==nil then capacityStatus="district_slot_rule_invalid" end
                local ruleStatus=instance.specialistBuildingsComplete
                    and "static_components_only" or "building_location_unavailable"
                if not instance.specialistBuildingsComplete then staticCapacity=nil end
                local yields,personPoints={},{}
                local function accumulate(rows,amount,field,target)
                    for _,row in ipairs(rows) do
                        local n=tonumber(row[amount])
                        if GSVCore.Finite(n) and type(row[field])=="string" then
                            GSVCore.Add(target,row[field],n)
                        else ruleStatus="rule_rows_incomplete" end
                    end
                end
                accumulate(districtYieldRows,"YieldChange","YieldType",yields)
                accumulate(districtPointRows,"PointsPerTurn","GreatPersonClassType",personPoints)
                for _,buildingKey in ipairs(instance.specialistBuildings or {}) do
                    local building=GSVCore.Row(rules,"Buildings","BuildingType",buildingKey)
                    if not building then
                        staticCapacity=nil;capacityStatus="building_rule_unavailable"
                        ruleStatus="rule_rows_incomplete"
                    else
                        local slots=slotCount(building.CitizenSlots)
                        if slots==nil then
                            staticCapacity=nil;capacityStatus="building_slot_rule_invalid"
                        elseif staticCapacity~=nil then staticCapacity=staticCapacity+slots end
                        accumulate(GSVCore.Rows(rules,"Building_CitizenYieldChanges",
                            "BuildingType",buildingKey),"YieldChange","YieldType",yields)
                        if observed.buildingPillaged and observed.buildingPillaged[buildingKey]~=false then
                            if capacityStatus=="static_rules_only" then
                                capacityStatus="building_pillage_unverified"
                            end
                            if ruleStatus=="static_components_only" then
                                ruleStatus="building_pillage_effect_unverified"
                            end
                        end
                    end
                end
                local relevant=#districtYieldRows>0 or #districtPointRows>0
                    or staticCapacity~=nil and staticCapacity>0
                    or capacityStatus=="district_slot_rule_invalid"
                    or capacityStatus=="building_slot_rule_invalid"
                    or GSVCore.Finite(instance.specialistWorkers) and instance.specialistWorkers>0
                if relevant then
                    if instance.pillaged~=false and capacityStatus=="static_rules_only" then
                        capacityStatus="district_pillage_unverified"
                    end
                    local candidate={kind=kind,key="ASSIGN_SPECIALIST",cityID=cityID,
                        plotID=instance.plotID,
                        parameters={fromPlotID=params.fromPlotID,toDistrictPlotID=instance.plotID,
                            districtType=instance.key,occupiedSpecialists=instance.specialistWorkers,
                            staticCapacity=staticCapacity,capacityStatus=capacityStatus},
                        preview={source="official_rules_and_ui",validation="not_runtime_verified",
                            ruleYields=yields,ruleGreatPersonPoints=personPoints,ruleStatus=ruleStatus},
                        legality=legal(nil,"specialist_assignment_operation_unverified")}
                    if instance.pillaged~=false then
                        candidate.preview.districtPillageStatus=instance.pillaged==true
                            and "pillaged" or "unknown"
                    end
                    if not add(out,candidate) then return nil,candidateLimit() end
                end
            end
        end
    elseif kind=="FeatureRemoval" or kind=="ResourceHarvest" then
        local plotID=params.plotID
        local observed=plotID and snapshot.plots[plotID]
        if not observed or observed.visible~=true then
            return nil,{code="VISIBLE_PLOT_REQUIRED",message="A currently visible plot is required"}
        end
        local ruleKey=kind=="FeatureRemoval" and observed.feature or observed.resource
        local sourceTable=kind=="FeatureRemoval" and "Feature_Removes" or "Resource_Harvests"
        local sourceField=kind=="FeatureRemoval" and "FeatureType" or "ResourceType"
        local operationName=kind=="FeatureRemoval" and "UNITOPERATION_REMOVE_FEATURE"
            or "UNITOPERATION_HARVEST_RESOURCE"
        local rows=type(ruleKey)=="string" and GSVCore.Rows(rules,sourceTable,sourceField,ruleKey) or {}
        if #rows>0 then
            local base,complete,baseRows={},true,{}
            for _,row in ipairs(rows) do
                local n=tonumber(kind=="FeatureRemoval" and row.Yield or row.Amount)
                local prerequisite=row.PrereqTech
                local unlocked=prerequisite==nil and true
                    or snapshot.knownTechs and snapshot.knownTechs[prerequisite]
                local state=unlocked==true and "eligible" or unlocked==false and "ineligible" or "unknown"
                baseRows[#baseRows+1]={yieldType=row.YieldType,baseAmount=n,
                    prereqTech=prerequisite,prerequisiteStatus=state}
                if type(row.YieldType)=="string" and GSVCore.Finite(n) and unlocked==true then
                    GSVCore.Add(base,row.YieldType,n)
                elseif unlocked~=false then complete=false end
            end
            local candidate={kind=kind,key=ruleKey,ruleKey=ruleKey,cityID=observed.cityID,
                plotID=plotID,parameters={unitID=params.unitID,operationType=operationName},costs={},
                legality=legal(nil,"unit_operation_not_checked"),
                preview={source="official_rules_and_ui",validation="not_runtime_verified",
                    baseOneTimeYields=base,baseRuleRows=baseRows,
                    baseRuleComplete=complete,
                    actualOneTimeYields="unknown"}}
            local unit=ownedUnit(player,params.unitID)
            if unit then
                local x,y=call(unit,"GetX"),call(unit,"GetY")
                local atPlot=GSVCore.Finite(x) and GSVCore.Finite(y)
                    and x==observed.x and y==observed.y
                candidate.parameters.unitAtPlot=atPlot
                local charges,moves=call(unit,"GetBuildCharges"),call(unit,"GetMovesRemaining")
                if GSVCore.Finite(charges) and charges>=0 then
                    candidate.parameters.builderChargesRemaining=charges
                    if charges>=1 then candidate.costs.BUILDER_CHARGES=1 end
                end
                if GSVCore.Finite(moves) and moves>=0 then candidate.parameters.movesRemaining=moves end
                local operation=UnitOperationTypes and UnitOperationTypes[
                    kind=="FeatureRemoval" and "REMOVE_FEATURE" or "HARVEST_RESOURCE"]
                if operation==nil then
                    local row=GSVCore.Row(rules,"UnitOperations","OperationType",operationName)
                    operation=row and row.Hash
                end
                local resultType=OperationResultsTypes and OperationResultsTypes.NO_TARGETS
                if atPlot and GSVCore.Finite(operation) and GSVCore.Finite(resultType) then
                    local allowed=static(UnitManager,"CanStartOperation",unit,operation,nil,false,resultType)
                    candidate.parameters.unitOperationAllowed=allowed
                    if allowed==false then
                        candidate.legality=legal(false,"UnitManager.CanStartOperation")
                    elseif allowed==true and GSVCore.Finite(charges) and charges>=1
                        and GSVCore.Finite(moves) and moves>0 then
                        candidate.legality=legal(true,"unit_operation_charges_and_moves")
                    end
                end
            end
            if not add(out,candidate) then return nil,candidateLimit() end
        end
    elseif kind=="Settlement" then
        local unit=ownedUnit(player,params.unitID)
        local sites=snapshot.plots
        if params.plotID~=nil then
            if type(params.plotID)~="number" or params.plotID<0
                or params.plotID~=math.floor(params.plotID) then
                return nil,{code="INVALID_PLOT_ID",message="Settlement plot ID must be a nonnegative integer"}
            end
            local selected=snapshot.plots[params.plotID]
            if not selected or selected.visible~=true then
                return nil,{code="VISIBLE_PLOT_REQUIRED",message="A currently visible settlement plot is required"}
            end
            sites={[params.plotID]=selected}
        end
        for plotID,plot in pairs(sites) do
            if plot.visible and not plot.water and not plot.mountain then
                local place=legal(nil,"settler_unit_or_future_position_unavailable")
                if unit and call(unit,"GetX")==plot.x and call(unit,"GetY")==plot.y then
                    local operation=UnitOperationTypes and UnitOperationTypes.FOUND_CITY
                    local results=OperationResultsTypes and OperationResultsTypes.ALL
                    if operation then
                        place=legal(static(UnitManager,"CanStartOperation",unit,operation,nil,false,results),
                            "UnitManager.CanStartOperation.FOUND_CITY")
                    end
                end
                if not add(out,{kind=kind,key="FOUND_CITY",plotID=plotID,
                    parameters={unitID=params.unitID},legality=place,
                    preview={validation="not_runtime_verified",settlementYields="unknown"}}) then
                    return nil,candidateLimit()
                end
            end
        end
    elseif kind=="TradeRoute" then
        if not city then return nil,{code="CITY_REQUIRED",message="TradeRoute needs an origin city"} end
        local manager=static(Game,"GetTradeManager")
        local destinations,seen={},{}
        local function destination(destinationOwner,destinationID,x,y)
            if type(destinationOwner)~="number" or type(destinationID)~="number" then return end
            local id=tostring(destinationOwner)..":"..tostring(destinationID)
            if seen[id] or (destinationOwner==owner and destinationID==cityID) then return end
            seen[id]=true
            destinations[#destinations+1]={owner=destinationOwner,id=destinationID,x=x,y=y}
        end
        for _,owned in pairs(snapshot.cities) do
            destination(owner,owned.id,owned.x,owned.y)
        end
        -- Only a currently visible city-center plot authorizes a foreign city
        -- ID. The official chooser iterates every city, which is too broad for
        -- a decision-player information boundary.
        for _,plot in pairs(snapshot.plots) do
            if plot.visible and plot.cityCenterOwner~=nil and plot.cityCenterID~=nil then
                destination(plot.cityCenterOwner,plot.cityCenterID,plot.x,plot.y)
            end
        end
        local unit=ownedUnit(player,params.unitID)
        for _,dest in ipairs(destinations) do
            local path=call(manager,"GetTradeRoutePath",owner,cityID,dest.owner,dest.id)
            if path==nil or (type(path)=="table" and next(path)~=nil) then
                local c={kind=kind,key="ROUTE:"..dest.owner..":"..dest.id,cityID=cityID,
                    parameters={destinationOwner=dest.owner,destinationCityID=dest.id,unitID=params.unitID},
                    legality=legal(nil,"trader_or_route_path_unverified"),
                    preview={source="official_ui",validation="not_runtime_verified",originYields={},originComponents={}}}
                local origin=snapshot.cities[cityID]
                local ownDestination=dest.owner==owner and snapshot.cities[dest.id] or nil
                c.preview.districtTradeRouteRules={source="District_TradeRouteYields",
                    rowCount=#(rules.District_TradeRouteYields or {}),
                    branch=dest.owner==owner and "domestic" or "international",
                    originDistrictsComplete=origin and origin.districtsComplete==true or false,
                    destinationDistrictsComplete=ownDestination and ownDestination.districtsComplete==true or false,
                    status=dest.owner==owner and "base_rule_potential_not_settled"
                        or "foreign_district_state_unknown"}
                local allowed=call(manager,"CanStartRoute",owner,cityID,dest.owner,dest.id)
                c.parameters.routeAllowed=allowed
                if allowed==false then c.legality=legal(false,"TradeManager.CanStartRoute") end
                if path==nil then c.preview.routePath="unknown" else c.preview.routePath="available" end
                if origin then c.preview.visiblePath=visibleRoute(snapshot,origin,dest,path) end
                if unit and UnitOperationTypes and UnitOperationTypes.MAKE_TRADE_ROUTE then
                    local args={}
                    args[UnitOperationTypes.PARAM_X0]=dest.x
                    args[UnitOperationTypes.PARAM_Y0]=dest.y
                    args[UnitOperationTypes.PARAM_X1]=call(unit,"GetX")
                    args[UnitOperationTypes.PARAM_Y1]=call(unit,"GetY")
                    local operation=static(UnitManager,"CanStartOperation",unit,
                        UnitOperationTypes.MAKE_TRADE_ROUTE,nil,args)
                    c.parameters.unitOperationAllowed=operation
                    if operation==false then c.legality=legal(false,"UnitManager.CanStartOperation.MAKE_TRADE_ROUTE")
                    elseif operation==true and allowed==true and path~=nil then
                        c.legality=legal(true,"unit_operation_and_trade_path")
                    end
                end
                for _,y in ipairs(rules.Yields) do
                    local total,parts=routeYield(manager,player,owner,cityID,dest.owner,dest.id,y.Index,true)
                    c.preview.originYields[y.YieldType]=total
                    c.preview.originComponents[y.YieldType]=parts
                end
                if dest.owner==owner then
                    c.preview.destinationYields={}
                    for _,y in ipairs(rules.Yields) do
                        c.preview.destinationYields[y.YieldType]=routeYield(manager,player,
                            owner,cityID,dest.owner,dest.id,y.Index,false)
                    end
                end
                if not add(out,c) then return nil,candidateLimit() end
            end
        end
    elseif kind=="Envoy" then
        for _,minor in ipairs(snapshot.player.metMinors or {}) do
            if not add(out,{kind=kind,key=tostring(minor.id),
                parameters={minorPlayerID=minor.id},baseline=GSVCore.Copy(minor.baseline),
                costs={ENVOY=1},legality=legal(minor.canGive,"Influence.CanGiveTokensToPlayer")}) then
                return nil,candidateLimit()
            end
        end
    elseif kind=="GreatPerson" then
        local people=static(Game,"GetGreatPeople")
        local timeline=call(people,"GetTimeline")
        if type(timeline)~="table" then catalogReason="great_person_timeline_unavailable"
        else
            local modes={{name="RECRUIT",method="CanRecruitPerson",
                    capability="CAPABILITY_GREAT_PEOPLE_CAN_RECRUIT"},
                {name="GOLD",method="CanPatronizePerson",yieldType="YIELD_GOLD",
                    capability="CAPABILITY_GREAT_PEOPLE_RECRUIT_WITH_GOLD"},
                {name="FAITH",method="CanPatronizePerson",yieldType="YIELD_FAITH",
                    capability="CAPABILITY_GREAT_PEOPLE_RECRUIT_WITH_FAITH"}}
            for _,entry in ipairs(timeline) do
                if type(entry)=="table" and type(entry.Individual)=="number" and entry.Claimant==nil then
                    local person=GameInfo.GreatPersonIndividuals and GameInfo.GreatPersonIndividuals[entry.Individual]
                    if person and type(person.GreatPersonIndividualType)=="string" then
                        for _,mode in ipairs(modes) do
                            if not mode.capability or flag(static(GameCapabilities,"HasCapability",mode.capability)) then
                                local yieldIndex=mode.yieldType and GameInfo.Yields
                                    and GameInfo.Yields[mode.yieldType] and GameInfo.Yields[mode.yieldType].Index
                                local permitted=mode.yieldType and yieldIndex~=nil and
                                    call(people,mode.method,owner,entry.Individual,yieldIndex)
                                    or not mode.yieldType and call(people,mode.method,owner,entry.Individual)
                                local c={kind=kind,key=person.GreatPersonIndividualType..":"..mode.name,
                                    ruleKey=person.GreatPersonIndividualType,
                                    parameters={acquisition=mode.name,individualID=entry.Individual,
                                        classID=entry.Class},costs={},
                                    legality=legal(permitted,"GreatPeople."..mode.method),
                                    preview={source="official_ui",validation="not_runtime_verified"}}
                                if mode.yieldType and yieldIndex~=nil then
                                    local quote=call(people,"GetPatronizeCost",owner,entry.Individual,yieldIndex)
                                    -- The official popup treats one million as
                                    -- an unavailable patronage sentinel.
                                    if GSVCore.Finite(quote) and quote>=0 and quote<1000000 then
                                        c.costs[mode.yieldType]=quote
                                    end
                                elseif mode.name=="RECRUIT" then
                                    if GSVCore.Finite(entry.Cost) and entry.Cost>=0 then
                                        c.preview.recruitPointsCost=entry.Cost
                                    end
                                end
                                if not add(out,c) then return nil,candidateLimit() end
                            end
                        end
                    end
                end
            end
        end
    else return nil,{code="UNKNOWN_CANDIDATE_KIND",message=tostring(kind)} end
    table.sort(out,function(a,b)
        if a.kind=="Policy" and a.key==b.key then
            return (tonumber(a.parameters.slotID) or -1)<(tonumber(b.parameters.slotID) or -1)
        end
        local ak=tostring(a.key or "")..":"..tostring(a.plotID or "")
        local bk=tostring(b.key or "")..":"..tostring(b.plotID or "")
        return ak<bk
    end)
    local unknown=0
    for _,c in ipairs(out) do if c.legality.status=="unknown" then unknown=unknown+1 end end
    return out,{complete=false,status=catalogReason and "catalog_unavailable" or "catalog",
        unknownLegality=unknown,reason=catalogReason,
        message="Catalogue coverage does not certify a complete legal action set"}
end
ExposedMembers.GSVReadV1=R
