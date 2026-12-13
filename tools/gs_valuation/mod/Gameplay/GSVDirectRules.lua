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

local function parameter(rules,name)
    local row=single(rules,"GlobalParameters","Name",name)
    local n=row and tonumber(row.Value)
    if C.Finite(n) then return n end
end
local function eraNumber(rules,key)
    if not prefix(key,"ERA_") then return end
    local row=single(rules,"Eras","EraType",key)
    if row and positive(row.ChronologyIndex) then return row.ChronologyIndex end
end
local function prereqs(row,s)
    local result={}
    for _,pair in ipairs({{"PrereqTech","knownTechs"},{"PrereqCivic","knownCivics"}}) do
        local key=row[pair[1]]
        if key then
            local known=(s[pair[2]] or {})[key]
            result[key]=known==true and "met" or known==false and "missing" or "unknown"
        end
    end
    if next(result) then return result end
end
local function governmentForPolicy(rules,key)
    local gov=single(rules,"Governments","PolicyToUnlock",key)
    return gov and gov.GovernmentType
end
-- @supports-table Policies
local function policyPlan(rules,s,c,r,row)
    if type(row.GovernmentSlotType)~="string" then return end
    local access=(s.player.policyAccess or {})[c.key] or {}
    local info={requiredSlot=row.GovernmentSlotType,unlocked=access.unlocked,obsolete=access.obsolete,
        prerequisites=prereqs(row,s),status="slot_state_unknown"}
    if C.Flag(row.RequiresGovernmentUnlock) then
        info.governmentUnlock=governmentForPolicy(rules,c.key)
        info.requiresGovernmentUnlock=true
    end
    if C.Flag(row.ExplicitUnlock) then info.explicitUnlock=true end
    r.policyPlan=info
    local function stop(status)
        info.status=status
        invalid(r,status,c.key)
        return false
    end
    local options,active=C.PolicySlots(rules,s.player,row)
    if active or (s.player.policies or {})[c.key]==true then return stop("policy_already_active") end
    if access.obsolete==true or access.unlocked==false or r.legality.status=="illegal" then
        return stop("policy_not_available")
    end
    if not options then return stop("policy_slot_context_unknown") end
    local params=c.parameters or {}
    info.compatibleSlots=#options
    local selected
    for _,slot in ipairs(options) do
        if (params.slotID==nil or slot.slotID==params.slotID)
            and (params.replaces==nil or slot.replaces==params.replaces) then
            if selected then return stop("policy_slot_selection_required") end
            selected=slot
        end
    end
    if not selected then return stop("policy_slot_mismatch") end
    if selected.replaces~=params.replaces then return stop("policy_replacement_required") end
    info.slotID=selected.slotID;info.slotType=selected.slotType;info.replaces=selected.replaces
    info.status=selected.replaces and "replace_selected_card" or "fill_empty_slot"
    info.usesWildcard=selected.slotType~=row.GovernmentSlotType
    if access.unlocked~=true or access.obsolete~=false then invalid(r,"policy_access_unverified",c.key) end
end

-- @supports-table Technologies
-- @supports-table Civics
local function researchPlan(rules,s,c,r,row)
    if not positive(row.Cost) then return end
    local tech=c.kind=="Technology"
    local currency=tech and "YIELD_SCIENCE" or "YIELD_CULTURE"
    local known=(tech and s.knownTechs) or (not tech and s.knownCivics)
    local repeatable=C.Flag(row.Repeatable)
    local info={baseCost=row.Cost,subjectEra=row.EraType,gameEra=s.gameEra,currency=currency,
        repeatable=repeatable,status="no_current_quote"}
    r.researchPlan=info
    if known and known[c.key]==true and not repeatable then
        info.status="already_completed"
        invalid(r,"research_already_completed",c.key)
        return false
    end
    if r.legality.status=="illegal" then info.status="unavailable";return false end
    local random=C.Row(rules,c.kind.."RandomCosts",c.kind.."Type",c.key)
    local era,game=eraNumber(rules,row.EraType),eraNumber(rules,s.gameEra)
    if era and game and positive(s.speedCostMultiplier) and not random and not repeatable then
        local family=tech and "TECH" or "CIVIC"
        local change=0
        if era~=game then
            change=parameter(rules,family.."_COST_PERCENT_CHANGE_"..(era>game and "AFTER" or "BEFORE").."_GAME_ERA")
        end
        if int(change) and change>=-100 then
            info.eraChangePercent=change
            info.speedAdjustedBase=row.Cost*s.speedCostMultiplier/100
            info.referenceBeforeRounding=info.speedAdjustedBase*(100+change)/100
        end
    end
    local preview=c.preview or {}
    if amount(preview.researchCost) and amount(preview.researchProgress) and r.legality.status=="legal" then
        info.observedCost=preview.researchCost;info.progress=preview.researchProgress
        info.remaining=math.max(0,info.observedCost-info.progress)
        info.status="observed_remaining"
        if info.referenceBeforeRounding then info.quoteMinusReference=info.observedCost-info.referenceBeforeRounding end
        local rate=(s.player.researchRates or {})[currency]
        if amount(rate) then
            info.empireRate=rate
            if rate>0 then info.turnsAtCurrentRate=math.ceil(info.remaining/rate) end
        end
    elseif not amount(r.costs[currency]) then invalid(r,"research_quote_unavailable",c.key) end
    if repeatable then
        info.repeatCountStatus="unknown"
        invalid(r,"repeat_research_effects_unverified",c.key)
    end
    if row.EmbarkUnitType then info.embarkUnitOpportunity=row.EmbarkUnitType end
    if C.Flag(row.EmbarkAll) then info.generalEmbarkOpportunity=true end
    if not tech and not repeatable then
        local effects={}
        for _,new in ipairs(C.Rows(rules,"Policies","PrereqCivic",c.key)) do
            for _,link in ipairs(C.Rows(rules,"ObsoletePolicies","ObsoletePolicy",new.PolicyType)) do
                if (s.player.policies or {})[link.PolicyType]==true then
                    effects[link.PolicyType]={successor=new.PolicyType,
                        requiresAvailableClass=link.RequiresAvailableGreatPersonClass,status="conditional_loss_not_subtracted"}
                end
            end
        end
        if next(effects) then
            info.activeCardsAtRisk=effects
            invalid(r,"civic_active_policy_transition_unverified",c.key)
        end
    end
end

local function buildingSite(rules,s,c,r,row,info)
    local city=r._city
    if C.Flag(row.InternalOnly) then info.internalOnly=true end
    if C.Flag(row.Capital) then info.capitalRequired=true;info.isCapital=city.isCapital end
    if C.Flag(row.RequiresReligion) then
        info.requiresReligion=true
        if int(s.player.religion) then info.hasFoundedReligion=s.player.religion>=0 end
    end
    if C.Flag(row.EnabledByReligion) then info.religionUnlockRequired=true end
    if C.Flag(row.AllowsHolyCity) then
        info.holyCityOpportunity="other_requirements_unknown"
        if int(s.player.religion) and s.player.religion>=0 then
            info.holyCityOpportunity="religion_already_founded"
        end
    end
    if positive(row.MaxWorldInstances) then info.worldLimit=row.MaxWorldInstances end
    if positive(row.MaxPlayerInstances) and (s.capabilities or {}).ownCitiesComplete==true then
        local count=0
        for _,other in pairs(s.cities or {}) do
            local held=(other.buildings or {})[c.key]
            if other.owner~=s.playerID or type(held)~="boolean" then count=nil;break end
            if held then count=count+1 end
        end
        if count then info.remainingPlayerInstances=math.max(0,row.MaxPlayerInstances-count) end
    end
    if C.Flag(row.RequiresAdjacentRiver) then
        local center=s.plots and s.plots[city.plotID]
        info.requiresCityRiver=true
        if owned(s,center,city.plotID) then info.cityOnRiver=center.river end
    end
    if not C.Flag(row.RequiresPlacement) then return end
    local p=r._plot
    local site={status="site_unknown"}
    info.site=site
    if not owned(s,p,c.plotID) or p.cityID~=city.id then return end
    site.plotID=p.id;site.status="visible_conditions_only"
    if C.Flag(row.RequiresRiver) then site.river=p.river end
    if C.Flag(row.MustBeLake) then site.lake=p.lake end
    if C.Flag(row.MustNotBeLake) and type(p.lake)=="boolean" then site.nonLake=not p.lake end
    local ring=neighbors(s,p)
    local function match(test)
        if not ring then return "unknown" end
        local complete=true
        for _,adj in ipairs(ring) do
            local found=test(adj)
            if found==true then return "present" end
            if found==nil then complete=false end
        end
        return complete and "absent" or "unknown"
    end
    if row.AdjacentDistrict then
        local keys={[row.AdjacentDistrict]=true}
        for _,sub in ipairs(C.Rows(rules,"DistrictReplaces","ReplacesDistrictType",row.AdjacentDistrict)) do
            if type(sub.CivUniqueDistrictType)=="string" then keys[sub.CivUniqueDistrictType]=true end
        end
        site.district=row.AdjacentDistrict
        site.districtContact=match(function(a)
            if a.district~=nil then return keys[a.district]==true end
        end)
    end
    if row.AdjacentResource then
        site.resource=row.AdjacentResource
        site.resourceContact=match(function(a)
            if a.resource then return a.resource==row.AdjacentResource end
        end)
    end
    if C.Flag(row.AdjacentToMountain) then site.mountainContact=match(function(a) return a.mountain end) end
    if C.Flag(row.MustBeAdjacentLand) then
        site.landContact=match(function(a) if type(a.water)=="boolean" then return not a.water end end)
    end
    if C.Flag(row.AdjacentCapital) then
        site.capitalContact=match(function(a)
            for _,own in pairs(s.cities or {}) do
                if own.owner==s.playerID and own.isCapital==true then return own.plotID==a.id end
            end
        end)
    end
    -- Displacement starts on placement, before completion. The next work
    -- assignment is unknown, so do not charge this gross loss to delta.
    if p.district==false and p.worked==1 then
        local lost={}
        for _,yield in ipairs(C.YIELDS) do
            local n=(p.yields or {})[yield]
            if not C.Finite(n) then return end
            lost[yield]=-n
        end
        site.grossPerTurnIfVacated=lost
        if int(c.completionTurns) and c.completionTurns>=0 then
            site.grossDuringBuildIfVacated={}
            for k,v in pairs(lost) do site.grossDuringBuildIfVacated[k]=v*c.completionTurns end
        end
    end
end

-- @supports-table Buildings
local function buildingPlan(rules,s,c,r,row)
    local city=r._city
    if not city or city.owner~=s.playerID or not positive(row.Cost) or not positive(s.speedCostMultiplier) then return end
    local base=row.Cost*s.speedCostMultiplier/100
    local info={baseProduction=row.Cost,speedAdjustedBase=base,status="static_reference_only",
        prerequisites=prereqs(row,s),requiredDistrict=row.PrereqDistrict,trait=row.TraitType,
        purchaseCurrency=row.PurchaseYield,governmentTier=row.GovernmentTierRequirement}
    r.buildingPlan=info
    if C.Flag(row.MustPurchase) then
        info.purchaseRequired=true
    elseif amount(c.productionCost) and amount(c.productionProgress) then
        info.queueCost=c.productionCost;info.progress=c.productionProgress
        info.remainingProduction=math.max(0,c.productionCost-c.productionProgress)
        info.status="observed_queue"
    end
    if (c.parameters or {}).repair then
        local percent=parameter(rules,"PILLAGE_BUILDING_REPAIR_PERCENT")
        if amount(percent) and percent<=100 and (city.buildings or {})[c.key]==true
            and (city.buildingPillaged or {})[c.key]==true then
            info.repairReference=base*percent/100
            info.repairPercent=percent
        end
        return
    end
    buildingSite(rules,s,c,r,row,info)
    if info.queueCost then info.queueMinusBase=info.queueCost-base end
    local prereq={}
    for _,link in ipairs(C.Rows(rules,"BuildingPrereqs","Building",c.key)) do
        local key=link.PrereqBuilding
        if type(key)=="string" then
            local held=(city.buildings or {})[key]
            local via=held and key or nil
            for _,sub in ipairs(C.Rows(rules,"BuildingReplaces","ReplacesBuildingType",key)) do
                local other=(city.buildings or {})[sub.CivUniqueBuildingType]
                if other==true then via=sub.CivUniqueBuildingType end
                if other==nil then held=nil end
            end
            prereq[key]=via or (held==false and "absent" or "unknown")
        end
    end
    if next(prereq) then info.prerequisiteHoldings=prereq end
    if C.Flag(row.UnlocksGovernmentPolicy) then
        local government=single(rules,"Governments","GovernmentType",s.player.government)
        if government and government.Tier and government.Tier==row.GovernmentTierRequirement
            and government.PolicyToUnlock and single(rules,"Policies","PolicyType",government.PolicyToUnlock) then
            info.legacyPolicyIfGovernmentUnchanged=government.PolicyToUnlock
        else info.legacyPolicyStatus="government_or_tier_unknown" end
    end
    if C.Flag(row.IsWonder) then
        local unlock=row.PrereqTech and single(rules,"Technologies","TechnologyType",row.PrereqTech)
            or row.PrereqCivic and single(rules,"Civics","CivicType",row.PrereqCivic)
        local origin=unlock and eraNumber(rules,unlock.EraType)
        local current=eraNumber(rules,s.player.currentEra)
        local start=parameter(rules,"TOURISM_BASE_FROM_WONDER")
        local perEra=parameter(rules,"TOURISM_ADVANCED_ERA_WONDER")
        if origin and current and amount(start) and amount(perEra) then
            info.wonderEra=unlock.EraType
            info.tourismAtCurrentEra=start+math.max(0,current-origin)*perEra
        end
        local tiles=parameter(rules,"WONDER_FREE_TILES_UPON_COMPLETION")
        if int(tiles) and tiles>=0 then info.freeTileRule=tiles end
        local obsolete=eraNumber(rules,row.ObsoleteEra)
        if obsolete and current then info.atOrPastObsoleteEra=current>=obsolete end
        return
    end
    local currency=row.PurchaseYield
    if currency=="YIELD_GOLD" or currency=="YIELD_FAITH" then
        local price=((c.preview or {}).purchaseQuotes or {})[currency]
        local balance=s.player[currency=="YIELD_GOLD" and "gold" or "faith"]
        if amount(price) and price>0 then
            info.purchaseQuote=price
            if C.Finite(balance) then info.purchaseShortfall=math.max(0,price-balance) end
        end
        local multiplier=parameter(rules,"GOLD_PURCHASE_MULTIPLIER")
        local equivalent=parameter(rules,"GOLD_EQUIVALENT_OTHER_YIELDS")
        local divisor=parameter(rules,"PURCHASE_DIVISOR")
        if currency=="YIELD_GOLD" and positive(multiplier) and positive(equivalent) and positive(divisor) then
            info.goldReference=math.floor(base*multiplier*equivalent/divisor)*divisor
            if info.purchaseQuote then info.quoteMinusGoldReference=price-info.goldReference end
        end
    end
end

-- These reference curves never replace the observed city threshold. Growth
-- modifiers affect food accumulation, and may change again after a birth.
local function populationContext(rules,s,c,r)
    local city=r._city
    local founding=c.kind=="Settlement" and r.settlementProjection
    if not founding and (not city or city.owner~=s.playerID or city.id~=c.cityID) then return end
    if founding then city=nil end
    local pop=(founding or city).population
    if not positive(pop) then return end
    local info={population=pop,status="base_curves_only"}
    local base=parameter(rules,"CITY_GROWTH_THRESHOLD")
    local step=parameter(rules,"CITY_GROWTH_MULTIPLIER")
    local power=parameter(rules,"CITY_GROWTH_EXPONENT")
    if positive(base) and positive(step) and amount(power) and power>0 and power<=10 and positive(s.speedCostMultiplier) then
        local function threshold(n)
            return (base+step*n+n^power)*s.speedCostMultiplier/100
        end
        local value,nextValue=threshold(pop-1),threshold(pop)
        if C.Finite(value) and C.Finite(nextValue) then
            info.foodBeforeRounding=value
            info.foodFloor=math.floor(value)
            if city and amount(city.growthThreshold) then
                info.foodObserved=city.growthThreshold
                info.foodDifference=city.growthThreshold-info.foodFloor
                if info.foodDifference==0 then info.nextFoodFloor=math.floor(nextValue) end
            end
        end
    end
    local per,free=parameter(rules,"CITY_POP_PER_AMENITY"),parameter(rules,"CITY_AMENITIES_FOR_FREE")
    if positive(per) and int(free) and free>=0 then
        local needed=math.max(0,math.ceil(pop/per)-free)
        info.amenitiesBase=needed
        if city and amount(city.amenitiesNeeded) then
            info.amenitiesObserved=city.amenitiesNeeded
            if needed==city.amenitiesNeeded then
                info.extraAmenitiesAtNextBirth=math.max(0,math.ceil((pop+1)/per)-free)-needed
            end
        end
    end
    if founding then
        local start,cap=parameter(rules,"LOYALTY_START"),parameter(rules,"LOYALTY_MAXIMUM")
        if amount(start) and positive(cap) and start<=cap then
            info.startLoyalty=start;info.loyaltyHeadroom=cap-start
        end
        local first=parameter(rules,"CULTURE_COST_FIRST_PLOT")
        local factor=parameter(rules,"CULTURE_COST_LATER_PLOT_MULTIPLIER")
        local exponent=parameter(rules,"CULTURE_COST_LATER_PLOT_EXPONENT")
        if positive(first) and positive(factor) and amount(exponent) and exponent>0 and exponent<=10 then
            local costs={}
            for n=0,2 do costs[n+1]=first+factor*n^exponent end
            info.borderCultureStandardBeforeRounding=costs
        end
    end
    if c.kind=="Population" and owned(s,r._plot,c.plotID) and r._plot.cityID==city.id
        and r._plot.district==false and int(r._plot.worked) and r._plot.worked>=0 then
        local capacity=parameter(rules,"CITY_NORMAL_PLOT_WORKER_CAPACITY")
        if positive(capacity) then info.freeNormalSlots=math.max(0,capacity-r._plot.worked) end
    end
    if info.foodFloor or info.amenitiesBase or info.startLoyalty or info.freeNormalSlots
        or info.borderCultureStandardBeforeRounding then r.populationReference=info end
end

-- Path counts come only from a fully visible, contiguous route. These are
-- isolated scenarios, not extra gold or a substitute for a duration quote.
local function routeContext(rules,s,c,r)
    local path=(c.preview or {}).visiblePath
    if not path or not positive(path.edges) or not int(path.water) or path.water<0 or path.water>=path.edges
        or not r._city or r._city.owner~=s.playerID or r._city.id~=c.cityID then return end
    local info={edges=path.edges,water=path.water,status="visible_path_scenarios_only"}
    local base=parameter(rules,"TRADE_ROUTE_TURN_DURATION_BASE")
    if positive(base) and positive(s.speedCostMultiplier) then
        local trip=2*path.edges
        info.speedScaledBase=base*s.speedCostMultiplier/100
        info.roundTripTurnsAtOneStep=trip
        info.firstRoundTripEndAboveBase=trip*(math.floor(info.speedScaledBase/trip)+1)
    end
    for kind,key in pairs({base="BASE_RANGE",land="LAND_RANGE_REFUEL",water="WATER_RANGE_REFUEL"}) do
        local range=parameter(rules,"TRADE_ROUTE_"..key)
        if positive(range) then info[kind.."RangeMinusLength"]=range-path.edges end
    end
    local water=parameter(rules,"TRADE_ROUTE_TRANSPORTATION_EFFICIENCY_SCORE_WATER_TILE")
    local domains=parameter(rules,"TRADE_ROUTE_TRANSPORTATION_EFFICIENCY_SCORE_MULTIPLE_DOMAINS")
    if amount(water) then info.waterScoreComponent=water*path.water end
    if amount(domains) and path.water>0 and path.water<path.edges-1 then info.mixedDomainScenario=domains end
    local dest=(c.parameters or {}).destinationOwner
    if int(dest) and dest>=0 and dest~=s.playerID then
        local rate=parameter(rules,"TOURISM_TRADE_ROUTE_BONUS")
        if amount(rate) then info.tourismPercentIfFirstMajorRoute=rate end
    end
    r.tradeReference=info
end

-- A missing timeline entry does not prove that a class is exhausted. Keep
-- the counterfactual separate from spendable faith and the points vector.
local function unusedPoints(rules,s,r)
    local conversion
    for k,n in pairs(r.delta.recurring) do
        local class=k:match("^(GREAT_PERSON_CLASS_[A-Z0-9_]+)_POINTS$")
        if class and C.Finite(n) and n~=0 then
            conversion=conversion or parameter(rules,"FAITH_PER_UNUSED_GREAT_PERSON_POINT")
            if not amount(conversion) then return end
            local observed=(s.player.greatPersonPoints or {})[class]
            local info={pointsChange=n,faithPerPoint=conversion,faithChangeIfAllUnused=n*conversion,
                status="class_exhaustion_and_conversion_unverified"}
            if observed and amount(observed.perTurn) and observed.perTurn+n>=0 then
                info.beforeIfAllUnused=observed.perTurn*conversion
                info.afterIfAllUnused=(observed.perTurn+n)*conversion
            elseif n<0 then info.faithChangeIfAllUnused=nil end
            r.unusedPointScenarios=r.unusedPointScenarios or {}
            r.unusedPointScenarios[class]=info
        end
    end
end

function D.Prepare(rules,s,c,r,row)
    if not s.player or not s.metadata or s.metadata.visibilityScope~="player" or s.playerID==nil then return end
    if c.kind=="Policy" then return policyPlan(rules,s,c,r,row)
    elseif c.kind=="Technology" or c.kind=="Civic" then return researchPlan(rules,s,c,r,row)
    elseif c.kind=="Building" or c.kind=="Wonder" then buildingPlan(rules,s,c,r,row) end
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
    unusedPoints(rules,s,r)
    if c.kind=="TradeRoute" then routeContext(rules,s,c,r) end
    if c.kind=="Population" or c.kind=="Settlement" or c.kind=="Building" or c.kind=="District"
        or c.kind=="Wonder" then populationContext(rules,s,c,r) end
    if options.fertilityEvent~=nil then fertility(rules,s,c,r,options.fertilityEvent)
    elseif c.kind=="Improvement" or c.kind=="Settlement" or c.kind=="Population" then
        localFertility(rules,s,c,r)
    end
end
return D
