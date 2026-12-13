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

local function whole(n) return nonnegative(n) and math.floor(n)==n end
local function family(rules,key)
    local matches=C.Rows(rules,"BuildingReplaces","CivUniqueBuildingType",key)
    if #matches==0 then return key end
    if #matches==1 then return matches[1].ReplacesBuildingType end
end
local function districtFor(rules,city,building,location)
    if city.districtsComplete~=true then return end
    local found
    for _,d in ipairs(city.districtInstances or {}) do
        local replaced=C.Row(rules,"DistrictReplaces","CivUniqueDistrictType",d.key)
        local matches=d.key==building.PrereqDistrict or replaced and replaced.ReplacesDistrictType==building.PrereqDistrict
        if matches and (not location or d.plotID==location) then
            if found or not whole(d.plotID) or d.complete~=true or d.pillaged~=false
                or not whole(d.extraRegionalRange) or not d.cityDistances then return end
            found=d
        end
    end
    return found
end
local function regionalSource(rules,city,building,location,wonder)
    local district=wonder or districtFor(rules,city,building,location)
    if not district or not whole(building.RegionalRange) or building.RegionalRange==0
        or not whole(building.Entertainment) then return end
    local base={}
    if building.Entertainment>0 then
        if not whole(district.extraRegionalEntertainment) then return end
        base.AMENITIES=building.Entertainment+district.extraRegionalEntertainment
    end
    for _,row in ipairs(C.Rows(rules,"Building_YieldChanges","BuildingType",building.BuildingType)) do
        if not six[row.YieldType] or not nonnegative(row.YieldChange) or base[row.YieldType] then return end
        base[row.YieldType]=row.YieldChange
    end
    return {cityID=city.id,plotID=district.plotID,building=building.BuildingType,base=base,
        radius=building.RegionalRange+district.extraRegionalRange,distances=district.cityDistances}
end
local function stacking(city)
    local governor=city.governor
    if governor==false then return false end
    if type(governor)~="table" then return end
    if governor.established==false then return false end
    if governor.established~=true then return end
    local held=(governor.promotions or {}).GOVERNOR_PROMOTION_RESOURCE_MANAGER_VERTICAL_INTEGRATION
    if type(held)=="boolean" then return held end
end
-- Bounds for an existing source under unchanged dispatch. A city with a
-- shortfall may still power this particular building. Only a fully powered
-- city with enough observed demand fixes its lower bound at the powered value.
local function poweredRange(rules,city,key)
    local xp=C.Rows(rules,"Buildings_XP2","BuildingType",key)
    if #xp~=1 or not whole(xp[1].RequiredPower) or xp[1].RequiredPower==0
        or not whole(xp[1].EntertainmentBonusWithPower) or not rules.Building_YieldChangesBonusWithPower then return end
    local high={AMENITIES=xp[1].EntertainmentBonusWithPower}
    for _,row in ipairs(C.Rows(rules,"Building_YieldChangesBonusWithPower","BuildingType",key)) do
        if not exact(row,bonusKeys) or not six[row.YieldType] or high[row.YieldType]~=nil
            or not nonnegative(row.YieldChange) then return end
        high[row.YieldType]=row.YieldChange
    end
    local fixed=city.powered==true and whole(city.powerRequired) and city.powerRequired>=xp[1].RequiredPower
    return {low=fixed and high or {},high=high}
end
local function oldSources(rules,s,group)
    local sources={}
    local converters={}
    for _,xp in ipairs(rules.Buildings_XP2 or {}) do
        if xp.BuildingType and xp.ResourceTypeConvertedToPower then converters[xp.BuildingType]=true end
    end
    for _,building in ipairs(rules.Buildings or {}) do
        local otherPlant=converters[group] and converters[building.BuildingType] and building.BuildingType~=group
        if family(rules,building.BuildingType)==group or otherPlant then
            local key=building.BuildingType
            for _,city in pairs(s.cities) do
                local held=(city.buildings or {})[key]
                if city.buildingsComplete~=true or type(held)~="boolean" then return end
                if held then
                    local pillaged=(city.buildingPillaged or {})[key]
                    if type(pillaged)~="boolean" then return end
                    if not pillaged then
                        local location=(city.buildingLocations or {})[key]
                        local source=whole(location) and regionalSource(rules,city,building,location)
                        if not source then return end
                        source.otherPlant=otherPlant
                        source.bonus=poweredRange(rules,city,key)
                        sources[#sources+1]=source
                    end
                end
            end
        end
    end
    return sources
end
local function powerComparison(row,new,bonus,overlap)
    if not row.baseDelta or not bonus or not next(bonus.high) then return end
    local comparison={}
    for k,n in pairs(bonus.high) do
        if n>0 and row.baseDelta[k]~=nil then
            local oldMin,oldMax=0,0
            local stacks=k=="YIELD_PRODUCTION" and row.verticalIntegration==true
            if not stacks then
                for _,source in ipairs(overlap) do
                    if not source.bonus then return end
                    local base=source.base[k] or 0
                    oldMin=math.max(oldMin,base+(source.bonus.low[k] or 0))
                    oldMax=math.max(oldMax,base+(source.bonus.high[k] or 0))
                end
            end
            local base=new.base[k] or 0
            comparison[k]={unpoweredMin=math.max(0,base-oldMax),unpoweredMax=math.max(0,base-oldMin),
                poweredMin=math.max(0,base+n-oldMax),poweredMax=math.max(0,base+n-oldMin)}
        end
    end
    if next(comparison) then
        row.conditionalDelta=comparison
        row.powerBonusStatus="total_marginal_if_old_dispatch_unchanged"
    end
end
local function deficit(city,extra)
    if not whole(city.powerRequired) or not whole(city.powerFree) or not whole(city.powerTemporary)
        or city.poweredByActiveProject~=false then return end
    return math.max(0,city.powerRequired+extra-city.powerFree-city.powerTemporary)
end
-- Per-plant alternatives for a consumer. The same deficits are deliberately
-- never added across overlapping supply areas.
local function connectedFuel(rules,s,city,power,converter,rate,stock)
    if not s.capabilities or s.capabilities.ownCitiesComplete~=true or not rules.Buildings
        or not rules.BuildingReplaces or not rules.DistrictReplaces then return end
    for id,target in pairs(s.cities) do
        if target.id~=id or target.owner~=s.playerID then return end
    end
    local sources=oldSources(rules,s,converter.BuildingType)
    for _,plant in ipairs(sources or {}) do
        local distance=plant.distances[tostring(city.id)]
        if not plant.otherPlant and whole(distance) and distance<=plant.radius then
            local total=0
            for id,target in pairs(s.cities) do
                local d=plant.distances[tostring(id)]
                if not whole(d) then total=nil;break end
                if d<=plant.radius then
                    local gap=deficit(target,0)
                    if not gap then total=nil;break end
                    total=total+gap
                end
            end
            if total then
                local before,after=math.ceil(total/rate),math.ceil((total+power.additionalDeficit)/rate)
                power.connectedPlants=power.connectedPlants or {}
                power.connectedPlants[tostring(plant.plotID)]={cityID=plant.cityID,building=plant.building,
                    distance=distance,resource=converter.ResourceTypeConvertedToPower,pooledDeficit=total,
                    beforeUnits=before,afterUnits=after,additionalUnits=after-before,stockCoversAfter=stock>=after,
                    assumption="single_existing_plant_supplies_entire_range_no_redispatch"}
            end
        end
    end
end
local function supply(rules,s,city,key,result)
    local rows=C.Rows(rules,"Buildings_XP2","BuildingType",key)
    if #rows==0 then return end
    if #rows~=1 then C.Issue(result,"power_building_definition_ambiguous",key);return end
    local xp=rows[1]
    if not whole(xp.RequiredPower) then C.Issue(result,"power_demand_unknown",key);return end
    local fuel=xp.ResourceTypeConvertedToPower
    if xp.RequiredPower==0 and not fuel then return end
    local power={status="conditional_scenario",cityID=city.id,additionalDemand=xp.RequiredPower,
        currentDeficit=deficit(city,0),projectedDeficit=deficit(city,xp.RequiredPower),
        supplyAssumption="unchanged_free_and_temporary_power",poweredBonuses={}}
    result.powerProjection=power
    if whole(city.powerRequired) then power.currentDemand=city.powerRequired end
    if whole(city.powerFree) then power.freeSupply=city.powerFree end
    if whole(city.powerTemporary) then power.temporarySupply=city.powerTemporary end
    C.Issue(result,"power_dispatch_unverified",key)
    if power.projectedDeficit~=nil then
        power.additionalDeficit=power.projectedDeficit-power.currentDeficit
        power.coveredByStaticSupply=power.projectedDeficit==0
    else C.Issue(result,"power_baseline_or_project_unknown",key) end
    if whole(xp.EntertainmentBonusWithPower) and xp.EntertainmentBonusWithPower>0 then
        power.poweredBonuses.AMENITIES=xp.EntertainmentBonusWithPower
    end
    local seen={}
    for _,row in ipairs(C.Rows(rules,"Building_YieldChangesBonusWithPower","BuildingType",key)) do
        if not exact(row,bonusKeys) or not six[row.YieldType] or not C.Finite(row.YieldChange)
            or seen[row.YieldType] then
            power.poweredBonuses=nil;C.Issue(result,"powered_bonus_row_invalid",key);return
        end
        seen[row.YieldType]=true
        power.poweredBonuses[row.YieldType]=row.YieldChange
    end
    if not fuel then
        -- A conditional power bonus is not another component of the base
        -- vector. For overlaps the old plant's dispatch is unavailable.
        if result.regional then
            for _,recipient in ipairs(result.regional.recipients) do
                if recipient.baseDelta and recipient.overlaps==0 then
                    recipient.extraIfSourcePowered=C.Copy(power.poweredBonuses)
                elseif next(power.poweredBonuses) and not recipient.conditionalDelta then
                    recipient.powerBonusStatus="previous_source_or_stacking_unknown"
                end
            end
        end
        if power.additionalDeficit and power.additionalDeficit>0 then
            -- Alternative single-fuel scenarios. Never sum across fuels or
            -- assume that a plant is in range or has priority in dispatch.
            power.fuelAlternatives={}
            local seenFuel={}
            for _,converter in ipairs(rules.Buildings_XP2 or {}) do
                local resource=converter.ResourceTypeConvertedToPower
                if resourceID(resource) and not seenFuel[resource] then
                    seenFuel[resource]=true
                    local rates=C.Rows(rules,"Resource_Consumption","ResourceType",resource)
                    local rate=#rates==1 and rates[1].PowerProvided
                    local stock=((s.player or {}).resources or {})[resource]
                    if whole(rate) and rate>0 and consumption(rates[1]) and nonnegative(stock) then
                        local before=math.ceil(power.currentDeficit/rate)
                        local after=math.ceil(power.projectedDeficit/rate)
                        power.fuelAlternatives[resource]={powerPerUnit=rate,beforeUnits=before,afterUnits=after,
                            additionalUnits=after-before,visibleStock=stock,stockCoversAfter=stock>=after,
                            assumption="isolated_city_single_fuel_if_connected"}
                        connectedFuel(rules,s,city,power,converter,rate,stock)
                    end
                end
            end
            if not next(power.fuelAlternatives) then power.fuelAlternatives=nil end
        end
        return
    end
    local conversion=C.Rows(rules,"Resource_Consumption","ResourceType",fuel)
    if #conversion~=1 or not consumption(conversion[1]) or not whole(conversion[1].PowerProvided)
        or conversion[1].PowerProvided==0 or not result.regional or result.regional.rangeIncomplete then
        C.Issue(result,"fuel_conversion_or_range_unknown",key);return
    end
    local rate=conversion[1].PowerProvided
    local total,separate=0,0
    for _,target in ipairs(result.regional.recipients) do
        local gap=deficit(s.cities[target.cityID],0)
        if not gap then C.Issue(result,"regional_power_demand_unknown",key,target.cityID);return end
        target.uncoveredPower=gap
        total=total+gap;separate=separate+math.ceil(gap/rate)
    end
    local player=s.player or {}
    local stock=(player.resources or {})[fuel]
    local demand=(player.powerResourceDemandPerTurn or {})[fuel]
    local pooled=math.ceil(total/rate)
    power.fuel={resource=fuel,powerPerUnit=rate,uncoveredPower=total,
        pooledUnits=pooled,separateCityUnits=separate,assumption="single_supplier_no_redispatch"}
    if nonnegative(stock) then
        power.fuel.visibleStock=stock
        power.fuel.stockSufficientForPooledTurn=stock>=pooled
    end
    if nonnegative(demand) then power.fuel.observedEmpireDemand=demand end
end
-- Base-only marginal comparison. A converter scenario never debits resources.
function P.Project(rules,s,c,building,r,add)
    local city=s.cities and s.cities[c.cityID]
    if not city or city.owner~=s.playerID or not s.metadata or s.metadata.visibilityScope~="player"
        or (c.parameters or {}).repair or r.legality.status=="illegal" then return end
    local function regional()
        if not whole(building.RegionalRange) or building.RegionalRange==0 then return end
        if not s.capabilities or not s.capabilities.ownCitiesComplete
            or not rules.Building_YieldChanges or not rules.BuildingReplaces or not rules.DistrictReplaces then return end
        for id,target in pairs(s.cities) do
            if target.id~=id or target.owner~=s.playerID then return end
        end
        local wonder
        if not building.PrereqDistrict then
            local p=s.plots and s.plots[c.plotID]
            if c.kind~="Wonder" or not C.Flag(building.IsWonder) or not p or p.visible~=true
                or p.owner~=s.playerID or p.cityID~=c.cityID or not (c.preview or {}).cityDistances then return end
            wonder={plotID=c.plotID,cityDistances=c.preview.cityDistances,extraRegionalRange=0,
                extraRegionalEntertainment=0}
        end
        local group=family(rules,c.key)
        local new=regionalSource(rules,city,building,nil,wonder)
        if not group or not new or (city.buildings or {})[c.key]~=false then return end
        local old=oldSources(rules,s,group)
        local bonus=poweredRange(rules,city,c.key)
        local info={status="base_components_only",plotID=new.plotID,range=new.radius,
            family=group,recipients={},baselineComplete=old~=nil}
        r.regional=info
        if not old then C.Issue(r,"regional_baseline_unknown",c.key) end
        for _,id in ipairs(C.Keys(s.cities)) do
            local target=s.cities[id]
            local distance=new.distances[tostring(id)]
            if not whole(distance) then
                info.rangeIncomplete=true;C.Issue(r,"regional_distance_unknown",c.key,id)
            elseif distance<=new.radius then
                local row={cityID=id,distance=distance,baseDelta={},overlaps=0}
                info.recipients[#info.recipients+1]=row
                local previous,known,overlap={},old~=nil,{}
                for _,other in ipairs(old or {}) do
                    local d=other.distances[tostring(id)]
                    if not whole(d) then known=false
                    elseif d<=other.radius then
                        row.overlaps=row.overlaps+1
                        overlap[#overlap+1]=other
                        if other.otherPlant then
                            known=false
                            row.mixedPlantOverlap=true
                            C.Issue(r,"mixed_plant_interaction_unknown",c.key,id)
                        end
                        for k,v in pairs(other.base) do previous[k]=math.max(previous[k] or 0,v) end
                    end
                end
                if not known then row.baseDelta=nil;C.Issue(r,"regional_overlap_unknown",c.key,id)
                else
                    for _,k in ipairs(C.Keys(new.base)) do
                        local value,prior=new.base[k],previous[k] or 0
                        local stack=false
                        if k=="YIELD_PRODUCTION" and prior>0 then stack=stacking(target);row.verticalIntegration=stack end
                        if stack==nil then
                            row.stackingStatus="unknown"
                            C.Issue(r,"regional_stacking_unknown",c.key,id)
                        else
                            local net=stack and value or math.max(0,value-prior)
                            row.baseDelta[k]=net
                            add(r,k=="AMENITIES" and "metrics" or "recurring",k,net,
                                "regional_base:"..c.key,id,new.plotID)
                        end
                    end
                    powerComparison(row,new,bonus,overlap)
                end
            end
        end
    end
    regional()
    supply(rules,s,city,c.key,r)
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
