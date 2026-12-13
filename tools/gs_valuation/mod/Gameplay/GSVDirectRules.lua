-- Direct GS economy tables. Observations, single-action alternatives and
-- conditional event yields have different scopes. Never sum them implicitly.
GSVDirectRules={}
local D,C=GSVDirectRules,GSVCore
local six={}
for _,k in ipairs(C.YIELDS) do six[k]=true end
local function int(n) return C.Finite(n) and n==math.floor(n) end
local function positive(n) return int(n) and n>0 end
local function amount(n) return C.Finite(n) and n>=0 end
local function single(rules,t,k,v)
    local rows=C.Rows(rules,t,k,v)
    if #rows==1 then return rows[1] end
end
local function invalid(r,code,source) C.Issue(r,code,source) end
local function owned(s,p,id)
    return p and p.visible==true and p.id==id and p.owner==s.playerID
end
local function prefix(v,p) return type(v)=="string" and v:match("^"..p.."[A-Z0-9_]+$") end

-- @supports-table AppealHousingChanges
local function appeal(rules,s,c,r,add)
    local rows=C.Rows(rules,"AppealHousingChanges","DistrictType",c.key)
    if #rows==0 and c.key~="DISTRICT_NEIGHBORHOOD" then return end
    local p=r._plot
    local base=single(rules,"Districts","DistrictType",c.key)
    if not owned(s,p,c.plotID) or p.cityID~=c.cityID or not int(p.appeal) or p.district~=false
        or not base or not int(base.Housing) or not r._city or r._city.owner~=s.playerID then
        return invalid(r,"district_appeal_or_site_unknown",c.key)
    end
    local selected,seen=nil,{}
    for _,row in ipairs(rows) do
        local n=row.MinimumValue
        if not int(n) or seen[n] or not int(row.AppealChange) or type(row.Description)~="string" then
            return invalid(r,"appeal_housing_bands_invalid",c.key)
        end
        seen[n]=true
        if p.appeal>=n and (not selected or n>selected.MinimumValue) then selected=row end
    end
    if not selected then return invalid(r,"appeal_housing_band_unknown",c.key) end
    r.appealHousing={plotID=p.id,appeal=p.appeal,minimum=selected.MinimumValue,band=selected.Description,
        base=base.Housing,adjustment=selected.AppealChange,total=base.Housing+selected.AppealChange,
        status="pre_build_appeal_prediction"}
    -- Defer both parts until the selected band is known.
    add(r,"metrics","HOUSING",base.Housing,"Districts:"..c.key,c.cityID,p.id)
    add(r,"metrics","HOUSING",selected.AppealChange,"AppealHousingChanges:"..c.key,c.cityID,p.id)
    invalid(r,"post_build_appeal_unverified",c.key)
end

-- @supports-table GlobalParameters
local function districtContext(rules,s,c,r,add)
    local city=r._city
    local def=single(rules,"Districts","DistrictType",c.key)
    local function parameter(name)
        local row=single(rules,"GlobalParameters","Name",name)
        local n=row and tonumber(row.Value)
        if positive(n) then return n end
    end
    if C.Flag(def.RequiresPopulation) then
        local step=parameter("DISTRICT_POPULATION_REQUIRED_PER")
        local pop,used,allowed=city.population,city.districtSlotsUsed,city.districtSlotsAllowed
        if step and positive(pop) and int(used) and used>=0 and int(allowed) and allowed>=0 then
            local base=math.ceil(pop/step)
            local slots={used=used,allowed=allowed,available=math.max(0,allowed-used),
                population=pop,baseSlots=base,status="observed_capacity_only"}
            r.districtCapacity=slots
            if base==allowed and used<=allowed then
                slots.nextUnlockPopulation=base*step+1
                slots.populationToNext=slots.nextUnlockPopulation-pop
                slots.status="base_threshold_matches_current_cap"
            end
        end
    end
    if r.legality.status=="illegal" or not C.Flag(def.Aqueduct) then return end
    local center=s.plots and s.plots[city.plotID]
    local p=r._plot
    if not owned(s,center,city.plotID) or center.district~="DISTRICT_CITY_CENTER"
        or center.cityID~=city.id or type(center.freshWater)~="boolean" or not owned(s,p,c.plotID)
        or p.cityID~=city.id or p.district~=false or city.districtsComplete~=true
        or type(city.districtInstances)~="table" then return invalid(r,"aqueduct_site_unknown",c.key) end
    for _,d in ipairs(city.districtInstances) do
        local existing=single(rules,"Districts","DistrictType",d.key)
        if not existing or existing.Aqueduct==nil or C.Flag(existing.Aqueduct) then
            return invalid(r,"aqueduct_existing_district_unknown",c.key)
        end
    end
    local current=city.housingFromWater
    local dry,coast,fresh=parameter("CITY_POPULATION_NO_WATER"),parameter("CITY_POPULATION_COAST"),
        parameter("CITY_POPULATION_RIVER_LAKE")
    local boost,minimum=parameter("CITY_POPULATION_AQUEDUCT_BOOST"),parameter("CITY_POPULATION_AQUEDUCT_MIN")
    if not dry or not coast or not fresh or not boost or not minimum or not int(current)
        or not int(def.Housing) or (center.freshWater and current~=fresh)
        or (not center.freshWater and current~=dry and current~=coast) then
        return invalid(r,"aqueduct_water_baseline_unknown",c.key)
    end
    local change=center.freshWater and boost or math.max(0,minimum-current)
    r.aqueductHousing={beforeWater=current,afterWater=current+change,waterChange=change,
        districtHousing=def.Housing,totalChange=change+def.Housing,status="water_and_district_base_only"}
    -- Bath's own housing is already included by staticRow.
    add(r,"metrics","HOUSING",change,"aqueduct_water:"..c.key,city.id,p.id)
    invalid(r,"aqueduct_water_settlement_unverified",c.key)
end

-- @supports-table District_BuildChargeProductions
-- @supports-table Building_BuildChargeProductions
local function acceleration(rules,c,r)
    local tableName=c.kind.."_BuildChargeProductions"
    local rows=C.Rows(rules,tableName,c.kind.."Type",c.key)
    if #rows==0 then return end
    local rule=rows[1]
    if #rows~=1 or not prefix(rule.UnitType,"UNIT_") or not positive(rule.PercentProductionPerCharge)
        or rule.PercentProductionPerCharge>100 then return invalid(r,"charge_production_rule_invalid",c.key) end
    local total,progress=c.productionCost,c.productionProgress
    if not amount(total) or total==0 or not amount(progress) or progress>total then
        return invalid(r,"charge_production_quote_unknown",c.key)
    end
    local remaining=total-progress
    local raw=total*rule.PercentProductionPerCharge/100
    r.chargeProduction={unitType=rule.UnitType,percent=rule.PercentProductionPerCharge,
        remaining=remaining,rawPerCharge=raw,usableBeforeRounding=math.min(raw,remaining),
        remainingAfterOne=math.max(0,remaining-raw),status="one_charge_if_available_before_rounding"}
    -- This is an alternative to using city production, not a free action.
    C.Issue(r,"charge_availability_and_rounding_unverified",c.key,nil,"note")
end

-- @supports-table Project_ResourceCosts
local function project(rules,s,c,r)
    -- Limit to the economic science-victory project. A zero progress reading
    -- alone cannot establish that a queued item has not paid its start cost.
    if c.key~="PROJECT_ORBITAL_LASER" then return end
    local row=single(rules,"Project_ResourceCosts","ProjectType",c.key)
    if not row or not prefix(row.ResourceType,"RESOURCE_") or not positive(row.StartProductionCost) then
        return invalid(r,"project_start_resource_rule_unknown",c.key)
    end
    local stock=(s.player.resources or {})[row.ResourceType]
    local entry={resource=row.ResourceType,amountAtStart=row.StartProductionCost,
        status="start_payment_unknown",timing="start_production"}
    if amount(stock) then
        entry.visibleStock=stock
        entry.shortfallIfUnpaid=math.max(0,row.StartProductionCost-stock)
    end
    if amount(c.productionProgress) and c.productionProgress>0 then
        entry.status="progress_observed_no_second_debit"
    end
    r.projectResource=entry
    invalid(r,"project_resource_payment_timing_unverified",c.key)
end

-- @supports-table Resource_Consumption
local function extraction(rules,s,c,r)
    local p=r._plot
    if not owned(s,p,c.plotID) or not prefix(p.resource,"RESOURCE_") then return end
    local resource=single(rules,"Resources","ResourceType",p.resource)
    if not resource or resource.ResourceClassType~="RESOURCECLASS_STRATEGIC" then return end
    local rule=single(rules,"Resource_Consumption","ResourceType",p.resource)
    if not rule or not C.Flag(rule.Accumulate) or rule.ObsoleteTech~=nil
        or not amount(rule.ImprovedExtractionRate) or not amount(rule.BaseExtractionRate)
        or not amount(rule.StockpileCap) or not rules.Improvement_ValidResources then
        return invalid(r,"extraction_rate_unknown",p.resource)
    end
    local function connects(key)
        if key==false then return false end
        if type(key)~="string" or not single(rules,"Improvements","ImprovementType",key) then return end
        local matches=0
        for _,row in ipairs(C.Rows(rules,"Improvement_ValidResources","ImprovementType",key)) do
            if row.ResourceType==p.resource then matches=matches+1 end
        end
        if matches==1 then return true end
    end
    local before=connects(p.improvement)
    if before==nil or connects(c.key)~=true or before and type(p.improvementPillaged)~="boolean" then
        return invalid(r,"extraction_connection_unknown",p.resource)
    end
    local previous=before and not p.improvementPillaged and rule.ImprovedExtractionRate or rule.BaseExtractionRate
    local stock=(s.player.resources or {})[p.resource]
    r.extraction={resource=p.resource,plotID=p.id,before=previous,after=rule.ImprovedExtractionRate,
        deltaPerTurn=rule.ImprovedExtractionRate-previous,baseCap=rule.StockpileCap,
        status="base_extraction_excluding_caps_and_modifiers"}
    if amount(stock) then r.extraction.visibleStock=stock end
end

-- @supports-table TechnologyRandomCosts
-- @supports-table CivicRandomCosts
local function research(rules,s,c,r)
    local rows=C.Rows(rules,c.kind.."RandomCosts",c.kind.."Type",c.key)
    if #rows==0 then return end
    local costs={}
    for _,row in ipairs(rows) do
        if not positive(row.Cost) then return invalid(r,"random_research_cost_invalid",c.key) end
        costs[#costs+1]=row.Cost
    end
    table.sort(costs)
    local info={baseCosts=costs,minimumBase=costs[1],maximumBase=costs[#costs],
        status="rule_alternatives_only",currency=c.kind=="Technology" and "YIELD_SCIENCE" or "YIELD_CULTURE"}
    r.researchCostRange=info
    local p=c.preview or {}
    if amount(p.researchCost) and amount(p.researchProgress) and r.legality.status=="legal" then
        info.observedCost=p.researchCost
        info.progress=p.researchProgress
        info.remaining=math.max(0,p.researchCost-p.researchProgress)
        info.status="current_quote_with_base_alternatives"
    else invalid(r,"random_research_cost_unobserved",c.key) end
end

-- @supports-table GameSpeeds
local function policyCost(rules,s,c,r)
    local quote=s.player.policyUnlockCost
    if not amount(quote) then return end
    local info={observedUnlockCost=quote,scope="shared_unlock_once_per_change_session"}
    r.policyUnlock=info
    local currency=single(rules,"GlobalParameters","Name","GOVERNMENT_UNLOCK_WITH_FAITH")
    local faith=currency and tonumber(currency.Value)
    if faith==1 or faith==0 then info.currency=faith==1 and "YIELD_FAITH" or "YIELD_GOLD" end
    local key=s.gameSpeedType or (s.metadata.configuration or {}).gameSpeed
    local speed=key and single(rules,"GameSpeeds","GameSpeedType",key)
    if speed and speed.CostMultiplier==s.speedCostMultiplier and positive(speed.CostMultiplier)
        and positive(speed.CivicUnlockPerTurnDrop) and positive(speed.CivicUnlockMinCost)
        and positive(speed.CivicUnlockMaxCost) and speed.CivicUnlockMinCost<=speed.CivicUnlockMaxCost then
        local lo,hi,step=speed.CivicUnlockMinCost,speed.CivicUnlockMaxCost,speed.CivicUnlockPerTurnDrop
        info.minimum=lo;info.maximum=hi;info.perTurnDrop=step
        if quote>=lo and quote<=hi then
            info.nextTurnIfUnchanged=math.max(lo,quote-step)
            info.turnsToFloor=math.ceil((quote-lo)/step)
        end
    end
    if quote>0 then invalid(r,"policy_unlock_shared_cost_unallocated",c.key) end
end

-- @supports-table Feature_AdjacentYields
-- Multiple cells of a wonder can touch the same tile. Report both readings
-- without silently selecting an aggregation rule before settlement parity.
local function neighbors(s,p)
    if type(p.neighbors)~="table" or #p.neighbors~=6 then return end
    local seen,out={},{}
    for _,id in ipairs(p.neighbors) do
        local other=s.plots[id]
        if not int(id) or id<0 or id==p.id or seen[id] or not other or other.id~=id
            or other.visible~=true or other.feature==nil then return end
        seen[id]=true;out[#out+1]=other
    end
    return out
end
local function wonderBonus(rules,s,p)
    local ring=neighbors(s,p)
    if not ring or not rules.Feature_AdjacentYields or #rules.Feature_AdjacentYields==0 then return end
    local counts,byType,byTile={},{},{}
    for _,neighbor in ipairs(ring) do
        local key=neighbor.feature
        if key~=false then
            local rows=C.Rows(rules,"Feature_AdjacentYields","FeatureType",key)
            if #rows>0 then
                local def=single(rules,"Features","FeatureType",key)
                if not def or not C.Flag(def.NaturalWonder) or not positive(def.Tiles) then return end
                counts[key]=(counts[key] or 0)+1
                if counts[key]>def.Tiles then return end
                local seen={}
                for _,row in ipairs(rows) do
                    local k,n=row.YieldType,row.YieldChange
                    if not six[k] or seen[k] or not int(n) then return end
                    seen[k]=true
                    C.Add(byTile,k,n)
                    if counts[key]==1 then C.Add(byType,k,n) end
                end
            end
        end
    end
    if not next(counts) then return {status="no_matching_visible_neighbor"} end
    local repeated=false
    for _,n in pairs(counts) do if n>1 then repeated=true end end
    return {status=repeated and "multi_tile_aggregation_unknown" or "single_contact_prediction",
        contacts=counts,perFeature=byType,perAdjacentTile=byTile}
end
local function adjacency(rules,s,c,r)
    local p=r._plot
    if not p or p.visible~=true or p.id~=c.plotID then return end
    if c.kind=="Population" then
        if not owned(s,p,c.plotID) or p.cityID~=c.cityID or p.district~=false then return end
        local observed=wonderBonus(rules,s,p)
        if observed and observed.contacts then
            observed.scope="explanation_only_do_not_add_to_observed_plot_yields"
            r.adjacentWonder=observed
        end
    elseif c.kind=="Settlement" and r.cityCenter then
        local model=r.settlementProjection
        local center=wonderBonus(rules,s,p)
        if not center then
            r.cityCenter.adjacencyStatus="unknown"
        elseif center.contacts then
            r.adjacentWonder=center
            center.scope="additional_to_center_base_if_applied_after_floors"
            center.centerPerFeature=C.Merge(C.Copy(r.cityCenter.baseAfter),center.perFeature)
            center.centerPerTile=C.Merge(C.Copy(r.cityCenter.baseAfter),center.perAdjacentTile)
        end
        for _,option in ipairs(model and model.workOptions or {}) do
            local bonus=wonderBonus(rules,s,s.plots[option.plotID])
            option.adjacencyStatus=bonus and bonus.status or "unknown"
            if bonus and bonus.contacts then option.adjacentWonder=bonus end
            if option.netIfWorked and center and bonus and (center.contacts or bonus.contacts) then
                for _,k in ipairs({"perFeature","perAdjacentTile"}) do
                    local total=C.Copy(option.netIfWorked)
                    C.Merge(total,center[k]);C.Merge(total,bonus[k])
                    option.netWithAdjacency=option.netWithAdjacency or {}
                    option.netWithAdjacency[k]=total
                end
            end
        end
    end
end

-- @supports-table RandomEvent_Yields
-- Conditional first moment given an affected, eligible tile. Never sample
-- the RNG or predict event occurrence, path, damage or actual fertility.
local function fertility(rules,s,c,r,scenario)
    local function reject(code) invalid(r,code,"fertilityEvent") end
    local p=r._plot
    if (c.kind~="Settlement" and c.kind~="Improvement" and c.kind~="Population")
        or not p or p.id~=c.plotID or p.visible~=true or p.district~=false or p.water~=false
        or not (p.owner==s.playerID or (p.owner==-1 and c.kind=="Settlement"))
        or p.mountain~=false or p.isImpassable~=false or p.feature==nil then
        return reject("fertility_target_unknown")
    end
    if type(scenario)~="table" or not prefix(scenario.eventType,"RANDOM_EVENT_")
        or scenario.plotID~=p.id then return reject("fertility_scenario_invalid") end
    local event=single(rules,"RandomEvents","RandomEventType",scenario.eventType)
    local op=event and event.EffectOperatorType
    local filter,source
    if op=="FLOODPLAIN" then
        filter=p.feature
        if not prefix(filter,"FEATURE_FLOODPLAINS") and filter~="FEATURE_FLOODPLAINS" then
            return reject("fertility_floodplain_mismatch")
        end
    elseif op=="STORM" then
        -- FEATURE_ICE is a placeholder in the GS storm rows.
        filter="FEATURE_ICE"
    elseif op=="VOLCANO" or op=="FEATURE" then
        filter="FEATURE_VOLCANIC_SOIL"
        local key=op=="VOLCANO" and "FEATURE_VOLCANO" or event.NaturalWonder
        if not prefix(key,"FEATURE_") or not int(scenario.sourcePlotID) then
            return reject("fertility_source_required")
        end
        for _,other in ipairs(neighbors(s,p) or {}) do
            if other.id==scenario.sourcePlotID and other.feature==key then source=other.id end
        end
        if not source then return reject("fertility_source_unknown") end
    else return reject("fertility_event_unknown") end
    local expected,channels={},{}
    for _,row in ipairs(C.Rows(rules,"RandomEvent_Yields","RandomEventType",scenario.eventType)) do
        if row.FeatureType==filter then
            local k,n,percent=row.YieldType,row.Amount,row.Percentage
            local replace=row.ReplaceFeature
            if not six[k] or channels[k] or not positive(n) or not int(percent) or percent<0 or percent>100
                or row.Turn~=nil or (replace~=true and replace~=false and replace~=0 and replace~=1)
                or C.Flag(replace)~=(op~="FLOODPLAIN") then return reject("fertility_rule_invalid") end
            expected[k]=n*percent/100
            channels[k]={amount=n,percent=percent}
        end
    end
    if not next(channels) then return reject("fertility_rule_unavailable") end
    r.fertilityScenario={eventType=event.RandomEventType,plotID=p.id,sourcePlotID=source,operator=op,
        channels=channels,conditionalMean=expected,ruleFeature=filter,
        status="caller_modelled_eligible_hit_no_mitigation_or_damage",scope="pre_action_tile_only"}
    invalid(r,"fertility_occurrence_and_net_change_unknown",c.key)
end

-- Expose only locally identifiable alternatives on the panel. Storm paths
-- have no visible source tile and require an explicit caller scenario.
local function localFertility(rules,s,c,r)
    local p=r._plot
    if not p or p.visible~=true or p.water~=false or p.district~=false
        or not (p.owner==s.playerID or (p.owner==-1 and c.kind=="Settlement")) then return end
    local sources={}
    for _,other in ipairs(neighbors(s,p) or {}) do
        if other.feature then sources[other.feature]=other.id end
    end
    local flood=type(p.feature)=="string" and p.feature:match("^FEATURE_FLOODPLAINS")
    if not flood and not next(sources) then return end
    local alternatives={}
    for _,event in ipairs(rules.RandomEvents or {}) do
        local op=event.EffectOperatorType
        local source
        if op=="FEATURE" then source=sources[event.NaturalWonder]
        elseif op=="VOLCANO" then source=sources.FEATURE_VOLCANO end
        if source or flood and op=="FLOODPLAIN" then
            local temp={_plot=p,issues={}}
            fertility(rules,s,c,temp,{plotID=p.id,eventType=event.RandomEventType,sourcePlotID=source})
            local model=temp.fertilityScenario
            if model then
                model.status="visible_context_if_hit_no_mitigation_or_damage"
                alternatives[event.RandomEventType]=model
            end
        end
    end
    if next(alternatives) then r.fertilityAlternatives=alternatives end
end

function D.Apply(rules,s,c,r,options,add)
    if not s.metadata or s.metadata.visibilityScope~="player" or s.playerID==nil or not s.player then return end
    local city=r._city
    if r.legality.status=="illegal" then
        -- A full slot cap or a stockpile shortfall can be the reason for
        -- rejection. Surface that constraint without valuing the action.
        if city and city.owner==s.playerID and city.id==c.cityID then
            if c.kind=="District" and single(rules,"Districts","DistrictType",c.key) then
                districtContext(rules,s,c,r,add)
            elseif c.kind=="Project" and single(rules,"Projects","ProjectType",c.key) then
                project(rules,s,c,r)
            end
        end
        return
    end
    if c.kind=="District" or c.kind=="Building" or c.kind=="Project" then
        if not city or city.owner~=s.playerID or city.id~=c.cityID or (c.parameters or {}).repair
            or not single(rules,c.kind.."s",c.kind.."Type",c.key) then return end
        if c.kind=="Project" then project(rules,s,c,r)
        else
            if c.kind=="District" then
                appeal(rules,s,c,r,add)
                districtContext(rules,s,c,r,add)
            end
            acceleration(rules,c,r)
        end
    elseif c.kind=="Improvement" then extraction(rules,s,c,r)
    elseif c.kind=="Technology" or c.kind=="Civic" then research(rules,s,c,r)
    elseif c.kind=="Policy" or c.kind=="Government" then policyCost(rules,s,c,r)
    elseif c.kind=="Population" or c.kind=="Settlement" then adjacency(rules,s,c,r) end
    if options.fertilityEvent~=nil then fertility(rules,s,c,r,options.fertilityEvent)
    elseif c.kind=="Improvement" or c.kind=="Settlement" or c.kind=="Population" then
        localFertility(rules,s,c,r)
    end
end
return D
