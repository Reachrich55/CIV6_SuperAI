-- Independent read-only check of specialist base rules. These amounts are
-- static components, never a claim about the engine's effective city yield.
-- @supports-table Building_CitizenYieldChanges
-- @supports-table District_CitizenYieldChanges
-- @supports-table District_CitizenGreatPersonPoints
GSVSpecialistRules={}
local S,C=GSVSpecialistRules,GSVCore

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
    for _,component in ipairs(components) do
        component.cityID=candidate.cityID
        component.plotID=candidate.plotID
        component.districtType=district.key
    end
    return {status="static_components_only",components=components,
        reason="specialist_dynamic_modifiers_and_settlement_unverified"}
end
