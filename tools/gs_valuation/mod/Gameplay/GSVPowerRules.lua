-- Power and fuel table rows describe conditional possibilities, not a settled
-- marginal yield or a known fuel bill. Keep them out of numeric delta.
-- @supports-table Building_YieldChangesBonusWithPower
-- @supports-table Resource_Consumption
GSVPowerRules={}
local P,C=GSVPowerRules,GSVCore
local six={};for _,name in ipairs(C.YIELDS) do six[name]=true end

local function exact(row,keys)
    if type(row)~="table" then return false end
    for key in pairs(row) do if not keys[key] then return false end end
    for key in pairs(keys) do if row[key]==nil then return false end end
    return true
end
local bonusKeys={BuildingType=true,YieldType=true,YieldChange=true}
local consumptionKeys={ResourceType=true,Accumulate=true,PowerProvided=true,
    CO2perkWh=true,BaseExtractionRate=true,ImprovedExtractionRate=true,
    ObsoleteTech=true,StockpileCap=true}
local function resourceID(value)
    return type(value)=="string" and value:match("^RESOURCE_[A-Z0-9_]+$")~=nil
end
local function nonnegative(value)
    return C.Finite(value) and value>=0
end
local function consumption(row)
    if type(row)~="table" then return false end
    for key in pairs(row) do if not consumptionKeys[key] then return false end end
    if not resourceID(row.ResourceType)
        or not (row.Accumulate==true or row.Accumulate==false
            or row.Accumulate==0 or row.Accumulate==1)
        or not nonnegative(row.PowerProvided) or not nonnegative(row.CO2perkWh)
        or not nonnegative(row.BaseExtractionRate)
        or not nonnegative(row.ImprovedExtractionRate)
        or not nonnegative(row.StockpileCap) then return false end
    return row.ObsoleteTech==nil or type(row.ObsoleteTech)=="string"
        and row.ObsoleteTech:match("^TECH_[A-Z0-9_]+$")~=nil
end

function P.ValidateCandidate(rules,snapshot,candidate)
    if type(candidate)~="table" or (candidate.kind~="Building" and candidate.kind~="Wonder") then return nil end
    local function unknown(reason) return {status="unknown",reason=reason} end
    if type(rules)~="table" or type(rules.Building_YieldChangesBonusWithPower)~="table"
        or type(rules.Buildings_XP2)~="table" then return unknown("power_rule_tables_unavailable") end
    local building=candidate.key
    if type(building)~="string" or not building:match("^BUILDING_[A-Z0-9_]+$") then
        return unknown("power_building_key_invalid")
    end
    local city=snapshot and snapshot.cities and (snapshot.cities[candidate.cityID]
        or snapshot.cities[tostring(candidate.cityID)])
    if type(city)~="table" or city.owner~=snapshot.playerID then
        return unknown("power_city_context_unavailable")
    end
    local components,seen={},{}
    for _,row in ipairs(rules.Building_YieldChangesBonusWithPower) do
        if type(row)~="table" then return unknown("powered_bonus_row_invalid") end
        if row.BuildingType==building then
            if not exact(row,bonusKeys) or not six[row.YieldType]
                or not C.Finite(row.YieldChange) or seen[row.YieldType] then
                return unknown("powered_bonus_row_invalid")
            end
            seen[row.YieldType]=true
            components[#components+1]={kind="powered_building_base_rule",
                source="Building_YieldChangesBonusWithPower:"..building,
                status="static_component_not_settled",cityID=candidate.cityID,
                buildingType=building,yieldType=row.YieldType,
                amountIfPowered=row.YieldChange}
        end
    end
    local xp
    for _,row in ipairs(rules.Buildings_XP2) do
        if type(row)=="table" and row.BuildingType==building then
            if xp then return unknown("building_power_rule_duplicate") end
            xp=row
        end
    end
    local converter=xp and xp.ResourceTypeConvertedToPower
    if converter~=nil then
        if not resourceID(converter) then return unknown("power_converter_resource_invalid") end
        if type(rules.Resource_Consumption)~="table" then
            return unknown("fuel_rule_table_unavailable")
        end
        local matched
        for _,row in ipairs(rules.Resource_Consumption) do
            if type(row)~="table" then return unknown("fuel_rule_row_invalid") end
            if row.ResourceType==converter then
                if matched or not consumption(row) then return unknown("fuel_rule_row_invalid") end
                matched=row
            end
        end
        if not matched then return unknown("fuel_rule_row_missing") end
        components[#components+1]={kind="power_fuel_base_rule",
            source="Resource_Consumption:"..converter,
            status="static_component_not_settled",cityID=candidate.cityID,
            buildingType=building,resourceType=converter,
            powerProvidedPerResource=matched.PowerProvided,
            co2PerKWh=matched.CO2perkWh,
            baseExtractionRate=matched.BaseExtractionRate,
            improvedExtractionRate=matched.ImprovedExtractionRate,
            stockpileCap=matched.StockpileCap,
            accumulate=matched.Accumulate==true or matched.Accumulate==1,
            obsoleteTech=matched.ObsoleteTech}
    end
    if #components==0 then return nil end
    return {status="static_rule_potentials",components=components,
        reason="power_supply_fuel_and_settlement_unverified"}
end

-- The existing evaluator can reach this base table in its fallback branch.
-- Remove that unverified conditional component before forecasting. An engine
-- aggregate preview cannot be decomposed, so it remains partial instead.
function P.ReconcileResult(candidate,result)
    if type(candidate)~="table" or type(result)~="table" then return end
    if candidate.kind~="Building" and candidate.kind~="Wonder" then return end
    local source="Building_YieldChangesBonusWithPower:"..tostring(candidate.key)
    local breakdown=result.breakdown
    if type(breakdown)~="table" or type(result.delta)~="table" then return end
    local removed=false
    for i=#breakdown,1,-1 do
        local part=breakdown[i]
        if type(part)=="table" and part.source==source and part.bucket=="recurring"
            and type(part.key)=="string" and C.Finite(part.amount) then
            local global=result.delta.recurring
            local byCity=result.delta.byCity and result.delta.byCity[tostring(part.cityID)]
            local localMap=byCity and byCity.recurring
            if type(global)=="table" and type(localMap)=="table"
                and C.Finite(global[part.key]) and C.Finite(localMap[part.key]) then
                local total=global[part.key]-part.amount
                local localValue=localMap[part.key]-part.amount
                global[part.key]=total~=0 and total or nil
                localMap[part.key]=localValue~=0 and localValue or nil
                table.remove(breakdown,i)
                removed=true
            else C.Issue(result,"powered_bonus_reconciliation_unknown",source) end
        end
    end
    if removed then C.Issue(result,"powered_bonus_static_only",source) end
end
