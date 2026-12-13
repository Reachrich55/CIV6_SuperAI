-- Finite-horizon projection over an explicitly stated static baseline.
GSVForecast={}
local F,C=GSVForecast,GSVCore
local function nonnegative(n) return C.Finite(n) and n>=0 end
local function mapCopy(t) return C.Merge({},t or {}) end
local function weighted(values,weights,issues,source)
    local n,why=C.Weighted(values,weights)
    if not n then issues[#issues+1]={code="price_unknown",source=source,detail=why} end
    return n
end
local function add(t,values) for k,v in pairs(values or {}) do C.Add(t,k,v) end end
local function addScaled(t,values,n) for k,v in pairs(values or {}) do C.Add(t,k,v*n) end end
local function validMap(values)
    if values==nil then return true end
    if type(values)~="table" then return false end
    for key,value in pairs(values) do
        if type(key)~="string" or not C.Finite(value) then return false end
    end
    return true
end
local function validCostMap(values)
    if not validMap(values) then return false end
    for _,amount in pairs(values or {}) do
        if amount<0 then return false end
    end
    return true
end
local function firstGrowthTurn(value)
    if value==-1 then return -1 end
    if nonnegative(value) and value==math.floor(value) then return value end
end
local function unattributed(delta,bucket,key)
    local total=delta[bucket] and delta[bucket][key] or 0
    if not C.Finite(total) then return true end
    local attributed=0
    for _,part in pairs(delta.byCity or {}) do
        local value=part[bucket] and part[bucket][key]
        if C.Finite(value) then attributed=attributed+value end
    end
    return math.abs(total-attributed)>0.000001
end
local function integral(n) return C.Finite(n) and n==math.floor(n) end
local function near(a,b) return C.Finite(a) and C.Finite(b) and math.abs(a-b)<0.000001 end
-- @supports-table GlobalParameters
local function housingBands(rules)
    local function limit(name)
        local rows=C.Rows(rules or {},"GlobalParameters","Name","CITY_HOUSING_LEFT_"..name.."_GROWTH")
        local n=#rows==1 and tonumber(rows[1].Value)
        if integral(n) then return n end
    end
    local stop,quarter,half=limit("ZERO"),limit("25PCT"),limit("50PCT")
    if not stop or not quarter or not half or stop>=quarter or quarter>=half then return end
    return function(left)
        if not integral(left) then return end
        if left<=stop then return 0 elseif left<=quarter then return 0.25
        elseif left<=half then return 0.5 else return 1 end
    end
end
-- @supports-table Happinesses
local function happinessBand(rules,score)
    if not integral(score) then return end
    local match,seen,bands=nil,{},{}
    for _,band in ipairs(rules and rules.Happinesses or {}) do
        local lo,hi=band.MinimumAmenityScore,band.MaximumAmenityScore
        if (lo~=nil and not integral(lo)) or (hi~=nil and not integral(hi))
            or (lo==nil and hi==nil) or (lo and hi and lo>hi)
            or type(band.HappinessType)~="string" or band.HappinessType=="" or seen[band.HappinessType]
            or not C.Finite(band.GrowthModifier) or not C.Finite(band.NonFoodYieldModifier) then return end
        seen[band.HappinessType]=true
        bands[#bands+1]=band
        if (not lo or score>=lo) and (not hi or score<=hi) then
            if match then return end
            match=band
        end
    end
    if not match then return end
    table.sort(bands,function(a,b)
        return (a.MinimumAmenityScore or -math.huge)<(b.MinimumAmenityScore or -math.huge)
    end)
    if bands[1].MinimumAmenityScore~=nil or bands[#bands].MaximumAmenityScore~=nil then return end
    for i=2,#bands do
        local previous=bands[i-1].MaximumAmenityScore
        if not previous or previous+1~=bands[i].MinimumAmenityScore then return end
    end
    return match
end
-- @supports-table Happinesses_XP1
-- A rate attributable to amenities only, independent of the food clock.
local function loyalty(rules,city,row)
    local before=happinessBand(rules,row.baselineNetAmenities)
    local after=happinessBand(rules,row.candidateNetAmenities)
    if not before or not after or not near(before.GrowthModifier,city.happinessGrowthModifier)
        or not near(before.NonFoodYieldModifier,city.happinessYieldModifier) then return end
    local function rate(band)
        local rows=C.Rows(rules,"Happinesses_XP1","HappinessType",band.HappinessType)
        if #rows==1 and integral(rows[1].IdentityPerTurnChange) then return rows[1].IdentityPerTurnChange end
    end
    local current,nextRate=rate(before),rate(after)
    if current and nextRate then
        return {before=current,after=nextRate,delta=nextRate-current,
            fromBand=before.HappinessType,toBand=after.HappinessType,status="amenities_only_fixed_population"}
    end
end
local function turnsFor(remaining,rate)
    if rate==0 then return -1 end
    if rate>0 and C.Finite(rate) and C.Finite(remaining/rate) then
        local n=remaining/rate
        -- Avoid a spurious extra turn from machine epsilon at an integer boundary.
        local nearest=math.floor(n+0.5)
        if nearest>0 and math.abs(n-nearest)<1e-10 then return nearest end
        return math.ceil(n)
    end
end
-- Static first birth only. The city's reported surplus already includes food consumption.
-- Require both the unrounded multiplier and the displayed baseline ETA to agree.
local function firstBirth(row,city,food,delay,duration,rules)
    if city.isOccupied~=false or city.loyaltyGrowthModifier~=1 then return nil,"occupation_or_loyalty_unknown" end
    local surplus,stock,threshold=city.foodSurplus,city.foodStored,city.growthThreshold
    local overall=city.overallGrowthModifier
    if not nonnegative(stock) or not C.Finite(threshold) or threshold<=stock
        or not nonnegative(surplus) or not nonnegative(overall) or not C.Finite(food)
        or surplus+food<0 then return nil,"food_state_missing_or_deficit" end
    local baseRate=surplus*overall
    local baseline=turnsFor(threshold-stock,baseRate)
    if not baseline or baseline~=city.turnsUntilGrowth or baseline~=row.baselineFirstGrowthTurn then
        return nil,"baseline_growth_turn_mismatch"
    end
    row.baselineFoodPerTurn=baseRate
    if baseline>=0 and baseline<=delay then return baseline,"growth_before_effect" end
    local multiplier=overall
    if (row.deltaHousing or 0)~=0 or (row.deltaAmenities or 0)~=0 then
        local housing,bonus,other=city.housingGrowthModifier,city.happinessGrowthModifier,city.otherGrowthModifier
        if not nonnegative(housing) or not C.Finite(bonus) or not C.Finite(other)
            or not near(math.max(1+bonus/100+other,0)*housing,overall) then
            return nil,"baseline_growth_multiplier_mismatch"
        end
        if (row.deltaHousing or 0)~=0 then
            local band=housingBands(rules)
            if not band or not integral(city.population) or city.population<1
                or not C.Finite(row.baselineHousing) or not C.Finite(row.candidateHousing)
                or not near(band(row.baselineHousing-city.population),housing) then
                return nil,"housing_band_missing_or_mismatched"
            end
            housing=band(row.candidateHousing-city.population)
            if not housing then return nil,"fractional_housing_unmodelled" end
        end
        if (row.deltaAmenities or 0)~=0 then
            local before=happinessBand(rules,row.baselineNetAmenities)
            local after=happinessBand(rules,row.candidateNetAmenities)
            if not before or not after or not near(before.GrowthModifier,bonus)
                or not near(before.NonFoodYieldModifier,city.happinessYieldModifier) then
                return nil,"happiness_band_missing_or_mismatched"
            end
            row.baselineHappinessType=before.HappinessType
            row.candidateHappinessType=after.HappinessType
            row.nonFoodYieldPercentagePoints=after.NonFoodYieldModifier-before.NonFoodYieldModifier
            bonus=after.GrowthModifier
        end
        multiplier=math.max(1+bonus/100+other,0)*housing
        row.candidateHousingMultiplier=housing
        row.candidateHappinessGrowthPercent=bonus
    end
    local rate=(surplus+food)*multiplier
    local remaining=threshold-stock-delay*baseRate
    if not nonnegative(rate) or remaining<=0 then return nil,"invalid_growth_rate" end
    row.candidateFoodPerTurn=rate
    row.foodRemainingAtCompletion=remaining
    local turns=turnsFor(remaining,rate)
    if duration and turns and (turns<0 or turns>duration) then
        -- A finite effect expires before the first birth. Restore the original rate.
        remaining=remaining-duration*rate
        delay=delay+duration
        turns=turnsFor(remaining,baseRate)
        row.resumesBaselineAfterTurn=delay
    end
    if not turns then return nil,"invalid_growth_rate" end
    return turns<0 and -1 or delay+turns,"static_food_first_birth"
end
local function populationProjection(result,snapshot,options,horizon,completionTurn,rules,duration)
    local effects,summary={},{}
    local plans=options.populationPlan
    if plans~=nil and type(plans)~="table" then
        C.Issue(result,"invalid_population_plan","forecast")
        plans=nil
    end
    local delta=result.delta or {}
    local globalGrowthChange=unattributed(delta,"recurring","YIELD_FOOD")
        or unattributed(delta,"metrics","HOUSING") or unattributed(delta,"metrics","AMENITIES")
    local transient=(delta.oneTime or {}).YIELD_FOOD or 0
    local unsupportedTiming=transient~=0 or ((delta.oneTime or {}).POPULATION or 0)~=0
        or ((delta.duringConstruction or {}).YIELD_FOOD or 0)~=0
        or ((delta.metrics or {}).AMENITIES_DURING_CONSTRUCTION or 0)~=0
    for _,id in ipairs(C.Keys(snapshot.cities or {})) do
        local city=snapshot.cities[id]
        local part=delta.byCity and (delta.byCity[tostring(id)] or delta.byCity[id]) or {}
        local recurring=part.recurring or {};local metrics=part.metrics or {}
        local affected=globalGrowthChange or unsupportedTiming or (recurring.YIELD_FOOD or 0)~=0
            or (metrics.HOUSING or 0)~=0 or (metrics.AMENITIES or 0)~=0
        local plan=plans and (plans[id] or plans[tostring(id)])
        local baseline=firstGrowthTurn(city.turnsUntilGrowth)
        if plan~=nil and type(plan)~="table" then
            C.Issue(result,"invalid_population_plan","forecast",tostring(id));plan=nil
        end
        if plan and plan.baselineFirstGrowthTurn~=nil then
            baseline=firstGrowthTurn(plan.baselineFirstGrowthTurn)
            if baseline==nil then C.Issue(result,"invalid_population_growth_turn","forecast",tostring(id)) end
        end
        local candidate=baseline
        if affected then candidate=nil end
        if plan and plan.candidateFirstGrowthTurn~=nil then
            candidate=firstGrowthTurn(plan.candidateFirstGrowthTurn)
            if candidate==nil then C.Issue(result,"invalid_population_growth_turn","forecast",tostring(id)) end
        end
        if baseline==nil and (affected or plan and plan.candidateFirstGrowthTurn~=nil) then
            -- A caller-supplied candidate growth turn cannot establish the
            -- marginal effect without the current branch's growth turn.
            C.Issue(result,"baseline_growth_unknown","forecast",tostring(id))
        end
        local row={cityID=id,baselineFirstGrowthTurn=baseline,candidateFirstGrowthTurn=candidate,
            status=baseline==nil and "baseline_growth_unknown" or "baseline_only",
            assignmentAssumption="current_workers_unchanged"}
        -- Direct state changes are kept separate from their projected consequences.
        local function metric(name,observed,key)
            local change=metrics[key]
            if C.Finite(observed) then row["baseline"..name]=observed end
            if C.Finite(change) then row["delta"..name]=change end
            if C.Finite(observed) and C.Finite(change) then
                row["candidate"..name]=observed+change
            elseif change==nil and C.Finite(observed) and not globalGrowthChange then
                row["candidate"..name]=observed
                row["delta"..name]=0
            end
        end
        metric("Housing",city.housing,"HOUSING")
        metric("Amenities",city.amenities,"AMENITIES")
        metric("NetAmenities",city.netAmenities,"AMENITIES")
        row.metricsEffectiveFromTurn=completionTurn+1
        if row.deltaAmenities and row.deltaAmenities~=0 and not globalGrowthChange
            and snapshot.metadata and snapshot.metadata.visibilityScope=="player" and city.owner==snapshot.playerID
            and snapshot.playerID~=nil and rules and rules.Happinesses_XP1 then
            row.amenityLoyalty=loyalty(rules,city,row)
            if not row.amenityLoyalty then row.amenityLoyaltyStatus="unknown" end
        end
        if plan and plan.candidateFirstGrowthTurn~=nil then
            row.growthSource="caller_plan"
        elseif affected then
            if globalGrowthChange then row.growthReason="unattributed_growth_change"
            elseif unsupportedTiming or options.chain~=nil or (result.timing or {}).routeBranch then
                row.growthReason="growth_timing_unmodelled"
            elseif not snapshot.metadata or snapshot.metadata.visibilityScope~="player"
                or snapshot.playerID==nil or city.owner~=snapshot.playerID then
                row.growthReason="growth_visibility_unknown"
            else
                candidate,row.growthReason=firstBirth(row,city,recurring.YIELD_FOOD or 0,
                    completionTurn,duration,rules)
                if candidate~=nil then
                    row.candidateFirstGrowthTurn=candidate
                    row.growthSource="static_first_growth_prediction"
                    C.Issue(result,"first_growth_projection_unverified","forecast",tostring(id),"note")
                end
            end
        end
        local premature=completionTurn>0 and baseline~=nil and candidate~=nil
            and baseline~=candidate
            and (baseline>=0 and baseline<=completionTurn
                or candidate>=0 and candidate<=completionTurn)
        if premature then
            row.status="invalid_growth_timing"
            C.Issue(result,"population_plan_before_completion","forecast",tostring(id))
        elseif affected and candidate==nil then
            row.status="unknown_growth_response"
            C.Issue(result,"growth_response_unknown","forecast",tostring(id))
        elseif candidate~=nil and baseline~=nil and candidate~=baseline then
            local yields=plan and plan.newCitizenYields
            if not validMap(yields) or yields==nil then
                row.status="unknown_citizen_assignment"
                C.Issue(result,"population_assignment_unknown","forecast",tostring(id))
            else
                row.status=row.growthSource=="caller_plan" and "caller_modelled_first_growth"
                    or "predicted_first_growth_with_caller_assignment"
                row.assignmentAssumption="caller_new_citizen_yields"
                for turn=1,horizon do
                    local candidateHas=candidate>=0 and turn>candidate
                    local baselineHas=baseline>=0 and turn>baseline
                    if candidateHas~=baselineHas then
                        effects[turn]=effects[turn] or {}
                        addScaled(effects[turn],yields,candidateHas and 1 or -1)
                    end
                end
            end
        elseif candidate~=nil and baseline~=nil then
            row.status="same_first_growth_assumed"
        end
        summary[#summary+1]=row
    end
    return effects,summary
end
local COST_ALIASES={production="YIELD_PRODUCTION",gold="YIELD_GOLD",faith="YIELD_FAITH",
    builderCharges="BUILDER_CHARGES"}
local function costTotals(r)
    local once={}
    if r.costs~=nil and type(r.costs)~="table" then return nil,"invalid_costs" end
    for k,v in pairs(r.costs or {}) do
        if type(k)~="string" then return nil,"invalid_cost_key" end
        if k=="maintenancePerTurn" then
            -- This is already a negative recurring gold contribution.
            if not nonnegative(v) then return nil,"invalid_maintenance_cost" end
        elseif k=="resources" or k=="resourceConsumption" then
            if type(v)~="table" then return nil,"invalid_resource_costs" end
            for resource,quantity in pairs(v) do
                if type(resource)~="string" or not resource:match("^RESOURCE_[%w_]+$")
                    or not nonnegative(quantity) then return nil,"invalid_resource_cost" end
                C.Add(once,resource,quantity)
            end
        elseif k=="buildingConsumption" then
            if type(v)~="table" then return nil,"invalid_building_costs" end
            for building,quantity in pairs(v) do
                if type(building)~="string" or not building:match("^BUILDING_[%w_]+$")
                    or not nonnegative(quantity) then return nil,"invalid_building_cost" end
            end
            -- The building is consumed by a project operation. Its precise
            -- deduction turn and post-consumption city effects need parity.
            return nil,"building_consumption_timing_unknown"
        else
            local unit=COST_ALIASES[k] or k
            if COST_ALIASES[k] and r.costs[unit]~=nil then return nil,"duplicate_cost_currency:"..unit end
            if not nonnegative(v) then return nil,"invalid_cost:"..k end
            C.Add(once,unit,v)
        end
    end
    return once
end
local function completion(r,s,options)
    local override=options and options.completionTurns
    if override~=nil then
        if not nonnegative(override) or override~=math.floor(override) or override>1000 then
            return nil,"invalid_completion_override"
        end
        return override,"caller_completion_time"
    end
    local n=r.timing and r.timing.completionTurns
    if nonnegative(n) then return math.ceil(n),"candidate" end
    local prod=r.costs and (r.costs.YIELD_PRODUCTION or r.costs.production)
    local city=s.cities and r.candidate and s.cities[r.candidate.cityID]
    local rate=city and (city.production or city.yields and city.yields.YIELD_PRODUCTION)
    if prod==nil then
        local kind=r.candidate and r.candidate.kind
        local currency=kind=="Technology" and "YIELD_SCIENCE" or kind=="Civic" and "YIELD_CULTURE" or nil
        if currency then
            local cost=r.costs and r.costs[currency]
            if not nonnegative(cost) then return nil,"research_cost_unknown" end
            if cost==0 then return 0,"research_complete" end
            local rates=s.player and s.player.researchRates
            if rates then
                local actual=rates[currency]
                if not C.Finite(actual) or actual<=0 then return nil,"research_rate_unknown" end
                return math.ceil(cost/actual),"observed_empire_"..currency
            end
            local output=0
            for _,c in pairs(s.cities or {}) do
                local y=c.yields and c.yields[currency]
                if not C.Finite(y) then return nil,"research_rate_unknown" end
                output=output+y
            end
            if output<=0 then return nil,"research_rate_unknown" end
            return math.ceil(cost/output),"current_empire_"..currency
        end
        local instant={Population=true,Policy=true,Government=true,Belief=true,
            Envoy=true,Improvement=true,TradeRoute=true,
            FeatureRemoval=true,ResourceHarvest=true}
        if instant[kind] then return 0,"immediate_action_assumption" end
        return nil,"completion_time_unknown"
    end
    if nonnegative(prod) and prod==0 then return 0,"no_remaining_production" end
    if nonnegative(prod) and C.Finite(rate) and rate>0 then return math.ceil(prod/rate),"current_production_rate" end
    return nil,"completion_time_unknown"
end
local function duration(r,options)
    local override=options and options.durationTurns
    if override~=nil then
        if not nonnegative(override) or override~=math.floor(override) or override>1000 then
            return nil,"invalid_duration_override"
        end
        return override,"caller_duration"
    end
    local observed=r.timing and (r.timing.durationTurns
        or r.timing.routeBranch and r.timing.routeBranch.newDurationTurns)
    if observed~=nil then
        if not nonnegative(observed) or observed~=math.floor(observed) or observed>1000 then
            return nil,"invalid_candidate_duration"
        end
        return observed,"candidate_duration"
    end
    if r.candidate and r.candidate.kind=="TradeRoute" then return nil,"duration_unknown" end
    return nil,"maintained_for_horizon"
end
local function validRouteBranch(r,branch)
    if type(branch)~="table" or type(branch.newYields)~="table"
        or type(branch.oldYields)~="table" then return false end
    for _,key in ipairs(C.YIELDS) do
        local newer,older=branch.newYields[key],branch.oldYields[key]
        if not C.Finite(newer) or not C.Finite(older) then return false end
        local marginal=r.delta and r.delta.recurring and r.delta.recurring[key] or 0
        if not C.Finite(marginal) or math.abs(newer-older-marginal)>0.000001 then return false end
    end
    local allowed={};for _,key in ipairs(C.YIELDS) do allowed[key]=true end
    for key,value in pairs(r.delta and r.delta.recurring or {}) do
        if not allowed[key] and value~=0 then return false end
    end
    local newer,older=branch.newDurationTurns,branch.oldRemainingTurns
    return nonnegative(newer) and newer==math.floor(newer) and newer<=1000
        and nonnegative(older) and older==math.floor(older) and older<=1000
end
local function appendIssues(result,items)
    for _,v in ipairs(items) do C.Issue(result,v.code,v.source,v.detail,"note") end
end
function F.Apply(result,snapshot,options,rules)
    options=options or {}
    for key,n in pairs(result.delta.metrics or {}) do
        if C.Finite(n) and n~=0 then C.Issue(result,"metric_future_effect_unmodelled","forecast",key) end
    end
    for key,n in pairs(result.delta.oneTime or {}) do
        if n~=0 and (key=="POPULATION" or key=="GOVERNOR_TITLES" or key=="ENVOYS") then
            C.Issue(result,"one_time_followup_unmodelled","forecast",key)
        end
    end
    local speed=snapshot.speedCostMultiplier
    local horizon=options.horizonTurns
    if horizon==nil then
        if not C.Finite(speed) or speed<=0 then
            C.Issue(result,"game_speed_unknown","forecast")
            result.forecast={status="unknown",reason="game_speed_unknown"};return result
        end
        horizon=math.ceil(20*speed/100)
    end
    if not nonnegative(horizon) or horizon<1 or horizon>1000 or horizon~=math.floor(horizon) then
        C.Issue(result,"invalid_horizon","forecast")
        result.forecast={status="unknown",reason="invalid_horizon"};return result
    end
    local delay,delaySource=completion(result,snapshot,options)
    if delay==nil then
        local reason=delaySource or "completion_time_unknown"
        C.Issue(result,reason,"forecast")
        result.forecast={status="unknown",reason=reason,horizonTurns=horizon};return result
    end
    local params=result.candidate and result.candidate.parameters or {}
    local replacing=result.candidate and result.candidate.kind=="TradeRoute"
        and (params.replacesRoute~=nil or params.replacesRouteIndex~=nil)
    local routeBranch=replacing and result.timing and result.timing.routeBranch or nil
    if replacing and not validRouteBranch(result,routeBranch) then
        -- A net one-turn delta cannot be extended across two route lifetimes.
        C.Issue(result,"route_replacement_trajectory_unknown","forecast")
        result.forecast={status="unknown",reason="route_replacement_trajectory_unknown",
            horizonTurns=horizon,completionTurns=delay,completionSource=delaySource};return result
    end
    local recurringDuration,durationSource=duration(result,options)
    if durationSource=="duration_unknown" or durationSource=="invalid_duration_override"
        or durationSource=="invalid_candidate_duration" then
        C.Issue(result,durationSource,"forecast")
        result.forecast={status="unknown",reason=durationSource,horizonTurns=horizon,
            completionTurns=delay,completionSource=delaySource};return result
    end
    local cost,costError=costTotals(result)
    if not cost then
        C.Issue(result,"cost_unknown","forecast",costError)
        result.forecast={status="unknown",reason=costError,horizonTurns=horizon};return result
    end
    local recurring=mapCopy(result.delta.recurring)
    local oneTime=mapCopy(result.delta.oneTime)
    local during=mapCopy(result.delta.duringConstruction)
    local constructionCost,upfrontCost={},{}
    for unit,amount in pairs(cost) do
        if unit=="YIELD_PRODUCTION" and delay>0 then constructionCost[unit]=amount
        else upfrontCost[unit]=amount end
    end
    local populationEffects,populationSummary=populationProjection(result,snapshot,options,horizon,delay,rules,recurringDuration)
    local projected={};local series={};local cumulative={}
    local assumptions={"static_current_state","candidate_effect_starts_after_completion","one_time_effect_on_completion",
        "no_future_policy_or_technology_changes","current_workers_unchanged","first_growth_only",
        "cost_is_opportunity_spend","production_cost_evenly_spread","other_costs_on_first_turn"}
    if options.populationPlan then assumptions[#assumptions+1]="caller_population_plan" end
    for _,city in ipairs(populationSummary) do
        if city.growthSource=="static_first_growth_prediction" then
            assumptions[#assumptions+1]="constant_surplus_and_modifiers_between_events"
            assumptions[#assumptions+1]="continuous_food_no_engine_rounding"
            break
        end
    end
    if delaySource=="caller_completion_time" then assumptions[#assumptions+1]="caller_completion_time" end
    if durationSource=="caller_duration" then assumptions[#assumptions+1]="caller_duration" end
    if options.chain then
        if type(options.chain)~="table" then
            C.Issue(result,"invalid_chain","forecast")
        else
            for _,step in ipairs(options.chain) do
                if type(step)=="table" and nonnegative(step.startTurn) and step.startTurn>=1
                    and step.startTurn==math.floor(step.startTurn) and type(step.recurring)=="table"
                    and validMap(step.recurring) and validMap(step.oneTime)
                    and validCostMap(step.costs) then
                    projected[#projected+1]={startTurn=math.ceil(step.startTurn),recurring=mapCopy(step.recurring),
                        oneTime=mapCopy(step.oneTime),costs=mapCopy(step.costs)}
                else C.Issue(result,"chain_step_unknown","forecast") end
            end
            assumptions[#assumptions+1]="explicit_chain_only"
        end
    end
    local weights=options.weights
    local scoreIssue={};local cumulativeScore=0;local payoff=nil;local scoreKnown=type(weights)=="table"
    -- Prices are deliberately optional: raw physical yields remain usable.
    local totalCost=scoreKnown and weighted(cost,weights,scoreIssue,"cost") or nil
    if scoreKnown and totalCost==nil then scoreKnown=false end
    local estimatedCost=mapCopy(cost)
    for turn=1,horizon do
        local change={}
        if turn<=delay then add(change,during) end
        if routeBranch then
            if turn>delay and turn<=delay+recurringDuration then add(change,routeBranch.newYields) end
            if turn>delay and turn<=routeBranch.oldRemainingTurns then
                addScaled(change,routeBranch.oldYields,-1)
            end
        elseif turn>delay and (recurringDuration==nil or turn<=delay+recurringDuration) then
            add(change,recurring)
        end
        add(change,populationEffects[turn])
        if turn==delay or (delay==0 and turn==1) then add(change,oneTime) end
        if delay>0 and turn<=delay then addScaled(change,constructionCost,-1/delay) end
        if turn==1 then addScaled(change,upfrontCost,-1) end
        for _,step in ipairs(projected) do
            if turn>=step.startTurn then add(change,step.recurring) end
            if turn==step.startTurn then add(change,step.oneTime);addScaled(change,step.costs,-1) end
        end
        add(cumulative,change)
        local row={turn=turn,delta=change,cumulative=mapCopy(cumulative)}
        if scoreKnown then
            local n=weighted(change,weights,scoreIssue,"turn:"..turn)
            if n then
                cumulativeScore=cumulativeScore+n
                row.weightedDelta=n;row.weightedCumulative=cumulativeScore
                if not payoff and cumulativeScore>=0 and turn>=delay then payoff=turn end
            else scoreKnown=false end
        end
        series[#series+1]=row
    end
    appendIssues(result,scoreIssue)
    local status="forecast"
    if not result.coverage.complete then status="partial_forecast" end
    local payback={status="unpriced"}
    if type(weights)=="table" then
        if not scoreKnown then payback={status="unknown",reason="missing_price",incompleteInputs=not result.coverage.complete}
        elseif not result.coverage.complete then payback={status="unknown",reason="incomplete_inputs"}
        elseif payoff then payback={status="repaid",turn=payoff}
        else payback={status="not_within_horizon"} end
    end
    result.forecast={status=status,horizonTurns=horizon,completionTurns=delay,completionSource=delaySource,
        durationTurns=recurringDuration,durationSource=durationSource,
        inputProvenance=(options.chain~=nil or options.populationPlan~=nil or options.fertilityEvent~=nil
            or options.completionTurns~=nil or options.durationTurns~=nil)
            and "caller_modelled" or "observed_or_rule",
        assumptions=assumptions,yearly=series,netByYield=mapCopy(cumulative),costs=estimatedCost,
        population=populationSummary,
        score=scoreKnown and result.coverage.complete and cumulativeScore or nil,
        partialWeightedScore=scoreKnown and not result.coverage.complete and cumulativeScore or nil,
        payback=payback,
        weights=weights and C.Copy(weights) or nil,validation="model_prediction_not_observed"}
    return result
end
return F
