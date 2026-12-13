-- Independent read-only check of specialist base rules. These amounts are
-- static components, never a claim about the engine's effective city yield.
-- @supports-table Building_CitizenYieldChanges
-- @supports-table District_CitizenYieldChanges
-- @supports-table District_CitizenGreatPersonPoints
GSVSpecialistRules={}
local S,C=GSVSpecialistRules,GSVCore
-- When a building changes output per existing worker, apply only to the
-- staffed district. Vacant slots and future reassignments contribute nothing.
function S.BuildingImpact(rules,s,c,building,r,add,previewOverlap)
    local rows=C.Rows(rules,"Building_CitizenYieldChanges","BuildingType",c.key)
    if #rows==0 then return end
    local function unknown(code) C.Issue(r,code,c.key) end
    local city=s.cities[c.cityID]
    if not s.metadata or s.metadata.visibilityScope~="player" or city.owner~=s.playerID
        or city.districtsComplete~=true or (city.buildings or {})[c.key]~=false
        or not building.PrereqDistrict or not rules.DistrictReplaces then
        unknown("specialist_building_context_unknown");return
    end
    local target
    for _,d in ipairs(city.districtInstances or {}) do
        local replace=C.Row(rules,"DistrictReplaces","CivUniqueDistrictType",d.key)
        if d.key==building.PrereqDistrict or replace and replace.ReplacesDistrictType==building.PrereqDistrict then
            if target then unknown("specialist_building_target_ambiguous");return end
            target=d
        end
    end
    local p=target and s.plots and s.plots[target.plotID]
    local count=target and target.specialistWorkers
    if not p or not p.visible or p.owner~=s.playerID or p.cityID~=city.id or p.district~=target.key
        or target.complete~=true or target.pillaged~=false or not C.Finite(count) or count<0
        or count~=math.floor(count) or p.worked~=count then
        unknown("specialist_building_workers_unknown");return
    end
    local allowed,perWorker,total={},{},{}
    for _,k in ipairs(C.YIELDS) do allowed[k]=true end
    for _,row in ipairs(rows) do
        local k=row.YieldType
        if not allowed[k] or perWorker[k] or not C.Finite(row.YieldChange) then
            unknown("specialist_building_rule_ambiguous");return
        end
        perWorker[k]=row.YieldChange
        total[k]=count*row.YieldChange
    end
    r.specialist={status=previewOverlap and "building_preview_overlap" or "current_staff_prediction",
        workers=count,perWorkerChange=perWorker,staffedChange=total,cityID=city.id,plotID=p.id}
    if count==0 then return end
    if previewOverlap then unknown("specialist_building_preview_overlap");return end
    for _,key in ipairs(C.Keys(total)) do
        add(r,"recurring",key,total[key],"Building_CitizenYieldChanges:"..c.key,city.id,p.id)
    end
    unknown("specialist_building_assignment_at_completion_unverified")
end

local function rowAmounts(rows,field,amount,pattern,source,totals,components)
    for _,row in ipairs(rows) do
        local key,n=row[field],row[amount]
        if type(key)~="string" or not key:match(pattern) or not C.Finite(n) then
            return nil,"invalid_rule_row:"..source
        end
        C.Add(totals,key,n)
        components[#components+1]={kind="specialist_base_rule",source=source,
            key=key,amountPerSpecialist=n,scope="target_only_no_source_deduction",
            status="static_component_not_settled"}
    end
    return true
end

-- Use one staffed slot as the opportunity cost. Never subtract district
-- adjacency, building income or the total across all workers.
function S.Origin(rules,s,city,plot)
    if not city or city.owner~=s.playerID or city.id~=plot.cityID or city.districtsComplete~=true
        or not s.metadata or s.metadata.visibilityScope~="player" or plot.district=="DISTRICT_CITY_CENTER"
        or not C.Finite(plot.worked) or plot.worked<1 or plot.worked~=math.floor(plot.worked)
        or type(rules.District_CitizenGreatPersonPoints)~="table" then return end
    local found
    for _,d in ipairs(city.districtInstances or {}) do
        if d.plotID==plot.id then
            if found or d.key~=plot.district or d.complete~=true or d.pillaged~=false
                or d.specialistWorkers~=plot.worked then return end
            found=d
        end
    end
    if not found or #C.Rows(rules,"Districts","DistrictType",plot.district)~=1 then return end
    local yields,points={},{}
    for _,key in ipairs(C.YIELDS) do
        if not plot.yields or not C.Finite(plot.yields[key]) then return end
        yields[key]=plot.yields[key]
    end
    for _,row in ipairs(C.Rows(rules,"District_CitizenGreatPersonPoints","DistrictType",found.key)) do
        local key=row.GreatPersonClassType
        if type(key)~="string" or not key:match("^GREAT_PERSON_CLASS_[A-Z0-9_]+$")
            or points[key]~=nil or not C.Finite(row.PointsPerTurn) then return end
        points[key]=row.PointsPerTurn
    end
    return {plotID=plot.id,cityID=city.id,districtType=found.key,workers=plot.worked,
        perWorker=yields,basePointsPerWorker=points,status="staffed_origin_prediction"}
end

local function sameMap(actual,expected)
    if type(actual)~="table" then return false end
    for key,value in pairs(actual) do
        if type(key)~="string" or not C.Finite(value)
            or not C.Finite(expected[key] or 0) or value~=(expected[key] or 0) then
            return false
        end
    end
    for key,value in pairs(expected) do
        if not C.Finite(value) or value~=(actual[key] or 0) then return false end
    end
    return true
end

-- The candidate is already an issued plain-data copy. Downgrading its preview
-- before the evaluator runs prevents a mismatched base rule from becoming a
-- numeric marginal yield. The UI and Gameplay contexts must agree on rules.
function S.ValidateCandidate(rules,snapshot,candidate)
    if type(candidate)~="table" or candidate.kind~="Population"
        or candidate.key~="ASSIGN_SPECIALIST" then return nil end
    local preview=candidate.preview
    if type(preview)~="table" or preview.ruleStatus~="static_components_only" then return nil end
    local function unknown(reason)
        preview.ruleStatus="rule_rows_incomplete"
        return {status="unknown",reason=reason}
    end
    if type(rules)~="table" or type(rules.District_CitizenYieldChanges)~="table"
        or type(rules.District_CitizenGreatPersonPoints)~="table"
        or type(rules.Building_CitizenYieldChanges)~="table" then
        return unknown("specialist_rule_table_unavailable")
    end
    local city=snapshot.cities and (snapshot.cities[candidate.cityID]
        or snapshot.cities[tostring(candidate.cityID)])
    if type(city)~="table" or type(city.districtInstances)~="table" then
        return unknown("specialist_city_state_unavailable")
    end
    local district
    for _,item in ipairs(city.districtInstances) do
        if item.plotID==candidate.plotID then
            if district then return unknown("specialist_district_ambiguous") end
            district=item
        end
    end
    if not district or district.complete~=true
        or district.specialistBuildingsComplete~=true
        or district.key~=(candidate.parameters or {}).districtType
        or type(district.specialistBuildings)~="table" then
        return unknown("specialist_district_state_unavailable")
    end
    local yields,points,components={}, {}, {}
    local function collect(tableName,field,key,amount,target,pattern)
        return rowAmounts(C.Rows(rules,tableName,field,key),
            amount=="PointsPerTurn" and "GreatPersonClassType" or "YieldType",
            amount,pattern,tableName..":"..key,target,components)
    end
    if not collect("District_CitizenYieldChanges","DistrictType",district.key,
        "YieldChange",yields,"^YIELD_[A-Z0-9_]+$") then
        return unknown("invalid_district_specialist_yield_rule")
    end
    if not collect("District_CitizenGreatPersonPoints","DistrictType",district.key,
        "PointsPerTurn",points,"^GREAT_PERSON_CLASS_[A-Z0-9_]+$") then
        return unknown("invalid_district_specialist_point_rule")
    end
    local seen={}
    for _,building in ipairs(district.specialistBuildings) do
        if type(building)~="string" or not building:match("^BUILDING_[A-Z0-9_]+$")
            or seen[building] then return unknown("specialist_building_list_invalid") end
        seen[building]=true
        if not collect("Building_CitizenYieldChanges","BuildingType",building,
            "YieldChange",yields,"^YIELD_[A-Z0-9_]+$") then
            return unknown("invalid_building_specialist_yield_rule")
        end
    end
    if #components==0 then return unknown("specialist_base_rules_unavailable") end
    if not sameMap(preview.ruleYields,yields)
        or not sameMap(preview.ruleGreatPersonPoints,points) then
        return unknown("specialist_rule_preview_mismatch")
    end
    -- Official PlotToolTip multiplies GetYield by district worker count.
    -- A staffed slot therefore supplies a per-worker observation, not the
    -- district adjacency or the total across all workers.
    preview.observedWorkerYields=nil
    local plot=snapshot.plots and snapshot.plots[candidate.plotID]
    local workers=district.specialistWorkers
    if plot and plot.visible==true and plot.owner==snapshot.playerID and plot.cityID==city.id
        and city.owner==snapshot.playerID and district.pillaged==false
        and plot.district==district.key and snapshot.metadata and snapshot.metadata.visibilityScope=="player"
        and C.Finite(workers) and workers>0 and workers==math.floor(workers) then
        if workers~=plot.worked or workers~=candidate.parameters.occupiedSpecialists then
            return unknown("specialist_worker_count_mismatch")
        end
        local observed={}
        for _,key in ipairs(C.YIELDS) do
            local n=plot.yields and plot.yields[key]
            if not C.Finite(n) then return unknown("specialist_worker_yield_incomplete") end
            observed[key]=n
        end
        preview.observedWorkerYields=observed
    end
    for _,component in ipairs(components) do
        component.cityID=candidate.cityID
        component.plotID=candidate.plotID
        component.districtType=district.key
    end
    return {status="static_components_only",components=components,
        reason="specialist_dynamic_modifiers_and_settlement_unverified"}
end
