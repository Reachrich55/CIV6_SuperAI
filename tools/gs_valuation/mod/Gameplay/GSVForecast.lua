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
    if not C.Finite(total) or total==0 then return false end
    local attributed=0
    for _,part in pairs(delta.byCity or {}) do
        local value=part[bucket] and part[bucket][key]
        if C.Finite(value) then attributed=attributed+value end
    end
    return math.abs(total-attributed)>0.000001
end
local function populationProjection(result,snapshot,options,horizon,completionTurn)
    local effects,summary={},{}
    local plans=options.populationPlan
    if plans~=nil and type(plans)~="table" then
        C.Issue(result,"invalid_population_plan","forecast")
        plans=nil
    end
    local delta=result.delta or {}
    local globalGrowthChange=unattributed(delta,"recurring","YIELD_FOOD")
        or unattributed(delta,"metrics","HOUSING") or unattributed(delta,"metrics","AMENITIES")
    for id,city in pairs(snapshot.cities or {}) do
        local part=delta.byCity and (delta.byCity[tostring(id)] or delta.byCity[id]) or {}
        local recurring=part.recurring or {};local metrics=part.metrics or {}
        local affected=globalGrowthChange or (recurring.YIELD_FOOD or 0)~=0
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
        -- Project the directly modelled city metrics after construction. A
        -- changed threshold alone does not identify the engine's food growth
        -- response, so the citizen branch below still needs a caller plan.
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
                row.status="caller_modelled_first_growth"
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
function F.Apply(result,snapshot,options)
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
    local populationEffects,populationSummary=populationProjection(result,snapshot,options,horizon,delay)
    local projected={};local series={};local cumulative={}
    local assumptions={"static_current_state","candidate_effect_starts_after_completion","one_time_effect_on_completion",
        "no_future_policy_or_technology_changes","current_workers_unchanged","first_growth_only",
        "cost_is_opportunity_spend","production_cost_evenly_spread","other_costs_on_first_turn"}
    if options.populationPlan then assumptions[#assumptions+1]="caller_population_plan" end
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
        if not scoreKnown or not result.coverage.complete then payback={status="unknown",reason="incomplete_or_unpriced_inputs"}
        elseif payoff then payback={status="repaid",turn=payoff}
        else payback={status="not_within_horizon"} end
    end
    result.forecast={status=status,horizonTurns=horizon,completionTurns=delay,completionSource=delaySource,
        durationTurns=recurringDuration,durationSource=durationSource,
        inputProvenance=(options.chain~=nil or options.populationPlan~=nil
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
