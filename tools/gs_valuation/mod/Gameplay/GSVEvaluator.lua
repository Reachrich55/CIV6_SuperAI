-- GS economic marginal-value model. All inputs and outputs are plain data.
-- Static handlers describe possible rule effects; they are not game validation.
-- @supports-table Buildings
-- @supports-table Buildings_XP2
-- @supports-table Building_YieldChanges
-- @supports-table Building_YieldChangesBonusWithPower
-- @supports-table Building_YieldsPerEra
-- @supports-table Building_GreatPersonPoints
-- @supports-table Districts
-- @supports-table District_GreatPersonPoints
-- @supports-table Improvements
-- @supports-table Improvement_YieldChanges
-- @supports-table Improvement_BonusYieldChanges
-- @supports-table Improvement_Tourism
-- @supports-table Feature_Removes
-- @supports-table Resource_Harvests
-- @supports-table Feature_YieldChanges
-- @supports-table Resource_YieldChanges
-- @supports-table Projects
-- @supports-table Project_YieldConversions
-- @supports-table Project_BuildingCosts
-- @supports-table Project_GreatPersonPoints
-- @supports-table District_TradeRouteYields
-- @supports-table Technologies
-- @supports-table Civics
-- @supports-table Policies
-- @supports-table Governments
-- @supports-table GovernorPromotions
-- @supports-table Beliefs
-- @supports-table GreatPersonIndividuals
-- @supports-effect EFFECT_ATTACH_MODIFIER
GSVEvaluator={}
local E,C,Q=GSVEvaluator,GSVCore,GSVRequirements
local six={YIELD_FOOD=true,YIELD_PRODUCTION=true,YIELD_GOLD=true,YIELD_SCIENCE=true,YIELD_CULTURE=true,YIELD_FAITH=true}
local roots={Building={"Buildings","BuildingType","BuildingModifiers"},Wonder={"Buildings","BuildingType","BuildingModifiers"},
 District={"Districts","DistrictType","DistrictModifiers"},Improvement={"Improvements","ImprovementType","ImprovementModifiers"},
 Project={"Projects","ProjectType","ProjectCompletionModifiers"},Technology={"Technologies","TechnologyType","TechnologyModifiers"},
 Civic={"Civics","CivicType","CivicModifiers"},Policy={"Policies","PolicyType","PolicyModifiers"},
 Government={"Governments","GovernmentType","GovernmentModifiers"},Governor={"GovernorPromotions","GovernorPromotionType","GovernorPromotionModifiers"},
 Belief={"Beliefs","BeliefType","BeliefModifiers"},GreatPerson={"GreatPersonIndividuals","GreatPersonIndividualType","GreatPersonIndividualBirthModifiers"}}
local playerRoot={Technology=true,Civic=true,Policy=true,Government=true,Belief=true,GreatPerson=true}
local function issue(r,code,source,detail) C.Issue(r,code,source,detail) end
local function add(r,bucket,key,n,source,cityID,plotID)
    if not C.Finite(n) then issue(r,"missing_or_invalid_amount",source,key);return end
    -- An already consumed grant does not disappear when a policy or government
    -- is replaced. Only active recurring effects and capacities are removed.
    if r._replacementBaseline and bucket=="oneTime" then return end
    C.Add(r.delta[bucket],key,n)
    if cityID~=nil then
        local id=tostring(cityID)
        local c=r.delta.byCity[id] or {};r.delta.byCity[id]=c
        local part=c[bucket] or {};c[bucket]=part;C.Add(part,key,n)
    end
    if plotID~=nil then
        local id=tostring(plotID)
        local p=r.delta.byPlot[id] or {};r.delta.byPlot[id]=p
        local part=p[bucket] or {};p[bucket]=part;C.Add(part,key,n)
    end
    r.breakdown[#r.breakdown+1]={source=source,bucket=bucket,key=key,amount=n,cityID=cityID,plotID=plotID}
end
local function value(row,key) return tonumber(row and row[key]) end
local function known(s,key)
    if not key then return true end
    if s.knownTechs and s.knownTechs[key]~=nil then return s.knownTechs[key]==true end
end
local function civic(s,key)
    if not key then return true end
    if s.knownCivics and s.knownCivics[key]~=nil then return s.knownCivics[key]==true end
end
local function hasUnlock(s,row)
    local tech,civ=known(s,row.PrereqTech),civic(s,row.PrereqCivic)
    local obsoleteTech,obsoleteCivic=false,false
    if row.ObsoleteTech then obsoleteTech=known(s,row.ObsoleteTech) end
    if row.ObsoleteCivic then obsoleteCivic=civic(s,row.ObsoleteCivic) end
    if tech==false or civ==false or obsoleteTech==true or obsoleteCivic==true then return false end
    if tech==nil or civ==nil or obsoleteTech==nil or obsoleteCivic==nil then return nil end
    return true
end
local function tableYields(r,rules,tableName,field,key,amount,cityID,plotID)
    for _,row in ipairs(C.Rows(rules,tableName,field,key)) do
        local enabled=hasUnlock(r._snapshot,row)
        if enabled==nil then issue(r,"unlock_state_unknown",tableName,key)
        elseif enabled then
            local n=value(row,amount)
            if n then add(r,"recurring",row.YieldType,n,tableName..":"..key,cityID,plotID)
            else issue(r,"invalid_rule_amount",tableName,key) end
        end
    end
end
local function staticRow(r,rules,tableName,field,key,cityID,regional,deferHousing)
    local row=C.Row(rules,tableName,field,key)
    if not row then issue(r,"missing_rule",tableName,key);return end
    local function number(name)
        local raw=row[name]
        if raw==nil then return nil end
        local n=tonumber(raw)
        if not C.Finite(n) then issue(r,"invalid_static_rule_amount",tableName..":"..key,name);return nil end
        return n
    end
    local housing=number("Housing")
    if housing and housing~=0 and not deferHousing then
        local divisor=1
        if tableName=="Improvements" then
            local tiles=row.TilesRequired==nil and 1 or number("TilesRequired")
            if not tiles or tiles<=0 then
                issue(r,"improvement_housing_divisor_unknown",tableName,key)
                housing=nil
            else divisor=tiles end
        end
        if housing then add(r,"metrics","HOUSING",housing/divisor,tableName..":"..key,cityID) end
    end
    local amenities=number("Entertainment")
    if not regional and amenities and amenities~=0 then add(r,"metrics","AMENITIES",amenities,tableName..":"..key,cityID) end
    local maintenance=number("Maintenance")
    if maintenance and maintenance~=0 then
        if maintenance<0 then issue(r,"invalid_static_rule_amount",tableName..":"..key,"Maintenance")
        else
            add(r,"recurring","YIELD_GOLD",-maintenance,tableName..":"..key..":maintenance",cityID)
            r.costs.maintenancePerTurn=(r.costs.maintenancePerTurn or 0)+maintenance
        end
    end
    local slots=number("CitizenSlots")
    if slots then
        if slots<0 then issue(r,"invalid_static_rule_amount",tableName..":"..key,"CitizenSlots")
        elseif slots>0 then add(r,"metrics","CITIZEN_SLOTS",slots,tableName..":"..key,cityID) end
    end
    return row
end
local function points(r,rules,tableName,field,key,cityID,bucket)
    for _,row in ipairs(C.Rows(rules,tableName,field,key)) do
        local n=value(row,"PointsPerTurn") or value(row,"Points")
        if n and row.GreatPersonClassType then
            add(r,bucket or "recurring",row.GreatPersonClassType.."_POINTS",n,tableName..":"..key,cityID)
        else issue(r,"invalid_point_rule",tableName,key) end
    end
end
local function cityContexts(s) local out={};for _,k in ipairs(C.Keys(s.cities or {})) do out[#out+1]=s.cities[k] end;return out end
local function amount(a) return tonumber(a.Amount or a.YieldChange or a.Delta or a.PointsPerTurn) end
local effect={}
E.Effects=effect
local function potential(r,kind,source,details,reason)
    local row={kind=kind,source=source,direction=r._replacementBaseline and -1 or 1,
        status="rule_potential_not_settled"}
    for key,value in pairs(details or {}) do
        if type(value)=="string" or type(value)=="boolean" or C.Finite(value) then row[key]=value end
    end
    r.rulePotentials=r.rulePotentials or {}
    r.rulePotentials[#r.rulePotentials+1]=row
    issue(r,reason or "effect_downstream_unresolved",source)
end
local function yieldEffect(bucket,scale)
    return function(r,_,_,a,x,source)
        local n=amount(a)
        if not n or not a.YieldType then issue(r,"invalid_modifier_arguments",source);return end
        add(r,bucket,a.YieldType,n*(scale and scale(x) or 1),source,x.city and x.city.id,x.plot and x.plot.id)
    end
end
-- @supports-effect EFFECT_ADJUST_CITY_YIELD_CHANGE
effect.EFFECT_ADJUST_CITY_YIELD_CHANGE=yieldEffect("recurring")
-- @supports-effect EFFECT_ADJUST_PLAYER_YIELD_CHANGE
effect.EFFECT_ADJUST_PLAYER_YIELD_CHANGE=yieldEffect("recurring")
-- @supports-effect EFFECT_ADJUST_CITY_ALL_YIELDS_CHANGE
effect.EFFECT_ADJUST_CITY_ALL_YIELDS_CHANGE=function(r,_,_,a,x,source)
    local n=amount(a)
    if not n or not x.city then issue(r,"all_yields_city_context_unknown",source);return end
    for _,yieldType in ipairs(C.YIELDS) do add(r,"recurring",yieldType,n,source,x.city.id) end
end
-- @supports-effect EFFECT_GRANT_YIELD
effect.EFFECT_GRANT_YIELD=yieldEffect("oneTime")
-- @supports-effect EFFECT_ADJUST_CITY_YIELD_PER_POPULATION
effect.EFFECT_ADJUST_CITY_YIELD_PER_POPULATION=function(r,_,_,a,x,source)
    local n=amount(a)
    if n and a.YieldType and x.city and C.Finite(x.city.population) then
        add(r,"recurring",a.YieldType,n*x.city.population,source,x.city.id)
    else issue(r,"population_or_yield_unknown",source) end
end
-- @supports-effect EFFECT_ADJUST_PLOT_YIELD
effect.EFFECT_ADJUST_PLOT_YIELD=function(r,_,_,a,x,source)
    local n=amount(a);if not n or not a.YieldType or not x.plot then issue(r,"plot_modifier_context_unknown",source);return end
    if x.plot.worked==nil then issue(r,"plot_worker_count_unknown",source,x.plot.id);return end
    if x.plot.worked>0 then add(r,"recurring",a.YieldType,n*x.plot.worked,source,x.plot.cityID,x.plot.id)
    else add(r,"metrics",a.YieldType.."_UNWORKED_POTENTIAL",n,source,x.plot.cityID,x.plot.id) end
end
-- @supports-effect EFFECT_ADJUST_CITY_YIELD_MODIFIER
effect.EFFECT_ADJUST_CITY_YIELD_MODIFIER=function(r,_,_,a,x,source)
    local n=amount(a)
    local base=x.city and x.city.yieldBases and x.city.yieldBases[a.YieldType]
    if n and base and a.YieldType then add(r,"recurring",a.YieldType,base*n/100,source,x.city.id)
    else issue(r,"modifier_base_unknown",source,a.YieldType) end
end
-- @supports-effect EFFECT_ADJUST_GREAT_PERSON_POINTS
effect.EFFECT_ADJUST_GREAT_PERSON_POINTS=function(r,_,_,a,x,source)
    local n=amount(a)
    if n and a.GreatPersonClassType then add(r,"recurring",a.GreatPersonClassType.."_POINTS",n,source,x.city and x.city.id)
    else issue(r,"great_person_class_unknown",source) end
end
-- @supports-effect EFFECT_ADJUST_INFLUENCE_POINTS_PER_TURN
effect.EFFECT_ADJUST_INFLUENCE_POINTS_PER_TURN=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"recurring","INFLUENCE_POINTS",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_PLAYER_EXTRA_FAVOR_PER_TURN
effect.EFFECT_ADJUST_PLAYER_EXTRA_FAVOR_PER_TURN=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"recurring","DIPLOMATIC_FAVOR",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADD_PLAYER_FAVOR
effect.EFFECT_ADD_PLAYER_FAVOR=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"oneTime","DIPLOMATIC_FAVOR",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_GRANT_INFLUENCE_TOKEN
effect.EFFECT_GRANT_INFLUENCE_TOKEN=function(r,_,_,a,x,source)
    local n=amount(a) or 1;add(r,"oneTime","ENVOYS",n,source,x.city and x.city.id)
end
-- @supports-effect EFFECT_GRANT_UNIT_IN_CITY
effect.EFFECT_GRANT_UNIT_IN_CITY=function(r,_,_,a,x,source)
    local n=amount(a)
    if not C.Finite(n) or n<0 or n~=math.floor(n) or type(a.UnitType)~="string"
        or not a.UnitType:match("^UNIT_[A-Z0-9_]+$") then
        issue(r,"granted_unit_arguments_unknown",source);return
    end
    if not x.city then issue(r,"granted_unit_spawn_city_unknown",source,a.UnitType);return end
    -- Preserve the unit as an unpriced asset. A unit's production price is not
    -- an automatically realised yield and may depend on replacement rules.
    add(r,"oneTime","GRANTED_"..a.UnitType,n,source,x.city.id)
end
-- @supports-effect EFFECT_ADJUST_PLAYER_GOVERNOR_POINTS
effect.EFFECT_ADJUST_PLAYER_GOVERNOR_POINTS=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"oneTime","GOVERNOR_TITLES",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_CITY_POPULATION
effect.EFFECT_ADJUST_CITY_POPULATION=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"oneTime","POPULATION",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_CITY_IDENTITY_PER_TURN
effect.EFFECT_ADJUST_CITY_IDENTITY_PER_TURN=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"metrics","LOYALTY_PER_TURN",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_CITY_GROWTH
effect.EFFECT_ADJUST_CITY_GROWTH=function(r,_,_,a,x,source)
    local n=amount(a)
    if not n or not x.city then issue(r,"growth_city_context_unknown",source);return end
    add(r,"metrics","GROWTH_RATE_PERCENT",n,source,x.city.id)
    issue(r,"growth_downstream_effect_unresolved",source)
end
-- @supports-effect EFFECT_ADJUST_PLAYER_GOVERNMENT_SLOT_TYPE
effect.EFFECT_ADJUST_PLAYER_GOVERNMENT_SLOT_TYPE=function(r,_,_,a,x,source)
    local slot=a.GovernmentSlotType
    local short=type(slot)=="string" and slot:match("^SLOT_([A-Z_]+)$")
    if not short then issue(r,"government_slot_type_unknown",source);return end
    local n=a.Amount==nil and 1 or tonumber(a.Amount)
    if not C.Finite(n) then issue(r,"invalid_modifier_arguments",source);return end
    add(r,"metrics","GOVERNMENT_SLOT_"..short,n,source)
    issue(r,"policy_slot_followup_unmodelled",source)
end
-- @supports-effect EFFECT_ADJUST_TRADE_ROUTE_CAPACITY
effect.EFFECT_ADJUST_TRADE_ROUTE_CAPACITY=function(r,_,_,a,x,source)
    local n=amount(a)
    if n then add(r,"metrics","TRADE_ROUTE_CAPACITY",n,source,x.city and x.city.id)
    else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_PLAYER_RESOURCE_STOCKPILE_CAP
effect.EFFECT_ADJUST_PLAYER_RESOURCE_STOCKPILE_CAP=function(r,_,_,a,x,source)
    local n=amount(a)
    if n then add(r,"metrics","RESOURCE_STOCKPILE_CAP",n,source,x.city and x.city.id)
    else issue(r,"invalid_modifier_arguments",source) end
end
-- @supports-effect EFFECT_ADJUST_CITY_FREE_POWER
local freePowerSources={FREE_POWER_SOURCE_MISC=true,FREE_POWER_SOURCE_GEOTHERMAL=true,
    FREE_POWER_SOURCE_WATER=true,FREE_POWER_SOURCE_WIND=true,FREE_POWER_SOURCE_SOLAR=true}
effect.EFFECT_ADJUST_CITY_FREE_POWER=function(r,_,s,a,x,source)
    local count=0
    for key in pairs(a or {}) do
        if key~="Amount" and key~="SourceType" then
            issue(r,"free_power_rule_arguments_unknown",source);return
        end
        count=count+1
    end
    local n=tonumber(a.Amount)
    if count~=2 or not C.Finite(n) or n<=0
        or not freePowerSources[a.SourceType] then
        issue(r,"free_power_rule_arguments_unknown",source);return
    end
    local city=x.city
    if not city or city.owner~=s.playerID or not C.Finite(city.id)
        or city.id<0 or city.id~=math.floor(city.id) then
        issue(r,"free_power_city_context_unknown",source);return
    end
    local plot=x.plot
    if plot and (plot.visible~=true or plot.owner~=s.playerID
        or plot.cityID~=nil and plot.cityID~=city.id) then
        issue(r,"free_power_plot_context_unknown",source);return
    end
    -- The raw quantity is power units at a named source. Its allocation,
    -- effective supply, fuel interaction and powered yields are not settled.
    potential(r,"city_free_power_rule",source,{cityID=city.id,
        plotID=plot and plot.id,sourceType=a.SourceType,rawPowerUnits=n,
        observedCityPowered=city.powered},
        "free_power_allocation_and_downstream_unknown")
end
-- Flat great-work yield rules can be multiplied by the owned city's fully
-- observed work count. ScalingFactor needs an unmodified per-object base.
local function exactArgs(a,expected)
    local count=0
    for key in pairs(a or {}) do
        if not expected[key] then return false end
        count=count+1
    end
    local required=0;for _ in pairs(expected) do required=required+1 end
    return count==required
end
local function productionTarget(a)
    if exactArgs(a,{Amount=true,DistrictType=true})
        and type(a.DistrictType)=="string"
        and a.DistrictType:match("^DISTRICT_[A-Z0-9_]+$") then
        return "district",a.DistrictType
    end
    if exactArgs(a,{Amount=true,BuildingType=true})
        and type(a.BuildingType)=="string" and #a.BuildingType<=512 then
        local seen,items={},{}
        for token in a.BuildingType:gmatch("[^,]+") do
            if not token:match("^BUILDING_[A-Z0-9_]+$") or seen[token]
                or #items>=16 then return nil end
            seen[token]=true;items[#items+1]=token
        end
        if #items>0 and table.concat(items,",")==a.BuildingType then
            return "building",a.BuildingType
        end
    end
end
local function productionModifier(r,a,x,source,effectType,requiredKind)
    local n=tonumber(a.Amount)
    local targetKind,target=productionTarget(a)
    if not C.Finite(n) or not target or (requiredKind and targetKind~=requiredKind) then
        issue(r,"production_modifier_arguments_unknown",source);return
    end
    if not x.city or not C.Finite(x.city.id) then
        issue(r,"production_modifier_city_context_unknown",source);return
    end
    potential(r,"construction_production_modifier",source,{
        effect=effectType,cityID=x.city.id,targetKind=targetKind,
        targetTypes=target,rawPercent=n},
        "production_modifier_effective_cost_and_build_time_unknown")
end
-- @supports-effect EFFECT_ADJUST_DISTRICT_PRODUCTION
effect.EFFECT_ADJUST_DISTRICT_PRODUCTION=function(r,_,_,a,x,source)
    productionModifier(r,a,x,source,"EFFECT_ADJUST_DISTRICT_PRODUCTION","district")
end
-- @supports-effect EFFECT_ADJUST_BUILDING_PRODUCTION
effect.EFFECT_ADJUST_BUILDING_PRODUCTION=function(r,_,_,a,x,source)
    productionModifier(r,a,x,source,"EFFECT_ADJUST_BUILDING_PRODUCTION")
end
local economicUnitRoles={
    UNIT_SETTLER={formation="FORMATION_CLASS_CIVILIAN",action="found_city"},
    UNIT_BUILDER={formation="FORMATION_CLASS_CIVILIAN",action="build_improvement"},
    UNIT_MILITARY_ENGINEER={formation="FORMATION_CLASS_SUPPORT",action="build_improvement"},
}
local function economicUnitProductionRule(rules,a,source)
    local role=economicUnitRoles[a.UnitType]
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,UnitType=true}) or not role
        or not C.Finite(n) or n<=0 then return nil end
    local args=C.Rows(rules,"ModifierArguments","ModifierId",source)
    local defs=C.Rows(rules,"Modifiers","ModifierId",source)
    local def=defs[1]
    local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local units=C.Rows(rules,"Units","UnitType",a.UnitType)
    local unit=units[1]
    local seen={}
    for _,arg in ipairs(args) do
        if seen[arg.Name] or arg.Type~="ARGTYPE_IDENTITY"
            or arg.Extra~=nil or arg.SecondExtra~=nil then return nil end
        seen[arg.Name]=true
    end
    if #args~=2 or not seen.Amount or not seen.UnitType
        or #defs~=1 or def.ModifierType~="MODIFIER_PLAYER_UNITS_ADJUST_UNIT_PRODUCTION"
        or def.OwnerRequirementSetId~=nil or def.SubjectRequirementSetId~=nil
        or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
        or not (def.RunOnce==0 or def.RunOnce==false)
        or not (def.NewOnly==0 or def.NewOnly==false)
        or not (def.Permanent==0 or def.Permanent==false)
        or not (def.Repeatable==0 or def.Repeatable==false)
        or #dynamic~=1 or dynamic[1].EffectType~="EFFECT_ADJUST_UNIT_PRODUCTION"
        or dynamic[1].CollectionType~="COLLECTION_OWNER"
        or #units~=1 or not unit or unit.FormationClass~=role.formation
        or tonumber(unit.Combat)~=0 or tonumber(unit.RangedCombat)~=0 then return nil end
    local found=unit.FoundCity==1 or unit.FoundCity==true
    local charges=tonumber(unit.BuildCharges)
    if role.action=="found_city" and (not found or not C.Finite(charges) or charges~=0)
        or role.action=="build_improvement" and (not (unit.FoundCity==0 or unit.FoundCity==false)
            or not C.Finite(charges) or charges<=0 or charges~=math.floor(charges)) then
        return nil
    end
    return n,role.action
end
-- @supports-effect EFFECT_ADJUST_UNIT_PRODUCTION
effect.EFFECT_ADJUST_UNIT_PRODUCTION=function(r,rules,s,a,x,source)
    local n,action=economicUnitProductionRule(rules,a,source)
    local kind=r.candidate.kind
    local localRule=kind=="District" or kind=="Building" or kind=="Wonder"
    if not n or not s.metadata or s.metadata.visibilityScope~="player" or s.playerID==nil
        or (not localRule and kind~="Policy")
        or (localRule and (not x.city or x.city.owner~=s.playerID or x.city.id~=r.candidate.cityID)) then
        issue(r,"economic_unit_production_rule_unknown",source);return
    end
    potential(r,"economic_unit_production_modifier",source,
        {unitType=a.UnitType,unitAction=action,rawPercent=n,
         cityID=localRule and x.city.id or nil,playerID=s.playerID},
        "unit_production_cost_and_timing_unverified")
end
local function greatWorkYieldArguments(a)
    if type(a.GreatWorkObjectType)~="string"
        or not a.GreatWorkObjectType:match("^GREATWORKOBJECT_[A-Z0-9_]+$")
        or not six[a.YieldType] then return nil end
    if exactArgs(a,{GreatWorkObjectType=true,YieldType=true,YieldChange=true}) then
        local n=tonumber(a.YieldChange)
        if C.Finite(n) then return "flat",n end
    elseif exactArgs(a,{GreatWorkObjectType=true,YieldType=true,ScalingFactor=true}) then
        local n=tonumber(a.ScalingFactor)
        if C.Finite(n) and n>0 then return "scale",n end
    end
end
-- @supports-effect EFFECT_ADJUST_CITY_GREATWORK_YIELD
effect.EFFECT_ADJUST_CITY_GREATWORK_YIELD=function(r,_,_,a,x,source)
    local city=x.city
    local shape,n=greatWorkYieldArguments(a)
    if not city or not shape then
        issue(r,"great_work_rule_context_unknown",source);return
    end
    local count=city.greatWorkCountByObjectType and city.greatWorkCountByObjectType[a.GreatWorkObjectType]
    if city.greatWorksComplete~=true or (count~=nil and (not C.Finite(count) or count<0)) then
        potential(r,"great_work_yield_rule",source,{cityID=city.id,
            objectType=a.GreatWorkObjectType,yieldType=a.YieldType,
            rawYieldChange=shape=="flat" and n or nil,
            rawScalingFactor=shape=="scale" and n or nil},
            "great_work_count_incomplete");return
    end
    count=count or 0
    if shape=="flat" then
        add(r,"recurring",a.YieldType,n*count,source,city.id)
        issue(r,"great_work_yield_stacking_unverified",source)
    else
        potential(r,"great_work_yield_scale",source,{cityID=city.id,
            objectType=a.GreatWorkObjectType,yieldType=a.YieldType,
            objectCount=count,rawScalingFactor=n},
            "great_work_unmodified_base_unknown")
    end
end
local function tourismArguments(a)
    local scale=tonumber(a.ScalingFactor)
    if not C.Finite(scale) or scale<=0 then return nil end
    if exactArgs(a,{ScalingFactor=true,GreatWorkObjectType=true})
        and type(a.GreatWorkObjectType)=="string"
        and a.GreatWorkObjectType:match("^GREATWORKOBJECT_[A-Z0-9_]+$") then
        return scale
    end
    if exactArgs(a,{ScalingFactor=true,ImprovementType=true})
        and type(a.ImprovementType)=="string"
        and a.ImprovementType:match("^IMPROVEMENT_[A-Z0-9_]+$") then
        return scale
    end
    if exactArgs(a,{ScalingFactor=true,BoostsWonders=true})
        and (a.BoostsWonders=="1" or a.BoostsWonders==1 or a.BoostsWonders==true) then
        return scale
    end
end
-- @supports-effect EFFECT_ADJUST_CITY_TOURISM
effect.EFFECT_ADJUST_CITY_TOURISM=function(r,_,_,a,x,source)
    if not x.city then issue(r,"tourism_city_context_unknown",source);return end
    local scale=tourismArguments(a)
    if not scale then issue(r,"tourism_rule_arguments_unknown",source);return end
    local count=x.city.greatWorksComplete==true and a.GreatWorkObjectType and x.city.greatWorkCountByObjectType
        and x.city.greatWorkCountByObjectType[a.GreatWorkObjectType]
    potential(r,"tourism_scale",source,{cityID=x.city.id,
        objectType=a.GreatWorkObjectType,objectCount=count,
        improvementType=a.ImprovementType,boostsWonders=a.BoostsWonders,
        rawScalingFactor=scale},"tourism_unmodified_base_unknown")
end
-- @supports-effect EFFECT_ADJUST_DISTRICT_TOURISM_CHANGE
-- Only a local district collection gives an identifiable district subject.
-- The argument is a rule, not confirmed empire-wide tourism.
effect.EFFECT_ADJUST_DISTRICT_TOURISM_CHANGE=function(r,_,s,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true}) or not C.Finite(n) then
        issue(r,"district_tourism_rule_arguments_unknown",source);return
    end
    local instance,plot=x.instance,x.plot
    if not x.city or x.city.owner~=s.playerID
        or type(x.district)~="string" or not x.district:match("^DISTRICT_[A-Z0-9_]+$")
        or type(instance)~="table" or instance.key~=x.district
        or instance.complete==nil or instance.pillaged==nil
        or not C.Flag(instance.complete) or C.Flag(instance.pillaged)
        or not C.Finite(instance.plotID) or instance.plotID<0
        or instance.plotID~=math.floor(instance.plotID)
        or not plot or plot.id~=instance.plotID or plot.visible~=true
        or plot.owner~=s.playerID or plot.district~=x.district then
        issue(r,"district_tourism_subject_unknown",source);return
    end
    potential(r,"district_tourism_rule",source,{rawAmount=n,
        cityID=x.city.id,districtType=x.district,
        districtPlotID=instance.plotID,
        currentCityTourism=x.city.tourismPerTurn},
        "district_tourism_application_unverified")
end
local productionEffects={
    "EFFECT_ADJUST_ALL_DISTRICTS_PRODUCTION","EFFECT_ADJUST_PROJECT_PRODUCTION",
    "EFFECT_ADJUST_ALL_PROJECTS_PRODUCTION",
    "EFFECT_ADJUST_WONDER_ERA_PRODUCTION","EFFECT_ADJUST_CITY_PRODUCTION_DISTRICT",
}
for _,name in ipairs(productionEffects) do
    effect[name]=function(r,_,_,a,x,source)
        local n=amount(a)
        if not C.Finite(n) then issue(r,"production_rule_amount_unknown",source);return end
        potential(r,"future_production_modifier",source,{effect=name,cityID=x.city and x.city.id,
            rawAmount=n,buildingType=a.BuildingType,districtType=a.DistrictType,
            projectType=a.ProjectType,unitType=a.UnitType,eraType=a.EraType},
            "future_production_cost_branch_unmodelled")
    end
end
-- The official cache currently uses this effect only for military promotion
-- classes. Inspect arguments per instance; future civilian classes fail closed.
local militaryPromotionClasses={}
for _,suffix in ipairs({"AIR_BOMBER","AIR_FIGHTER","ANTI_CAVALRY","HEAVY_CAVALRY",
    "LIGHT_CAVALRY","MELEE","NAVAL_CARRIER","NAVAL_MELEE","NAVAL_RAIDER",
    "NAVAL_RANGED","RANGED","SIEGE","SUPPORT"}) do
    militaryPromotionClasses["PROMOTION_CLASS_"..suffix]=true
end
effect.EFFECT_ADJUST_UNIT_TAG_ERA_PRODUCTION=function(r,_,_,a,_,source)
    local fields=0
    for name in pairs(a) do
        if name~="Amount" and name~="EraType" and name~="UnitPromotionClass" then
            issue(r,"unit_tag_era_production_scope_unknown",source);return
        end
        fields=fields+1
    end
    local amount=tonumber(a.Amount)
    if fields==3 and C.Finite(amount) and militaryPromotionClasses[a.UnitPromotionClass]
        and type(a.EraType)=="string"
        and (a.EraType:match("^ERA_[%w_]+$") or a.EraType=="NO_ERA") then
        C.Issue(r,"excluded_military_unit_production",source,a.UnitPromotionClass,"note")
    else issue(r,"unit_tag_era_production_scope_unknown",source) end
end
local tradeEffects={
    "EFFECT_ADJUST_TRADE_ROUTE_YIELD","EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_DOMESTIC",
    "EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL",
    "EFFECT_ADJUST_TRADE_ROUTE_YIELD_TO_OTHERS",
    "EFFECT_ADJUST_PLAYER_TRADE_ROUTE_YIELD_MODIFIER",
    "EFFECT_ADJUST_CITY_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL",
}
-- Each effect has a different route branch. Keep its parameter as a rule
-- potential until a real origin/destination preview and duration are known.
-- @supports-effect EFFECT_ADJUST_TRADE_ROUTE_YIELD
-- @supports-effect EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_DOMESTIC
-- @supports-effect EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL
-- @supports-effect EFFECT_ADJUST_TRADE_ROUTE_YIELD_TO_OTHERS
-- @supports-effect EFFECT_ADJUST_PLAYER_TRADE_ROUTE_YIELD_MODIFIER
-- @supports-effect EFFECT_ADJUST_CITY_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL
local function tradeFlag(value)
    if value=="0" or value==0 then return 0 end
    if value=="1" or value==1 then return 1 end
end
local function tradeRuleArguments(name,a)
    local expected={Amount=true,YieldType=true}
    if name=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_DOMESTIC"
        or name=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL" then
        if a.Intercontinental~=nil then
            if tradeFlag(a.Intercontinental)==nil then return nil end
            expected.Intercontinental=true
        end
    elseif name=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_TO_OTHERS" then
        if a.Domestic~=nil then
            if tradeFlag(a.Domestic)~=1 then return nil end
            expected.Domestic=true
        end
    elseif name=="EFFECT_ADJUST_PLAYER_TRADE_ROUTE_YIELD_MODIFIER" then
        if a.Origin~=nil and a.Destination==nil and tradeFlag(a.Origin)==1 then
            expected.Origin=true
        elseif a.Destination~=nil and a.Origin==nil and tradeFlag(a.Destination)==1 then
            expected.Destination=true
        else return nil end
    end
    local n=tonumber(a.Amount)
    if not exactArgs(a,expected) or not C.Finite(n) or not six[a.YieldType] then
        return nil
    end
    return n
end
for _,name in ipairs(tradeEffects) do
    effect[name]=function(r,_,_,a,x,source)
        local n=tradeRuleArguments(name,a)
        if n==nil then
            issue(r,"trade_route_rule_arguments_unknown",source);return
        end
        if name=="EFFECT_ADJUST_CITY_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL"
            and not x.city then
            issue(r,"trade_route_rule_city_context_unknown",source);return
        end
        potential(r,"trade_route_rule",source,{effect=name,cityID=x.city and x.city.id,
            yieldType=a.YieldType,rawAmount=n,origin=a.Origin,destination=a.Destination,
            domestic=a.Domestic,intercontinental=a.Intercontinental,
            amountMeaning=name=="EFFECT_ADJUST_PLAYER_TRADE_ROUTE_YIELD_MODIFIER"
                and "percent" or "yield_rule"},
            "trade_route_branch_and_duration_unmodelled")
    end
end
-- Faith purchase permission for a proven military unit class belongs to the
-- separate military planner. A tag alone is not sufficient: a changed mod may
-- attach a civilian unit to that tag, so inspect every linked unit definition.
local militaryFaithTags={}
for _,name in ipairs({"ANTI_CAVALRY","HEAVY_CAVALRY","HEAVY_CHARIOT",
    "LIGHT_CAVALRY","LIGHT_CHARIOT","MELEE","RANGED","RANGED_CAVALRY",
    "RECON","SIEGE","NAVAL_CARRIER","NAVAL_MELEE","NAVAL_RAIDER",
    "NAVAL_RANGED"}) do militaryFaithTags["CLASS_"..name]=true end
local function militaryFaithPurchaseRule(rules,a,source)
    if not exactArgs(a,{Tag=true}) or not militaryFaithTags[a.Tag] then return false end
    local arguments=C.Rows(rules,"ModifierArguments","ModifierId",source)
    local defs=C.Rows(rules,"Modifiers","ModifierId",source)
    local def=defs[1]
    local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local function zero(v) return v==0 or v==false end
    if #arguments~=1 or arguments[1].Name~="Tag" or arguments[1].Value~=a.Tag
        or arguments[1].Type~="ARGTYPE_IDENTITY"
        or arguments[1].Extra~=nil or arguments[1].SecondExtra~=nil
        or #defs~=1 or def.ModifierType~="MODIFIER_PLAYER_CITIES_ENABLE_UNIT_FAITH_PURCHASE"
        or def.OwnerRequirementSetId~=nil or def.SubjectRequirementSetId~=nil
        or not zero(def.RunOnce) or not zero(def.NewOnly)
        or not zero(def.Permanent) or not zero(def.Repeatable)
        or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
        or #dynamic~=1 or dynamic[1].CollectionType~="COLLECTION_PLAYER_CITIES"
        or dynamic[1].EffectType~="EFFECT_ENABLE_UNIT_FAITH_PURCHASE" then return false end
    local tagged=C.Rows(rules,"TypeTags","Tag",a.Tag)
    local unitCount,seen=0,{}
    for _,row in ipairs(tagged) do
        if type(row.Type)=="string" and row.Type:match("^UNIT_[A-Z0-9_]+$") then
            if seen[row.Type] then return false end
            seen[row.Type]=true;unitCount=unitCount+1
            local units=C.Rows(rules,"Units","UnitType",row.Type)
            local unit=units[1]
            local combat=unit and tonumber(unit.Combat)
            local ranged=unit and tonumber(unit.RangedCombat)
            if #units~=1 or not unit
                or (unit.FormationClass~="FORMATION_CLASS_LAND_COMBAT"
                    and unit.FormationClass~="FORMATION_CLASS_NAVAL")
                or not (militaryPromotionClasses[unit.PromotionClass]
                    or unit.PromotionClass=="PROMOTION_CLASS_RECON")
                or not (C.Finite(combat) and combat>0
                    or C.Finite(ranged) and ranged>0) then return false end
            for _,field in ipairs({"FoundCity","FoundReligion","BuildCharges",
                "SpreadCharges","ReligiousHealCharges","ParkCharges","DisasterCharges",
                "MakeTradeRoute","ExtractsArtifacts"}) do
                if not zero(unit[field]) then return false end
            end
        end
    end
    return unitCount>0
end
-- @supports-effect EFFECT_ENABLE_UNIT_FAITH_PURCHASE
effect.EFFECT_ENABLE_UNIT_FAITH_PURCHASE=function(r,rules,_,a,_,source)
    if militaryFaithPurchaseRule(rules,a,source) then
        C.Issue(r,"excluded_military_faith_purchase",source,a.Tag,"note")
    else issue(r,"faith_purchase_scope_or_activation_unknown",source) end
end
-- A worship belief permits a religious building. It neither constructs the
-- building nor supplies its yield in the candidate turn. Keep the exact
-- database link as an unpriced opportunity until purchase legality, timing,
-- city religion and the building's later effects can be observed.
-- @supports-effect EFFECT_ADD_RELIGIOUS_BUILDING
effect.EFFECT_ADD_RELIGIOUS_BUILDING=function(r,rules,_,a,_,source)
    local belief=r.candidate and r.candidate.key
    local args=C.Rows(rules,"ModifierArguments","ModifierId",source)
    local defs=C.Rows(rules,"Modifiers","ModifierId",source)
    local def=defs[1]
    local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local buildings=C.Rows(rules,"Buildings","BuildingType",a.BuildingType)
    local building=buildings[1]
    local linkCount=0
    if belief then
        for _,link in ipairs(C.Rows(rules,"BeliefModifiers","BeliefType",belief)) do
            if link.ModifierId==source then linkCount=linkCount+1 end
        end
    end
    local function zero(flag) return flag==0 or flag==false end
    if r.candidate.kind~="Belief" or linkCount~=1
        or not exactArgs(a,{BuildingType=true})
        or type(a.BuildingType)~="string"
        or not a.BuildingType:match("^BUILDING_[A-Z0-9_]+$")
        or #args~=1 or args[1].Name~="BuildingType"
        or args[1].Value~=a.BuildingType
        or args[1].Type~="ARGTYPE_IDENTITY"
        or args[1].Extra~=nil or args[1].SecondExtra~=nil
        or #defs~=1 or def.ModifierType~="MODIFIER_PLAYER_RELIGION_ADD_RELIGIOUS_BUILDING"
        or def.OwnerRequirementSetId~=nil or def.SubjectRequirementSetId~=nil
        or not zero(def.RunOnce) or not zero(def.NewOnly)
        or not zero(def.Permanent) or not zero(def.Repeatable)
        or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
        or #dynamic~=1 or dynamic[1].EffectType~="EFFECT_ADD_RELIGIOUS_BUILDING"
        or dynamic[1].CollectionType~="COLLECTION_OWNER"
        or #buildings~=1 or not C.Flag(building.EnabledByReligion)
        or building.PrereqDistrict~="DISTRICT_HOLY_SITE"
        or not zero(building.IsWonder) then
        issue(r,"religious_building_unlock_rule_unknown",source,a.BuildingType)
        return
    end
    potential(r,"religious_building_unlock_rule",source,
        {beliefType=belief,buildingType=a.BuildingType,
         activation="after_belief_selected",constructionStatus="unknown"},
        "religious_building_purchase_and_yields_unresolved")
end
-- This percentage can already be present in GetAdjacencyYield. Only expose
-- the raw rule and current readout; the unmodified base and rounding are not
-- available for a candidate branch.
-- @supports-effect EFFECT_ADJUST_DISTRICT_YIELD_MODIFIER
effect.EFFECT_ADJUST_DISTRICT_YIELD_MODIFIER=function(r,_,_,a,x,source)
    local n=amount(a)
    if not exactArgs(a,{Amount=true,YieldType=true})
        or not C.Finite(n) or not six[a.YieldType] or not x.city or not x.district then
        issue(r,"district_modifier_context_unknown",source);return
    end
    potential(r,"district_yield_modifier",source,{cityID=x.city.id,
        districtType=x.district,plotID=x.plot and x.plot.id,
        yieldType=a.YieldType,rawAmount=n,
        currentAdjacency=x.instance and x.instance.adjacency
            and x.instance.adjacency[a.YieldType]},
        "district_unmodified_adjacency_and_rounding_unknown")
end
-- Mirroring an adjacency yield needs the unmodified source adjacency and the
-- game's stacking/rounding order. The current district readout is evidence,
-- not a safe multiplier for a candidate branch.
-- @supports-effect EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_ADJACENCY_BONUS
effect.EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_ADJACENCY_BONUS=function(r,_,_,a,x,source)
    if not exactArgs(a,{YieldTypeToGrant=true,YieldTypeToMirror=true})
        or not six[a.YieldTypeToGrant] or not six[a.YieldTypeToMirror] then
        issue(r,"adjacency_mirror_rule_arguments_unknown",source);return
    end
    if not x.city or not x.district or not x.instance then
        issue(r,"adjacency_mirror_district_context_unknown",source);return
    end
    local current=x.instance.adjacency and x.instance.adjacency[a.YieldTypeToMirror]
    potential(r,"adjacency_mirror_rule",source,{cityID=x.city.id,
        districtType=x.district,plotID=x.instance.plotID,
        grantYieldType=a.YieldTypeToGrant,mirrorYieldType=a.YieldTypeToMirror,
        observedCurrentMirrorAdjacency=current},
        "adjacency_mirror_unmodified_base_and_rounding_unknown")
end
-- Appeal changes can affect tile yields, national parks, tourism, and
-- settlement constraints. Preserve the raw rule without pricing them.
-- @supports-effect EFFECT_ADJUST_CITY_APPEAL
effect.EFFECT_ADJUST_CITY_APPEAL=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true}) or not C.Finite(n) then
        issue(r,"city_appeal_rule_arguments_unknown",source);return
    end
    potential(r,"city_appeal_rule",source,{rawAmount=n,
        observedCityContextID=x.city and x.city.id},
        "appeal_plot_scope_and_downstream_unknown")
end
-- @supports-effect EFFECT_ADJUST_PLAYER_FREE_RESOURCE_IMPORT_EXTRACTION
effect.EFFECT_ADJUST_PLAYER_FREE_RESOURCE_IMPORT_EXTRACTION=function(r,_,_,a,_,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,ResourceType=true}) or not C.Finite(n)
        or type(a.ResourceType)~="string"
        or not a.ResourceType:match("^RESOURCE_[A-Z0-9_]+$") then
        issue(r,"resource_import_extraction_rule_arguments_unknown",source);return
    end
    potential(r,"resource_import_extraction_rule",source,
        {resourceType=a.ResourceType,rawAmount=n},
        "resource_import_eligibility_and_accumulation_unknown")
end
-- @supports-effect EFFECT_GRANT_PRODUCTION_IN_CITY
effect.EFFECT_GRANT_PRODUCTION_IN_CITY=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,KeepOverflow=true}) or not C.Finite(n)
        or (a.KeepOverflow~="0" and a.KeepOverflow~=0 and a.KeepOverflow~=false) then
        issue(r,"city_production_grant_rule_arguments_unknown",source);return
    end
    if not x.city then issue(r,"city_production_grant_context_unknown",source);return end
    potential(r,"one_time_city_production_grant",source,
        {cityID=x.city.id,rawAmount=n,keepOverflow=false},
        "city_production_grant_target_and_overflow_unknown")
end
local function terrainAdjacencyArguments(a)
    local allowed={Amount=true,Description=true,DistrictType=true,
        TerrainType=true,TilesRequired=true,YieldType=true}
    local count=0
    for key in pairs(a or {}) do
        if not allowed[key] then return nil end
        count=count+1
    end
    if count<4 or count>6 then return nil end
    local n=tonumber(a.Amount)
    local tiles=a.TilesRequired~=nil and tonumber(a.TilesRequired) or nil
    if not C.Finite(n) or a.TilesRequired~=nil and (not C.Finite(tiles)
        or tiles<1 or tiles>6 or tiles~=math.floor(tiles)) or not six[a.YieldType]
        or type(a.DistrictType)~="string" or not a.DistrictType:match("^DISTRICT_[A-Z0-9_]+$")
        or type(a.TerrainType)~="string" or not a.TerrainType:match("^TERRAIN_[A-Z0-9_]+$")
        or a.Description~=nil and (type(a.Description)~="string"
            or not a.Description:match("^LOC_[A-Z0-9_]+$")) then return nil end
    return n,tiles
end
-- @supports-effect EFFECT_TERRAIN_ADJACENCY
local adjacencyEffects={EFFECT_TERRAIN_ADJACENCY="terrain",
    EFFECT_FEATURE_ADJACENCY="feature",EFFECT_DISTRICT_ADJACENCY="district"}
for name,field in pairs(adjacencyEffects) do
    effect[name]=function(r,_,s,a,x,source)
        local n,tiles
        if field=="terrain" then n,tiles=terrainAdjacencyArguments(a)
        else n=amount(a) end
        if not C.Finite(n) or not six[a.YieldType] or type(a.DistrictType)~="string"
            or not x.city then issue(r,"adjacency_rule_arguments_unknown",source);return end
        if field=="terrain" and (x.city.owner~=s.playerID or not C.Finite(x.city.id)) then
            issue(r,"adjacency_city_context_unknown",source);return
        end
        local target=field=="terrain" and a.TerrainType or field=="feature" and a.FeatureType
        local instances=x.city.districtInstances
        if type(instances)~="table" then issue(r,"adjacency_district_instances_unknown",source);return end
        local matched=false
        for _,district in ipairs(instances) do
            if district.key==a.DistrictType then
                matched=true
                local plot=x.snapshot.plots and x.snapshot.plots[district.plotID]
                if field=="terrain" and (district.complete~=true or district.pillaged~=false
                    or type(plot)~="table" or plot.visible~=true) then
                    issue(r,"adjacency_district_or_plot_state_unknown",source,district.plotID)
                else
                local count,complete=0,type(plot)=="table" and plot.visible==true
                    and type(plot.neighbors)=="table" and #plot.neighbors<=6
                if complete then
                    local seen={}
                    for _,id in ipairs(plot.neighbors) do
                        local neighbor=x.snapshot.plots[id]
                        if seen[id] then complete=false
                        elseif not neighbor or neighbor.visible~=true then complete=false
                        elseif field=="district" then
                            if type(neighbor.district)=="string" then count=count+1
                            elseif neighbor.district==nil then complete=false end
                        elseif neighbor[field]==target then count=count+1
                        elseif neighbor[field]==nil then complete=false end
                        seen[id]=true
                    end
                end
                potential(r,"adjacency_rule",source,{cityID=x.city.id,
                    districtType=a.DistrictType,plotID=district.plotID,
                    neighborField=field,neighborType=target,yieldType=a.YieldType,
                    rawAmount=n,tilesRequired=tiles,description=a.Description,
                    matchingVisibleNeighbors=count,neighborhoodComplete=complete},
                    "adjacency_stacking_and_rounding_unverified")
                end
            end
        end
        if not matched then
            if field=="terrain" and x.city.districtsComplete~=true then
                issue(r,"adjacency_district_catalog_incomplete",source);return
            end
            potential(r,"adjacency_rule",source,{cityID=x.city.id,
                districtType=a.DistrictType,neighborField=field,neighborType=target,
                yieldType=a.YieldType,rawAmount=n,tilesRequired=tiles,
                description=a.Description},"future_district_adjacency_unmodelled")
        end
    end
end
-- The percentage applies to buildings inside one district. A city's total
-- yield or the policy tooltip is not an unmodified building-yield base.
-- @supports-effect EFFECT_ADJUST_BUILDING_YIELD_MODIFIERS_FOR_DISTRICT
effect.EFFECT_ADJUST_BUILDING_YIELD_MODIFIERS_FOR_DISTRICT=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,DistrictType=true,YieldType=true})
        or not C.Finite(n) or not six[a.YieldType]
        or type(a.DistrictType)~="string"
        or not a.DistrictType:match("^DISTRICT_[A-Z0-9_]+$") then
        issue(r,"district_building_modifier_arguments_unknown",source);return
    end
    local city=x.city
    if not city or not x.snapshot or city.owner~=x.snapshot.playerID then
        issue(r,"district_building_modifier_city_unknown",source);return
    end
    if city.districtsComplete~=true or type(city.districtInstances)~="table" then
        issue(r,"district_building_modifier_districts_unknown",source);return
    end
    local found=false
    for _,district in ipairs(city.districtInstances) do
        if district.key==a.DistrictType then
            found=true
            local plot=x.snapshot.plots and x.snapshot.plots[district.plotID]
            if district.complete==nil or district.pillaged==nil
                or not C.Flag(district.complete) or C.Flag(district.pillaged)
                or not plot or plot.visible~=true or plot.owner~=x.snapshot.playerID
                or plot.district~=a.DistrictType then
                issue(r,"district_building_modifier_target_unknown",source,district.id)
            else
                potential(r,"district_building_yield_modifier",source,{cityID=city.id,
                    districtType=a.DistrictType,districtPlotID=district.plotID,
                    yieldType=a.YieldType,rawPercent=n},
                    "district_building_unmodified_yield_unknown")
            end
        end
    end
    if not found then
        potential(r,"district_building_yield_modifier",source,{cityID=city.id,
            districtType=a.DistrictType,yieldType=a.YieldType,rawPercent=n,
            targetStatus="future_district"},"future_district_building_yield_unknown")
    end
end
-- The rule's threshold can be observed on a district plot, but final yield
-- stacking and appeal changes after a candidate action are not known.
-- @supports-effect EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_APPEAL
effect.EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_APPEAL=function(r,_,_,a,x,source)
    local n=tonumber(a.YieldChange)
    local threshold=tonumber(a.RequiredAppeal)
    if not exactArgs(a,{Description=true,DistrictType=true,RequiredAppeal=true,
            YieldChange=true,YieldType=true})
        or not C.Finite(n) or not C.Finite(threshold) or not six[a.YieldType]
        or type(a.Description)~="string"
        or not a.Description:match("^LOC_[A-Z0-9_]+$")
        or type(a.DistrictType)~="string"
        or not a.DistrictType:match("^DISTRICT_[A-Z0-9_]+$") then
        issue(r,"appeal_district_rule_arguments_unknown",source);return
    end
    local city=x.city
    if not city or not x.snapshot or city.owner~=x.snapshot.playerID then
        issue(r,"appeal_district_rule_city_unknown",source);return
    end
    if city.districtsComplete~=true or type(city.districtInstances)~="table" then
        issue(r,"appeal_district_instances_unknown",source);return
    end
    local matched=false
    for _,district in ipairs(city.districtInstances) do
        if district.key==a.DistrictType then
            matched=true
            local plot=x.snapshot.plots and x.snapshot.plots[district.plotID]
            if district.complete==nil or district.pillaged==nil
                or not C.Flag(district.complete) or C.Flag(district.pillaged)
                or not plot or plot.visible~=true or plot.owner~=x.snapshot.playerID
                or plot.district~=a.DistrictType then
                issue(r,"appeal_district_target_unknown",source,district.id)
            else
                local appeal=plot.appeal
                if not C.Finite(appeal) then issue(r,"appeal_district_read_unavailable",source,district.plotID) end
                potential(r,"appeal_district_yield",source,{cityID=city.id,
                    districtType=a.DistrictType,plotID=district.plotID,
                    yieldType=a.YieldType,rawYieldChange=n,requiredAppeal=threshold,
                    observedAppeal=C.Finite(appeal) and appeal or nil,
                    observedThresholdMet=C.Finite(appeal)
                        and (appeal>=threshold and "yes" or "no") or nil},
                    "district_appeal_yield_settlement_unverified")
            end
        end
    end
    if not matched then
        potential(r,"appeal_district_yield",source,{cityID=city.id,
            districtType=a.DistrictType,yieldType=a.YieldType,
            rawYieldChange=n,requiredAppeal=threshold,targetStatus="future_district"},
            "future_district_appeal_unmodelled")
    end
end
-- @supports-effect EFFECT_ADJUST_CITY_YIELD_FROM_POWERED_BUILDING
effect.EFFECT_ADJUST_CITY_YIELD_FROM_POWERED_BUILDING=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,YieldType=true})
        or not C.Finite(n) or not six[a.YieldType] then
        issue(r,"powered_building_rule_arguments_unknown",source);return
    end
    if not x.city then issue(r,"powered_building_city_context_unknown",source);return end
    potential(r,"powered_building_yield",source,{cityID=x.city.id,
        yieldType=a.YieldType,rawAmount=n,currentCityPowered=x.city.powered},
        "powered_building_count_and_future_power_unknown")
end
-- A power-demand rule is not equivalent to an observed shortage. The power
-- manager, fuel order and building activation must be compared separately.
-- @supports-effect EFFECT_ADJUST_CITY_REQUIRED_POWER
effect.EFFECT_ADJUST_CITY_REQUIRED_POWER=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true}) or not C.Finite(n) then
        issue(r,"required_power_rule_arguments_unknown",source);return
    end
    if not x.city then issue(r,"required_power_city_context_unknown",source);return end
    potential(r,"city_required_power_rule",source,{cityID=x.city.id,
        rawAmount=n,currentCityPowered=x.city.powered},
        "required_power_supply_and_downstream_unknown")
end
-- @supports-effect EFFECT_ADJUST_RESOURCE_POWER_PROVIDED_GOVERNOR
effect.EFFECT_ADJUST_RESOURCE_POWER_PROVIDED_GOVERNOR=function(r,_,_,a,x,source)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true}) or not C.Finite(n) then
        issue(r,"governor_fuel_power_rule_arguments_unknown",source);return
    end
    potential(r,"governor_fuel_power_rule",source,{rawAmount=n,
        observedCityContextID=x.city and x.city.id},
        "governor_fuel_consumption_and_power_unknown")
end
local function resourceRule(r,a,x,source,kind,requiresCity)
    local n=tonumber(a.Amount)
    if not exactArgs(a,{Amount=true,ResourceType=true}) or not C.Finite(n)
        or type(a.ResourceType)~="string"
        or not a.ResourceType:match("^RESOURCE_[A-Z0-9_]+$") then
        issue(r,"resource_accumulation_rule_arguments_unknown",source);return
    end
    if requiresCity and not x.city then
        issue(r,"resource_accumulation_city_context_unknown",source);return
    end
    potential(r,kind,source,{resourceType=a.ResourceType,rawAmount=n,
        cityID=requiresCity and x.city and x.city.id},
        "resource_extraction_stockpile_and_consumption_unknown")
end
-- @supports-effect EFFECT_ADJUST_CITY_EXTRA_ACCUMULATION_SPECIFIC_RESOURCE
effect.EFFECT_ADJUST_CITY_EXTRA_ACCUMULATION_SPECIFIC_RESOURCE=function(r,_,_,a,x,source)
    resourceRule(r,a,x,source,"city_resource_accumulation_rule",true)
end
-- @supports-effect EFFECT_ADJUST_PLAYER_RESOURCE_ACCUMULATION_MODIFIER
effect.EFFECT_ADJUST_PLAYER_RESOURCE_ACCUMULATION_MODIFIER=function(r,_,_,a,x,source)
    resourceRule(r,a,x,source,"player_resource_accumulation_rule",false)
end
local beliefYieldTypes={BELIEF_YIELD_PER_FOLLOWER=true,BELIEF_YIELD_PER_DISTRICT=true,
    BELIEF_YIELD_PER_CITY=true,BELIEF_YIELD_PER_CITY_WITH_WONDER=true}
-- @supports-effect EFFECT_ADD_RELIGIOUS_BELIEF_YIELD
effect.EFFECT_ADD_RELIGIOUS_BELIEF_YIELD=function(r,rules,_,a,_,source)
    local districtBased=a.BeliefYieldType=="BELIEF_YIELD_PER_DISTRICT"
    local expected={Amount=true,BeliefYieldType=true,PerXItems=true,YieldType=true}
    if districtBased then expected.DistrictType=true end
    local n,per=tonumber(a.Amount),tonumber(a.PerXItems)
    local rows=C.Rows(rules,"ModifierArguments","ModifierId",source)
    local identity=true
    for _,row in ipairs(rows) do
        if row.Type~="ARGTYPE_IDENTITY" or row.Extra~=nil or row.SecondExtra~=nil then
            identity=false;break
        end
    end
    if not exactArgs(a,expected) or #rows~=(districtBased and 5 or 4)
        or not identity or not C.Finite(n) or not C.Finite(per)
        or per<1 or per~=math.floor(per) or not six[a.YieldType]
        or not beliefYieldTypes[a.BeliefYieldType]
        or districtBased and (type(a.DistrictType)~="string"
            or not a.DistrictType:match("^DISTRICT_[A-Z0-9_]+$")) then
        issue(r,"belief_yield_rule_arguments_unknown",source);return
    end
    -- The parameters describe a threshold rule. The owning religion, city
    -- followers, eligible districts and final rounding are engine context.
    potential(r,"belief_yield_rule",source,{yieldType=a.YieldType,
        beliefYieldType=a.BeliefYieldType,rawAmount=n,perXItems=per,
        districtType=a.DistrictType,targetScope="unresolved"},
        "belief_followers_and_scope_unverified")
end
-- @supports-effect EFFECT_ADJUST_BUILDING_YIELD_CHANGE
effect.EFFECT_ADJUST_BUILDING_YIELD_CHANGE=function(r,rules,_,a,x,source)
    local n=amount(a)
    if not n or not a.BuildingType or not a.YieldType then issue(r,"invalid_modifier_arguments",source);return end
    local city=x.city
    if not city then issue(r,"building_city_context_unknown",source);return end
    local targets={a.BuildingType}
    for _,replacement in ipairs(C.Rows(rules,"BuildingReplaces","ReplacesBuildingType",a.BuildingType)) do
        if replacement.CivUniqueBuildingType then targets[#targets+1]=replacement.CivUniqueBuildingType end
    end
    local present,matched,missing=false,nil,false
    for _,target in ipairs(targets) do
        local held=city.buildings and city.buildings[target]
        if held==true then present=true;matched=target;break end
        if held==nil then missing=true end
    end
    local option=r.candidate
    if option and (option.kind=="Building" or option.kind=="Wonder") and option.cityID==city.id then
        for _,target in ipairs(targets) do
            if option.key==target then present=true;matched=target;break end
        end
    end
    if not present and missing then present=nil end
    if present==nil then issue(r,"building_presence_unknown",source,a.BuildingType);return end
    if not present then return end
    local pillaged=city.buildingPillaged and city.buildingPillaged[matched]
    if pillaged==true then return end
    if pillaged==nil and not (option and option.key==matched and option.cityID==city.id) then
        issue(r,"building_pillage_state_unknown",source,a.BuildingType);return
    end
    add(r,"recurring",a.YieldType,n,source,city.id)
end
-- @supports-effect EFFECT_ADJUST_DISTRICT_GREAT_PERSON_POINTS
effect.EFFECT_ADJUST_DISTRICT_GREAT_PERSON_POINTS=function(r,_,_,a,x,source)
    local n=amount(a)
    if not n or not a.GreatPersonClassType or not x.city or not x.district then
        issue(r,"district_great_person_context_unknown",source);return
    end
    add(r,"recurring",a.GreatPersonClassType.."_POINTS",n,source,x.city.id)
end
-- @supports-effect EFFECT_ADJUST_DISTRICT_YIELD_CHANGE
effect.EFFECT_ADJUST_DISTRICT_YIELD_CHANGE=function(r,_,_,a,x,source)
    local n=amount(a)
    if not n or not a.YieldType or not x.city or not x.district then
        issue(r,"district_yield_context_unknown",source);return
    end
    add(r,"recurring",a.YieldType,n,source,x.city.id,x.plot and x.plot.id)
end
-- @supports-effect EFFECT_ADJUST_DISTRICT_BASE_YIELD_CHANGE
effect.EFFECT_ADJUST_DISTRICT_BASE_YIELD_CHANGE=function(r,_,_,a,x,source)
    local n=amount(a)
    if not n or not a.YieldType or r.candidate.kind~="District" or not x.city or not x.plot then
        issue(r,"district_base_yield_context_unknown",source);return
    end
    -- This is a flat district base yield, separate from GetAdjacencyYield.
    add(r,"recurring",a.YieldType,n,source,x.city.id,x.plot.id)
end
local housing={"EFFECT_ADJUST_BUILDING_HOUSING","EFFECT_ADJUST_DISTRICT_HOUSING","EFFECT_ADJUST_IMPROVEMENT_HOUSING","EFFECT_ADJUST_POLICY_HOUSING"}
local amenities={"EFFECT_ADJUST_CITY_ENTERTAINMENT","EFFECT_ADJUST_IMPROVEMENT_AMENITY","EFFECT_ADJUST_DISTRICT_AMENITY","EFFECT_ADJUST_POLICY_AMENITY"}
-- @supports-effect EFFECT_ADJUST_BUILDING_HOUSING
-- @supports-effect EFFECT_ADJUST_DISTRICT_HOUSING
-- @supports-effect EFFECT_ADJUST_IMPROVEMENT_HOUSING
-- @supports-effect EFFECT_ADJUST_POLICY_HOUSING
-- @supports-effect EFFECT_ADJUST_CITY_ENTERTAINMENT
-- @supports-effect EFFECT_ADJUST_IMPROVEMENT_AMENITY
-- @supports-effect EFFECT_ADJUST_DISTRICT_AMENITY
-- @supports-effect EFFECT_ADJUST_POLICY_AMENITY
for _,kind in ipairs(housing) do effect[kind]=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"metrics","HOUSING",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end end
for _,kind in ipairs(amenities) do effect[kind]=function(r,_,_,a,x,source)
    local n=amount(a);if n then add(r,"metrics","AMENITIES",n,source,x.city and x.city.id) else issue(r,"invalid_modifier_arguments",source) end
end end
local function modifier(r,rules,s,id,origin,depth,visited,inheritedContext,allowedEffects)
    if depth>12 or visited[id] then issue(r,"modifier_cycle_or_depth",origin,id);return end
    local def=C.Row(rules,"Modifiers","ModifierId",id)
    if not def then issue(r,"modifier_definition_missing",origin,id);return end
    local dynamic=C.Row(rules,"DynamicModifiers","ModifierType",def.ModifierType)
    if not dynamic then issue(r,"dynamic_modifier_missing",origin,id);return end
    visited[id]=true
    local a=C.Args(rules,"ModifierArguments","ModifierId",id)
    local e=dynamic.EffectType
    if e=="EFFECT_ATTACH_MODIFIER" or depth>0 then
        local seen={}
        local rows=C.Rows(rules,"ModifierArguments","ModifierId",id)
        local invalid=#C.Rows(rules,"Modifiers","ModifierId",id)~=1
            or #C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType)~=1
            or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
            or C.Flag(def.RunOnce) or C.Flag(def.Repeatable) or C.Flag(def.Permanent) or C.Flag(def.NewOnly)
        for _,arg in ipairs(rows) do
            if type(arg.Name)~="string" or seen[arg.Name] or arg.Value==nil
                or (arg.Type and arg.Type~="ARGTYPE_IDENTITY") or arg.Extra~=nil or arg.SecondExtra~=nil then
                invalid=true;break
            end
            seen[arg.Name]=true
        end
        if e=="EFFECT_ATTACH_MODIFIER" and (#rows~=1 or type(a.ModifierId)~="string" or a.ModifierId=="") then
            invalid=true
        end
        if invalid then issue(r,"attachment_shape_or_lifetime_unknown",id);visited[id]=nil;return end
    end
    if e=="EFFECT_ADJUST_DISTRICT_YIELD_MODIFIER"
        or e=="EFFECT_ENABLE_UNIT_FAITH_PURCHASE"
        or e=="EFFECT_ADD_RELIGIOUS_BUILDING"
        or e=="EFFECT_TERRAIN_ADJACENCY"
        or e=="EFFECT_ADD_RELIGIOUS_BELIEF_YIELD"
        or e=="EFFECT_ADJUST_BUILDING_YIELD_MODIFIERS_FOR_DISTRICT"
        or e=="EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_APPEAL"
        or e=="EFFECT_ADJUST_CITY_FREE_POWER"
        or e=="EFFECT_ADJUST_DISTRICT_TOURISM_CHANGE"
        or e=="EFFECT_ADJUST_TRADE_ROUTE_YIELD"
        or e=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_DOMESTIC"
        or e=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL"
        or e=="EFFECT_ADJUST_TRADE_ROUTE_YIELD_TO_OTHERS"
        or e=="EFFECT_ADJUST_PLAYER_TRADE_ROUTE_YIELD_MODIFIER"
        or e=="EFFECT_ADJUST_CITY_TRADE_ROUTE_YIELD_FOR_INTERNATIONAL"
        or e=="EFFECT_ADJUST_DISTRICT_PRODUCTION"
        or e=="EFFECT_ADJUST_BUILDING_PRODUCTION"
        or e=="EFFECT_ADJUST_UNIT_PRODUCTION"
        or e=="EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_ADJACENCY_BONUS"
        or e=="EFFECT_ADJUST_CITY_APPEAL"
        or e=="EFFECT_ADJUST_PLAYER_FREE_RESOURCE_IMPORT_EXTRACTION"
        or e=="EFFECT_GRANT_PRODUCTION_IN_CITY"
        or e=="EFFECT_ADJUST_CITY_GREATWORK_YIELD"
        or e=="EFFECT_ADJUST_CITY_TOURISM"
        or e=="EFFECT_ADJUST_CITY_YIELD_FROM_POWERED_BUILDING"
        or e=="EFFECT_ADJUST_CITY_REQUIRED_POWER"
        or e=="EFFECT_ADJUST_RESOURCE_POWER_PROVIDED_GOVERNOR"
        or e=="EFFECT_ADJUST_CITY_EXTRA_ACCUMULATION_SPECIFIC_RESOURCE"
        or e=="EFFECT_ADJUST_PLAYER_RESOURCE_ACCUMULATION_MODIFIER" then
        local seen={}
        for _,argument in ipairs(C.Rows(rules,"ModifierArguments","ModifierId",id)) do
            if type(argument.Name)~="string" or seen[argument.Name] then
                issue(r,"economic_modifier_arguments_ambiguous",id)
                visited[id]=nil
                return
            end
            seen[argument.Name]=true
        end
    end
    local contexts={}
    local ownerCity,ownerPlot=r._city,r._plot
    if inheritedContext then ownerCity=inheritedContext.city;ownerPlot=inheritedContext.plot end
    if dynamic.CollectionType=="COLLECTION_OWNER" then
        if (e=="EFFECT_ADJUST_BUILDING_YIELD_CHANGE"
            or e=="EFFECT_ADJUST_CITY_GREATWORK_YIELD" or e=="EFFECT_ADJUST_CITY_TOURISM"
            or adjacencyEffects[e] or e=="EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_APPEAL")
            and not inheritedContext
            and (not ownerCity or playerRoot[r.candidate.kind]) then
            for _,city in ipairs(cityContexts(s)) do contexts[#contexts+1]={snapshot=s,city=city} end
        elseif e=="EFFECT_ADJUST_CITY_FREE_POWER" and not ownerCity and ownerPlot then
            contexts[1]={snapshot=s,city=s.cities and s.cities[ownerPlot.cityID],plot=ownerPlot}
        else contexts[1]={snapshot=s,city=ownerCity,plot=ownerPlot,
            district=inheritedContext and inheritedContext.district} end
    elseif dynamic.CollectionType=="COLLECTION_MAJOR_PLAYERS" then
        -- The snapshot is deliberately limited to the decision player. The
        -- collection's other subjects cannot be inferred from it.
        issue(r,"major_player_collection_scope_unknown",id)
    elseif dynamic.CollectionType=="COLLECTION_PLAYER_CAPITAL_CITY" then
        local capital,uncertain
        for _,city in ipairs(cityContexts(s)) do
            if C.Flag(city.isCapital) then
                if capital then uncertain=true;break end
                capital=city
            elseif city.isCapital==nil then uncertain=true end
        end
        if capital and not uncertain then contexts[1]={snapshot=s,city=capital}
        else issue(r,"capital_city_context_unknown",id) end
    elseif dynamic.CollectionType=="COLLECTION_ALL_CITIES" and e=="EFFECT_ATTACH_MODIFIER"
        and r.candidate.kind=="Wonder" and ownerCity and depth==0 then
        -- A wonder's "city has this building" condition must be checked in
        -- the completed branch. Never mutate the original city or its plots.
        local setID=def.SubjectRequirementSetId
        local links=C.Rows(rules,"RequirementSetRequirements","RequirementSetId",setID)
        local rid=links[1] and links[1].RequirementId
        local req=C.Rows(rules,"Requirements","RequirementId",rid)
        local args=C.Rows(rules,"RequirementArguments","RequirementId",rid)
        local key=r.candidate.key
        if not setID or #links~=1 or #req~=1 or req[1].RequirementType~="REQUIREMENT_CITY_HAS_BUILDING"
            or C.Flag(req[1].Inverse) or #args~=1 or args[1].Name~="BuildingType" or args[1].Value~=key
            or args[1].Type~="ARGTYPE_IDENTITY" or ownerCity.owner~=s.playerID
            or (ownerCity.buildings or {})[key]~=false or not ownerPlot or ownerPlot.visible~=true
            or ownerPlot.cityID~=ownerCity.id or ownerPlot.owner~=s.playerID then
            issue(r,"wonder_attachment_scope_unknown",id)
        else
            local projected={}
            for k,v in pairs(ownerCity) do projected[k]=v end
            projected.buildings=C.Copy(ownerCity.buildings);projected.buildings[key]=true
            contexts[1]={snapshot=s,city=projected,completedWonderPlot=ownerPlot.id}
        end
    elseif dynamic.CollectionType=="COLLECTION_PLAYER_CITIES" or dynamic.CollectionType=="COLLECTION_ALL_CITIES" then
        for _,city in ipairs(cityContexts(s)) do contexts[#contexts+1]={snapshot=s,city=city,plot=r._plot} end
        if dynamic.CollectionType=="COLLECTION_ALL_CITIES" then
            issue(r,"all_cities_external_scope_unmodelled",id)
        end
    elseif (dynamic.CollectionType=="COLLECTION_CITY_DISTRICTS" or dynamic.CollectionType=="COLLECTION_PLAYER_DISTRICTS"
        or (dynamic.CollectionType=="COLLECTION_ALL_DISTRICTS"
            and e=="EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_ADJACENCY_BONUS"))
        and (e=="EFFECT_ADJUST_DISTRICT_GREAT_PERSON_POINTS" or e=="EFFECT_ADJUST_DISTRICT_YIELD_CHANGE"
            or e=="EFFECT_ADJUST_DISTRICT_YIELD_MODIFIER"
            or e=="EFFECT_ADJUST_DISTRICT_TOURISM_CHANGE"
            or e=="EFFECT_ADJUST_DISTRICT_YIELD_BASED_ON_ADJACENCY_BONUS") then
        local cities
        if dynamic.CollectionType=="COLLECTION_CITY_DISTRICTS" then
            if ownerCity then cities={ownerCity}
            else cities={};issue(r,"city_district_collection_scope_unknown",id) end
        else cities=cityContexts(s) end
        if dynamic.CollectionType=="COLLECTION_ALL_DISTRICTS" then
            issue(r,"all_districts_external_scope_unmodelled",id)
        end
        for _,city in ipairs(cities) do
            if type(city.districtInstances)~="table" then issue(r,"district_instances_unknown",id,city.id)
            else
                for _,district in ipairs(city.districtInstances) do
                    if district.complete==nil or district.pillaged==nil then
                        issue(r,"district_state_unknown",id,district.id)
                    elseif C.Flag(district.complete) and not C.Flag(district.pillaged) and district.key then
                        contexts[#contexts+1]={snapshot=s,city=city,district=district.key,instance=district,
                            plot=s.plots and s.plots[district.plotID]}
                    elseif C.Flag(district.complete) and not C.Flag(district.pillaged) then
                        issue(r,"district_type_unknown",id,district.id)
                    end
                end
            end
        end
    elseif dynamic.CollectionType=="COLLECTION_PLAYER_PLOT_YIELDS" or dynamic.CollectionType=="COLLECTION_CITY_PLOT_YIELDS"
        or dynamic.CollectionType=="COLLECTION_SINGLE_PLOT_YIELDS" then
        if dynamic.CollectionType=="COLLECTION_CITY_PLOT_YIELDS" and not ownerCity then
            issue(r,"city_plot_collection_scope_unknown",id)
        elseif dynamic.CollectionType=="COLLECTION_SINGLE_PLOT_YIELDS" and not ownerPlot then
            issue(r,"single_plot_collection_scope_unknown",id)
        else
        for _,plot in pairs(s.plots or {}) do
            if plot.owner==s.playerID and plot.visible
                and not (inheritedContext and inheritedContext.completedWonderPlot==plot.id)
                and (dynamic.CollectionType~="COLLECTION_CITY_PLOT_YIELDS" or plot.cityID==ownerCity.id)
                and (dynamic.CollectionType~="COLLECTION_SINGLE_PLOT_YIELDS" or plot.id==ownerPlot.id) then
                contexts[#contexts+1]={snapshot=s,city=s.cities[plot.cityID],plot=plot}
            end
        end
        end
        if s.capabilities and s.capabilities.allOwnedPlotsVisible~=true then issue(r,"plot_collection_incomplete",id) end
    else issue(r,"unsupported_modifier_collection",id,dynamic.CollectionType)
    end
    for _,x in ipairs(contexts) do
        local ownerContext=inheritedContext or x
        if not inheritedContext and e=="EFFECT_ATTACH_MODIFIER" then
            ownerContext={snapshot=s}
            if not playerRoot[r.candidate.kind] then ownerContext.city=ownerCity;ownerContext.plot=ownerPlot end
        end
        local own=Q.Evaluate(rules,def.OwnerRequirementSetId,ownerContext,r)
        local subject=Q.Evaluate(rules,def.SubjectRequirementSetId,x,r)
        if own==nil or subject==nil then issue(r,"modifier_requirement_unknown",id)
        elseif own and subject then
            if e=="EFFECT_ATTACH_MODIFIER" then
                if a.ModifierId then
                    r.attachmentPaths=r.attachmentPaths or {}
                    r.attachmentPaths[#r.attachmentPaths+1]={parent=id,child=a.ModifierId,depth=depth+1,
                        targetCityID=x.city and x.city.id,direction=r._replacementBaseline and -1 or 1}
                    modifier(r,rules,s,a.ModifierId,id,depth+1,visited,x,allowedEffects)
                else issue(r,"attached_modifier_missing",id) end
            elseif e=="EFFECT_ADJUST_DISTRICT_TOURISM_CHANGE"
                and dynamic.CollectionType~="COLLECTION_CITY_DISTRICTS"
                and dynamic.CollectionType~="COLLECTION_PLAYER_DISTRICTS" then
                issue(r,"district_tourism_collection_unsupported",id,dynamic.CollectionType)
            elseif allowedEffects and not allowedEffects[e]
                and not (inheritedContext and inheritedContext.completedWonderPlot
                    and e=="EFFECT_ADJUST_PLOT_YIELD" and dynamic.CollectionType=="COLLECTION_CITY_PLOT_YIELDS") then
                issue(r,"preview_modifier_effect_deferred",id,e)
            elseif effect[e] then effect[e](r,rules,s,a,x,id)
            else issue(r,"unsupported_effect",id,e) end
        end
    end
    visited[id]=nil
end
local function linkedModifiers(r,rules,s,link,field,key,allowedEffects)
    local rows=C.Rows(rules,link,field,key)
    local counts={}
    for _,row in ipairs(rows) do
        local id=row.ModifierId or row.ModifierID
        if id then counts[id]=(counts[id] or 0)+1 end
    end
    for _,row in ipairs(rows) do
        local id=row.ModifierId or row.ModifierID
        if id and counts[id]==1 then modifier(r,rules,s,id,link..":"..key,0,{},nil,allowedEffects)
        else issue(r,"modifier_link_missing_or_duplicated",link,id) end
    end
end
local function governorPromotionReady(r,rules,c,row)
    local city=r._city
    if not city or city.owner~=r._snapshot.playerID then return false,"city_not_owned_or_unavailable" end
    if c.parameters and c.parameters.assignmentCityID~=nil
        and c.parameters.assignmentCityID~=c.cityID then return false,"assignment_city_mismatch" end
    local governor=city.governor
    if type(governor)~="table" or not C.Flag(governor.established)
        or type(governor.type)~="string" then return false,"matching_established_governor_unknown" end
    if c.parameters and c.parameters.governorType~=nil
        and c.parameters.governorType~=governor.type then return false,"candidate_governor_type_mismatch" end
    local sets=C.Rows(rules,"GovernorPromotionSets","GovernorPromotion",c.key)
    if #sets==0 and type(row.GovernorType)~="string" then return false,"promotion_owner_rule_unknown" end
    if type(row.GovernorType)=="string" and row.GovernorType~=governor.type then
        return false,"promotion_owner_mismatch"
    end
    if #sets>0 then
        local matches=false
        for _,set in ipairs(sets) do
            if set.GovernorType==governor.type then matches=true;break end
        end
        if not matches then return false,"promotion_owner_mismatch" end
    end
    local promotions=governor.promotions
    if type(promotions)~="table" or promotions[c.key]~=false then
        if type(promotions)=="table" and promotions[c.key]==true then
            return false,"promotion_already_held"
        end
        return false,"promotion_ownership_unknown"
    end
    return true
end
local function observedWorkers(plot)
    local n=plot and plot.worked
    if C.Finite(n) and n>=0 and n==math.floor(n) then return n end
end
local function afterPlotYields(r,c,plot,source)
    if not plot or not plot.yields then issue(r,"plot_yields_missing",source);return end
    local after=c.preview and c.preview.plotYieldsAfter
    if not after then issue(r,"plot_after_preview_missing",source);return end
    local workers=observedWorkers(plot)
    if workers==nil then issue(r,"plot_worker_count_unknown",source,plot.id);return end
    for _,key in ipairs(C.YIELDS) do
        if C.Finite(after[key]) and C.Finite(plot.yields[key]) then
            local n=after[key]-plot.yields[key]
            if workers>0 then add(r,"recurring",key,n*workers,source,plot.cityID,plot.id)
            else add(r,"metrics",key.."_UNWORKED_POTENTIAL",n,source,plot.cityID,plot.id) end
        else issue(r,"plot_yield_channel_missing",source,key) end
    end
end
local tourismSourceYield={TOURISMSOURCE_CULTURE="YIELD_CULTURE",
    TOURISMSOURCE_FAITH="YIELD_FAITH",TOURISMSOURCE_FOOD="YIELD_FOOD"}
local function improvementTourism(r,rules,s,c,plot,improvementType,direction)
    if plot.visible~=true or plot.owner~=s.playerID then
        issue(r,"improvement_tourism_plot_scope_unknown",c.kind,c.plotID)
        return
    end
    for _,rule in ipairs(C.Rows(rules,"Improvement_Tourism","ImprovementType",improvementType)) do
        local scale=tonumber(rule.ScalingFactor)
        local sourceType=rule.TourismSource
        local yieldType=tourismSourceYield[sourceType]
        if not C.Finite(scale) or scale<0 or scale~=math.floor(scale)
            or (not yieldType and sourceType~="TOURISMSOURCE_APPEAL") then
            issue(r,"improvement_tourism_rule_invalid",improvementType,sourceType)
        else
            local unlocked=hasUnlock(s,rule)
            local details={direction=direction,improvementType=improvementType,
                plotID=plot.id,cityID=plot.cityID,tourismSource=sourceType,
                rawScalingFactor=scale,prereqTech=rule.PrereqTech,
                prereqCivic=rule.PrereqCivic,
                prerequisiteStatus=unlocked==true and "met"
                    or unlocked==false and "not_met" or "unknown"}
            if yieldType then
                details.sourceYieldType=yieldType
                if C.Finite(plot.yields and plot.yields[yieldType]) then
                    details.currentPlotYield=plot.yields[yieldType]
                end
                local after=c.preview and c.preview.plotYieldsAfter
                if direction==1 and C.Finite(after and after[yieldType]) then
                    details.unverifiedPreviewAfterYield=after[yieldType]
                end
            elseif C.Finite(plot.appeal) then
                details.currentPreBuildAppeal=plot.appeal
            end
            -- The source can change with the improvement, prerequisite unlocks,
            -- modifiers and appeal. Preserve the rule without claiming tourism.
            potential(r,"improvement_tourism_rule","Improvement_Tourism:"..improvementType,
                details,"improvement_tourism_settlement_unverified")
        end
    end
end
local function improvement(r,rules,s,c,row)
    local plot=r._plot
    if not plot then issue(r,"plot_required",c.kind,c.key);return end
    local old=plot.improvement and C.Row(rules,"Improvements","ImprovementType",plot.improvement)
    local source="Improvement:"..c.key
    improvementTourism(r,rules,s,c,plot,c.key,1)
    if old then improvementTourism(r,rules,s,c,plot,old.ImprovementType,-1) end
    if c.preview and c.preview.plotYieldsAfter then afterPlotYields(r,c,plot,source)
    else
        local delta={};local function sum(imp,factor)
            if not imp then return end
            for _,y in ipairs(C.Rows(rules,"Improvement_YieldChanges","ImprovementType",imp.ImprovementType)) do
                local n=tonumber(y.YieldChange)
                if C.Finite(n) and type(y.YieldType)=="string" then C.Add(delta,y.YieldType,n*factor)
                else issue(r,"invalid_rule_amount","Improvement_YieldChanges",imp.ImprovementType) end
            end
            for _,y in ipairs(C.Rows(rules,"Improvement_BonusYieldChanges","ImprovementType",imp.ImprovementType)) do
                local enabled=hasUnlock(s,y)
                if enabled==nil then issue(r,"unlock_state_unknown","Improvement_BonusYieldChanges",imp.ImprovementType)
                elseif enabled then
                    local n=tonumber(y.BonusYieldChange)
                    if C.Finite(n) and type(y.YieldType)=="string" then C.Add(delta,y.YieldType,n*factor)
                    else issue(r,"invalid_rule_amount","Improvement_BonusYieldChanges",imp.ImprovementType) end
                end
            end
        end
        sum(row,1);sum(old,-1)
        local workers=observedWorkers(plot)
        if workers==nil then issue(r,"plot_worker_count_unknown",source,plot.id)
        else
            for _,key in ipairs(C.Keys(delta)) do
                local n=delta[key]
                if workers>0 then add(r,"recurring",key,n*workers,source..":table",plot.cityID,plot.id)
                else add(r,"metrics",key.."_UNWORKED_POTENTIAL",n,source..":table",plot.cityID,plot.id) end
            end
        end
        issue(r,"improvement_dynamic_yields_unresolved",source)
    end
    if old and old.Housing~=nil then
        local housing=tonumber(old.Housing)
        local tiles=old.TilesRequired==nil and 1 or tonumber(old.TilesRequired)
        if C.Finite(housing) and C.Finite(tiles) and tiles>0 then
            add(r,"metrics","HOUSING",-housing/tiles,source..":replace",plot.cityID)
        else issue(r,"old_improvement_housing_unknown",source,old.ImprovementType) end
    end
    staticRow(r,rules,"Improvements","ImprovementType",c.key,plot.cityID)
    if plot.resource and plot.resource~=false then
        local resource=C.Row(rules,"Resources","ResourceType",plot.resource)
        if resource and resource.ResourceClassType=="RESOURCECLASS_LUXURY" then issue(r,"luxury_distribution_unresolved",source,plot.resource) end
        if resource and resource.ResourceClassType=="RESOURCECLASS_STRATEGIC" then issue(r,"strategic_extraction_unresolved",source,plot.resource) end
    elseif plot.resource==nil then issue(r,"resource_visibility_unknown",source) end
    if c.parameters and c.parameters.clearFeature then issue(r,"feature_removal_yield_unresolved",source) end
    if not c.preview or not c.preview.plotYieldsAfter then
        if #C.Rows(rules,"Improvement_Adjacencies","ImprovementType",c.key)>0 then issue(r,"improvement_adjacency_unresolved",source) end
    end
end
local function district(r,rules,s,c,row)
    local city,plot=r._city,r._plot
    if not city or not plot then issue(r,"city_and_plot_required",c.kind,c.key);return end
    local variable=c.key=="DISTRICT_NEIGHBORHOOD" or C.Row(rules,"AppealHousingChanges","DistrictType",c.key)~=nil
    staticRow(r,rules,"Districts","DistrictType",c.key,city.id,false,variable)
    if variable and not GSVDirectRules then issue(r,"appeal_housing_unavailable",c.key) end
    points(r,rules,"District_GreatPersonPoints","DistrictType",c.key,city.id)
    local preview=c.preview and c.preview.adjacency
    if preview then
        for _,key in ipairs(C.YIELDS) do
            if C.Finite(preview[key]) then add(r,"recurring",key,preview[key],"district_adjacency_preview:"..c.key,city.id,plot.id)
            else issue(r,"district_adjacency_channel_missing",c.key,key) end
        end
    else issue(r,"district_adjacency_preview_missing",c.key) end
    if plot.worked and plot.worked>0 then
        for _,key in ipairs(C.YIELDS) do
            if C.Finite(plot.yields and plot.yields[key]) then add(r,"recurring",key,-plot.yields[key]*plot.worked,"district_occupation:"..c.key,city.id,plot.id)
            else issue(r,"district_occupation_yield_unknown",c.key,key) end
        end
    elseif plot.worked==nil then issue(r,"plot_worker_count_unknown",c.key,plot.id) end
    if #C.Rows(rules,"District_Adjacencies","DistrictType",c.key)>0 and not preview then issue(r,"adjacency_rules_unresolved",c.key) end
    if c.parameters and c.parameters.replacesDistrict then issue(r,"district_replacement_unresolved",c.key) end
end
-- These two abilities are linked to a candidate or to the decision player's
-- own civilization trait. A granted ability is an action opportunity, not a
-- yield. The other economic ability grants (Lisbon and the economic golden
-- age commemoration) need activation and unit-subject reads that the snapshot
-- does not have, so they are deliberately absent from candidate estimates.
local noncombatAbilityShapes={
    ABILITY_ARCHAEOLOGIST_ENTER_FOREIGN_LANDS={tag="CLASS_ARCHAEOLOGIST",children={
        {id="MOD_ENTER_FOREIGN_LANDS",modifierType="MODIFIER_PLAYER_UNIT_ADJUST_ENTER_FOREIGN_LANDS",
         effect="EFFECT_ADJUST_UNIT_ENTER_FOREIGN_LANDS",argument="Enter",value="1"}}},
    ABILITY_MEDITERRANEAN_COLONIES={tag="CLASS_SETTLER",children={
        {id="MEDITERRANEAN_COLONIES_EXTRA_MOVEMENT",modifierType="MODIFIER_PLAYER_UNIT_ADJUST_MOVEMENT",
         effect="EFFECT_ADJUST_UNIT_MOVEMENT",argument="Amount",value="2",
         requirement="REQUIREMENTS_UNIT_IS_EMBARKED"},
        {id="MEDITERRANEAN_COLONIES_EXTRA_SIGHT",modifierType="MODIFIER_PLAYER_UNIT_ADJUST_SIGHT",
         effect="EFFECT_ADJUST_UNIT_SIGHT",argument="Amount",value="2",
         requirement="REQUIREMENTS_UNIT_IS_EMBARKED"},
        {id="MEDITERRANEAN_COLONIES_IGNORE_EMBARK_DISEMBARK_COST",
         modifierType="MODIFIER_PLAYER_UNIT_ADJUST_IGNORE_SHORES",
         effect="EFFECT_ADJUST_UNIT_IGNORE_SHORES",argument="Ignore",value="1"}}},
}
local function exactRuleFlag(value,expected)
    if type(value)=="boolean" then return value==expected end
    if value==0 or value==1 then return (value==1)==expected end
    return false
end
local function exactAbilityModifierFlags(def,permanent)
    return def and def.OwnerStackLimit==nil and def.SubjectStackLimit==nil
        and exactRuleFlag(def.RunOnce,false) and exactRuleFlag(def.NewOnly,false)
        and exactRuleFlag(def.Permanent,permanent) and exactRuleFlag(def.Repeatable,false)
end
local function exactIdentityArgument(rows,name,value)
    return #rows==1 and rows[1].Name==name and rows[1].Value==value
        and rows[1].Type=="ARGTYPE_IDENTITY" and rows[1].Extra==nil
        and rows[1].SecondExtra==nil
end
local function exactEmbarkedRequirement(rules)
    local sets=C.Rows(rules,"RequirementSets","RequirementSetId","REQUIREMENTS_UNIT_IS_EMBARKED")
    local members=C.Rows(rules,"RequirementSetRequirements","RequirementSetId","REQUIREMENTS_UNIT_IS_EMBARKED")
    local requirements=C.Rows(rules,"Requirements","RequirementId","REQUIRES_UNIT_IS_EMBARKED")
    return #sets==1 and sets[1].RequirementSetType=="REQUIREMENTSET_TEST_ALL"
        and #members==1 and members[1].RequirementId=="REQUIRES_UNIT_IS_EMBARKED"
        and #requirements==1 and requirements[1].RequirementType=="REQUIREMENT_UNIT_EMBARKED"
        and exactRuleFlag(requirements[1].Inverse,false)
        and exactRuleFlag(requirements[1].Reverse,false)
        and exactRuleFlag(requirements[1].Persistent,false)
        and exactRuleFlag(requirements[1].Triggered,false)
        and #C.Rows(rules,"RequirementArguments","RequirementId","REQUIRES_UNIT_IS_EMBARKED")==0
end
local function exactNoncombatAbilityShape(rules,abilityType)
    local expected=noncombatAbilityShapes[abilityType]
    if not expected then return false end
    local abilities=C.Rows(rules,"UnitAbilities","UnitAbilityType",abilityType)
    local tags=C.Rows(rules,"TypeTags","Type",abilityType)
    local links=C.Rows(rules,"UnitAbilityModifiers","UnitAbilityType",abilityType)
    if #abilities~=1 or not exactRuleFlag(abilities[1].Inactive,true)
        or not exactRuleFlag(abilities[1].Permanent,true)
        or #tags~=1 or tags[1].Tag~=expected.tag
        or #links~=#expected.children then return false end
    local linked={}
    for _,row in ipairs(links) do
        if linked[row.ModifierId] then return false end
        linked[row.ModifierId]=true
    end
    for _,child in ipairs(expected.children) do
        if not linked[child.id] then return false end
        local definitions=C.Rows(rules,"Modifiers","ModifierId",child.id)
        local def=definitions[1]
        local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
        if #definitions~=1 or def.ModifierType~=child.modifierType
            or not exactAbilityModifierFlags(def,false)
            or def.OwnerRequirementSetId~=nil
            or def.SubjectRequirementSetId~=child.requirement
            or #dynamic~=1 or dynamic[1].EffectType~=child.effect
            or dynamic[1].CollectionType~="COLLECTION_OWNER"
            or not exactIdentityArgument(C.Rows(rules,"ModifierArguments","ModifierId",child.id),
                child.argument,child.value) then return false end
        if child.requirement and not exactEmbarkedRequirement(rules) then return false end
    end
    return true
end
local function noncombatAbilityOpportunity(r,rules,link,field,key,modifierId,abilityType,activation)
    local matches=0
    for _,row in ipairs(C.Rows(rules,link,field,key)) do
        if row.ModifierId==modifierId then matches=matches+1 end
    end
    local source=link..":"..key
    if matches~=1 then issue(r,"unit_ability_rule_link_unknown",source,modifierId);return end
    local definitions=C.Rows(rules,"Modifiers","ModifierId",modifierId)
    local def=definitions[1]
    local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local arguments=C.Rows(rules,"ModifierArguments","ModifierId",modifierId)
    if #definitions~=1 or def.ModifierType~="MODIFIER_PLAYER_UNITS_GRANT_ABILITY"
        or not exactAbilityModifierFlags(def,true)
        or #dynamic~=1 or dynamic[1].EffectType~="EFFECT_GRANT_ABILITY"
        or dynamic[1].CollectionType~="COLLECTION_PLAYER_UNITS"
        or def.OwnerRequirementSetId~=nil or def.SubjectRequirementSetId~=nil
        or not exactIdentityArgument(arguments,"AbilityType",abilityType)
        or not exactNoncombatAbilityShape(rules,abilityType) then
        issue(r,"unit_ability_rule_shape_unknown",source,modifierId)
        return
    end
    potential(r,"noncombat_unit_ability_opportunity",modifierId,
        {abilityType=abilityType,activation=activation,unitSubject="unresolved",
         economicValue="unpriced"},"unit_ability_action_value_unresolved")
end
local function building(r,rules,s,c,row)
    local city=r._city
    if not city then issue(r,"city_required",c.kind,c.key);return end
    local source="Building:"..c.key
    local preview=c.preview and c.preview.buildingYields
    if preview then
        local any=false;for _,key in ipairs(C.YIELDS) do if C.Finite(preview[key]) then any=true;break end end
        if not any then preview=nil end
    end
    local powerRule=C.Row(rules,"Buildings_XP2","BuildingType",c.key)
    local range=tonumber(row.RegionalRange)
    local regional=row.RegionalRange~=nil and (not C.Finite(range) or range~=0)
    if GSVPowerRules and GSVPowerRules.Project then
        GSVPowerRules.Project(rules,s,c,row,r,add)
    elseif regional then issue(r,"regional_handler_unavailable",source) end
    local requiredPower=powerRule and tonumber(powerRule.RequiredPower)
    local poweredRows=C.Rows(rules,"Building_YieldChangesBonusWithPower","BuildingType",c.key)
    local powerSensitive=(powerRule and powerRule.RequiredPower~=nil
        and (not C.Finite(requiredPower) or requiredPower~=0)) or #poweredRows>0
    if preview and powerSensitive then
        -- The UI potential-yield getter is called with a guess based on the
        -- city's current free/temporary power. Construction may change fuel
        -- allocation and powered buildings, so this is not a settled delta.
        for _,key in ipairs(C.YIELDS) do
            if C.Finite(preview[key]) then
                potential(r,"powered_building_total_yield_preview",source..":preview",
                    {yieldType=key,amount=preview[key],cityID=city.id,
                     requiredPower=requiredPower},"powered_building_preview_unsettled")
            end
        end
        preview=nil
    end
    if regional then
        -- Regional base amounts, including the home city, are counted exactly
        -- once by Project. The generic preview has no recipient information.
        issue(r,"regional_dynamic_modifiers_unverified",source)
    elseif preview then
        for _,key in ipairs(C.YIELDS) do
            if C.Finite(preview[key]) then add(r,"recurring",key,preview[key],source..":potential",city.id)
            else issue(r,"building_yield_channel_missing",source,key) end
        end
    else
        tableYields(r,rules,"Building_YieldChanges","BuildingType",c.key,"YieldChange",city.id)
        for _,x in ipairs(C.Rows(rules,"Building_YieldsPerEra","BuildingType",c.key)) do
            if s.player and C.Finite(s.player.eraIndex) then
                local n=tonumber(x.YieldChange)
                if C.Finite(n) and type(x.YieldType)=="string" then
                    add(r,"recurring",x.YieldType,n*s.player.eraIndex,"Building_YieldsPerEra:"..c.key,city.id)
                else issue(r,"invalid_rule_amount","Building_YieldsPerEra",c.key) end
            else issue(r,"era_index_unknown",source) end
        end
        if #C.Rows(rules,"Building_YieldChangesBonusWithPower","BuildingType",c.key)>0 then
            -- Current power surplus cannot establish this future building's
            -- allocation, fuel bill or regional effects. The runtime's
            -- GSVPowerRules exposes validated base rows as potentials.
            issue(r,"powered_bonus_static_only",source)
        end
        issue(r,"building_dynamic_yields_unresolved",source)
    end
    if GSVSpecialistRules and GSVSpecialistRules.BuildingImpact then
        GSVSpecialistRules.BuildingImpact(rules,s,c,row,r,add,not regional and preview~=nil)
    end
    staticRow(r,rules,"Buildings","BuildingType",c.key,city.id,regional)
    points(r,rules,"Building_GreatPersonPoints","BuildingType",c.key,city.id)
    if row.RegionalRange~=nil then
        if not C.Finite(range) or range<0 or math.floor(range)~=range then issue(r,"regional_range_rule_invalid",source)
        elseif range>0 and not r.regional then issue(r,"regional_coverage_unresolved",source) end
    end
    if row.CitizenSlots~=nil then
        local slots=tonumber(row.CitizenSlots)
        if C.Finite(slots) and slots>0 then issue(r,"future_citizen_assignment_unresolved",source) end
    end
    if c.kind=="Wonder" and c.key=="BUILDING_TERRACOTTA_ARMY" then
        noncombatAbilityOpportunity(r,rules,"BuildingModifiers","BuildingType",c.key,
            "TERRACOTTA_ARMY_ARCHAEOLOGIST_OPEN_BORDERS",
            "ABILITY_ARCHAEOLOGIST_ENTER_FOREIGN_LANDS","wonder_completion")
    end
    if c.kind=="Wonder" then issue(r,"wonder_race_and_unique_effects_unresolved",source) end
end
local function project(r,rules,s,c,row)
    -- Recompute consumed assets from the snapshot. Never trust a copied quote
    -- if the corresponding building is no longer proven to be present.
    r.costs.buildingConsumption=nil
    local city=r._city;if not city then issue(r,"city_required",c.kind,c.key);return end
    local consumed=C.Rows(rules,"Project_BuildingCosts","ProjectType",c.key)
    if #consumed>0 then
        local active,unread={},false
        for _,rule in ipairs(consumed) do
            local building=rule.ConsumedBuildingType
            if type(building)~="string" or not city.buildings then
                unread=true
            elseif city.buildings[building]==true then
                active[#active+1]=building
            elseif city.buildings[building]~=false then
                unread=true
            end
        end
        if #active==1 and not unread then
            local building=active[1]
            r.costs.buildingConsumption={[building]=1}
            local built=C.Row(rules,"Buildings","BuildingType",building)
            if built and C.Finite(tonumber(built.Maintenance)) then
                potential(r,"removed_building_maintenance_saving","Buildings:"..building,
                    {amount=tonumber(built.Maintenance),cityID=city.id},
                    "project_consumed_building_effects_unresolved")
            end
            for _,yieldRow in ipairs(C.Rows(rules,"Building_YieldChanges","BuildingType",building)) do
                local amount=tonumber(yieldRow.YieldChange)
                if C.Finite(amount) and type(yieldRow.YieldType)=="string" then
                    potential(r,"removed_building_base_yield_loss","Building_YieldChanges:"..building,
                        {yieldType=yieldRow.YieldType,amount=-amount,cityID=city.id},
                        "project_consumed_building_effects_unresolved")
                end
            end
            issue(r,"project_consumed_building_effects_unresolved",c.key,building)
            issue(r,"project_consumed_building_timing_unknown",c.key,building)
        elseif #active==0 and not unread and city.buildingsComplete==true then
            issue(r,"project_consumed_building_not_owned",c.key)
        else
            issue(r,"project_consumed_building_ambiguous",c.key)
        end
    end
    for _,y in ipairs(C.Rows(rules,"Project_YieldConversions","ProjectType",c.key)) do
        local pct=tonumber(y.PercentOfProductionRate)
        if C.Finite(pct) and six[y.YieldType] then
            -- Project conversion uses the engine's active production rate and
            -- settlement timing. Current city production is context only.
            potential(r,"project_yield_conversion_base_rule","Project_YieldConversions:"..c.key,
                {yieldType=y.YieldType,rawPercentOfProductionRate=pct,
                 observedCityProduction=city.production,cityID=city.id},
                "project_conversion_settlement_unknown")
        else issue(r,"project_conversion_unknown",c.key,y.YieldType) end
    end
    local projectPoints=C.Rows(rules,"Project_GreatPersonPoints","ProjectType",c.key)
    if #projectPoints>0 then
        r.unlocks=r.unlocks or {}
        for _,rule in ipairs(projectPoints) do
            local base=tonumber(rule.Points)
            if type(rule.GreatPersonClassType)=="string" and C.Finite(base) then
                add(r,"metrics",rule.GreatPersonClassType.."_POINTS_BASE_RULE_POTENTIAL",base,
                    "Project_GreatPersonPoints:"..c.key,city.id)
                r.unlocks[#r.unlocks+1]={kind="ProjectGreatPersonPoints",
                    key=rule.GreatPersonClassType,status="progression_and_timing_unverified",
                    baseRulePoints=base,progressionModel=rule.PointProgressionModel,
                    progressionParam1=tonumber(rule.PointProgressionParam1)}
            else issue(r,"project_great_person_rule_invalid",c.key) end
        end
        issue(r,"project_great_person_point_timing_unresolved",c.key)
    end
    local xp=C.Row(rules,"Projects_XP2","ProjectType",c.key)
    if xp and xp.CreateBuilding then
        r.unlocks=r.unlocks or {}
        r.unlocks[#r.unlocks+1]={kind="ProjectCreatedBuilding",key=xp.CreateBuilding,
            status="potential_after_completion"}
        issue(r,"project_created_building_unresolved",c.key,xp.CreateBuilding)
    end
    if row.AmenitiesWhileActive~=nil then
        local n=tonumber(row.AmenitiesWhileActive)
        if C.Finite(n) then add(r,"metrics","AMENITIES_DURING_CONSTRUCTION",n,"Projects:"..c.key,city.id)
        else issue(r,"project_active_amenities_unknown",c.key) end
    end
end
local function unlocks(r,rules,c)
    local field=c.kind=="Technology" and "PrereqTech" or "PrereqCivic"
    local families={{"Buildings","BuildingType"},{"Districts","DistrictType"},{"Improvements","ImprovementType"},
        {"Projects","ProjectType"},{"Units","UnitType"},{"Policies","PolicyType"}}
    r.unlocks={}
    for _,spec in ipairs(families) do for _,row in ipairs(C.Rows(rules,spec[1],field,c.key)) do
        r.unlocks[#r.unlocks+1]={kind=spec[1],key=row[spec[2]],status="potential_not_built"}
    end end
    table.sort(r.unlocks,function(a,b) if a.kind==b.kind then return a.key<b.key end;return a.kind<b.kind end)
end
local function replaceModifierRoot(r,rules,s,c,link,field)
    local previous=c.parameters and c.parameters.replaces
    if previous then
        local family=roots[c.kind]
        if not family or not C.Row(rules,family[1],field,previous) then
            issue(r,"replacement_rule_unknown",c.kind,previous);return
        end
        local player=s.player or {}
        local active
        if c.kind=="Government" then
            if player.government==previous then active=true
            elseif player.governmentReadComplete==true or type(player.government)=="string" then
                active=false
            end
        elseif c.kind=="Policy" then
            if player.policies and player.policies[previous]==true then active=true end
            for _,slot in ipairs(player.policySlots or {}) do
                if slot.policy==previous then active=true;break end
            end
            if active==nil and player.policySlotsComplete==true then active=false end
        end
        if active==false then issue(r,"replacement_not_active",c.kind,previous);return end
        if active~=true then issue(r,"replacement_state_unknown",c.kind,previous);return end
        local before={};local list=r.breakdown
        r.breakdown=before
        local oldrec,oldone,oldmetrics=r.delta.recurring,r.delta.oneTime,r.delta.metrics
        local oldByCity,oldByPlot=r.delta.byCity,r.delta.byPlot
        r.delta.recurring={};r.delta.oneTime={};r.delta.metrics={}
        r.delta.byCity={};r.delta.byPlot={}
        r._replacementBaseline=true
        linkedModifiers(r,rules,s,link,field,previous)
        r._replacementBaseline=nil
        local drec,dmetrics=r.delta.recurring,r.delta.metrics
        local dcity,dplot=r.delta.byCity,r.delta.byPlot
        r.delta.recurring=oldrec;r.delta.oneTime=oldone;r.delta.metrics=oldmetrics
        r.delta.byCity=oldByCity;r.delta.byPlot=oldByPlot;r.breakdown=list
        for k,n in pairs(drec) do add(r,"recurring",k,-n,"replaced:"..previous) end
        for k,n in pairs(dmetrics) do add(r,"metrics",k,-n,"replaced:"..previous) end
        for id,parts in pairs(dcity) do
            local target=r.delta.byCity[id] or {};r.delta.byCity[id]=target
            for bucket,values in pairs(parts) do
                target[bucket]=target[bucket] or {};C.Merge(target[bucket],values,-1)
            end
        end
        for id,parts in pairs(dplot) do
            local target=r.delta.byPlot[id] or {};r.delta.byPlot[id]=target
            for bucket,values in pairs(parts) do
                target[bucket]=target[bucket] or {};C.Merge(target[bucket],values,-1)
            end
        end
    elseif c.kind=="Government" or c.kind=="Policy" and not (r.policyPlan and r.policyPlan.status=="fill_empty_slot") then
        issue(r,"replacement_not_specified",c.kind,c.key)
    end
end
local function integer(n) return C.Finite(n) and n>=0 and n==math.floor(n) end
local function citizenSource(r,rules,s,c)
    local from=c.parameters and c.parameters.fromPlotID
    if from==nil then issue(r,"citizen_origin_unknown",c.key);return nil end
    local old=s.plots and s.plots[from]
    if not old or old.visible~=true or old.owner~=s.playerID or old.cityID~=c.cityID then
        issue(r,"citizen_origin_not_visible_same_city",c.key,from);return nil
    end
    if old.district and old.district~=false then
        local data=old.id==from and GSVSpecialistRules and GSVSpecialistRules.Origin
            and GSVSpecialistRules.Origin(rules,s,r._city,old)
        if data then return old,data end
        issue(r,"specialist_or_city_center_source_unmodelled",c.key,from);return nil
    end
    if not integer(old.worked) or old.worked<1 then
        issue(r,"citizen_origin_worker_unknown",c.key,from);return nil
    end
    return old
end
local function citizenPlotYields(r,plot,source)
    local out={}
    if not plot or type(plot.yields)~="table" then issue(r,"citizen_yields_unknown",source);return nil end
    for _,key in ipairs(C.YIELDS) do
        if C.Finite(plot.yields[key]) then out[key]=plot.yields[key]
        else issue(r,"citizen_yield_unknown",source,key) end
    end
    return out
end
local function population(r,rules,s,c)
    local plot=r._plot
    if not plot or plot.visible~=true or plot.owner~=s.playerID or plot.cityID~=c.cityID then
        issue(r,"citizen_destination_not_visible_same_city",c.key,c.plotID);return
    end
    local from,origin=citizenSource(r,rules,s,c)
    local function leaveSlot()
        if not origin then return end
        r.specialistOrigin=origin
        for _,class in ipairs(C.Keys(origin.basePointsPerWorker)) do
            add(r,"recurring",class.."_POINTS",-origin.basePointsPerWorker[class],
                "specialist_origin_base_points",c.cityID,from.id)
        end
        issue(r,"specialist_source_dynamic_modifiers_unverified",c.key,from.id)
    end
    if c.parameters and c.parameters.fromPlotID==c.plotID then
        issue(r,"citizen_source_equals_destination",c.key,c.plotID);return
    end
    local specialist=c.key=="ASSIGN_SPECIALIST"
    if specialist then
        local params,preview=c.parameters or {},c.preview or {}
        if type(params.districtType)~="string" or plot.district~=params.districtType then
            issue(r,"specialist_district_unverified",c.key,c.plotID);return
        end
        if params.capacityStatus~="static_rules_only" then
            issue(r,"specialist_capacity_unknown",c.key,c.plotID);return
        end
        if not integer(params.occupiedSpecialists) or not integer(params.staticCapacity) then
            issue(r,"specialist_capacity_unknown",c.key,c.plotID);return
        end
        if params.occupiedSpecialists>=params.staticCapacity then
            issue(r,"specialist_slot_full",c.key,c.plotID);return
        end
        if preview.districtPillageStatus~=nil then
            issue(r,"specialist_district_pillage_unverified",c.key,c.plotID);return
        end
        if preview.ruleStatus~="static_components_only" or type(preview.ruleYields)~="table"
            or type(preview.ruleGreatPersonPoints)~="table" then
            issue(r,"specialist_rule_yields_unknown",c.key,c.plotID);return
        end
        local observed=preview.observedWorkerYields
        local targetYields=observed or preview.ruleYields
        if observed then
            r.specialist={status="observed_staffed_slot_prediction",cityID=c.cityID,plotID=c.plotID,
                workers=params.occupiedSpecialists,perWorker=C.Copy(observed),
                differenceFromBase=C.Difference(observed,preview.ruleYields)}
        end
        if not from then
            for key,n in pairs(targetYields) do
                if six[key] and C.Finite(n) then
                    add(r,"metrics",key.."_SPECIALIST_ASSIGNMENT_POTENTIAL",n,"specialist_rule_preview",c.cityID,c.plotID)
                else issue(r,"specialist_rule_yield_invalid",c.key,key) end
            end
            for class,n in pairs(preview.ruleGreatPersonPoints) do
                if type(class)=="string" and class:match("^GREAT_PERSON_CLASS_[A-Z0-9_]+$") and C.Finite(n) then
                    add(r,"metrics",class.."_POINTS_SPECIALIST_ASSIGNMENT_POTENTIAL",n,
                        "specialist_rule_preview",c.cityID,c.plotID)
                else issue(r,"specialist_rule_points_invalid",c.key,class) end
            end
            return
        end
        local old=citizenPlotYields(r,from,"citizen_origin:"..tostring(from.id))
        if not old then return end
        leaveSlot()
        for key,n in pairs(preview.ruleYields) do
            if not six[key] or not C.Finite(n) then issue(r,"specialist_rule_yield_invalid",c.key,key) end
        end
        for _,key in ipairs(C.YIELDS) do
            local target=targetYields[key] or 0
            if old[key]~=nil and C.Finite(target) then
                add(r,"recurring",key,target,observed and "specialist_staffed_slot" or "specialist_rule_preview",c.cityID,c.plotID)
                add(r,"recurring",key,-old[key],"citizen_reassignment:origin",c.cityID,from.id)
            else issue(r,"specialist_reassignment_channel_unknown",c.key,key) end
        end
        for class,n in pairs(preview.ruleGreatPersonPoints) do
            if type(class)=="string" and class:match("^GREAT_PERSON_CLASS_[A-Z0-9_]+$") and C.Finite(n) then
                add(r,"recurring",class.."_POINTS",n,"specialist_rule_preview",c.cityID,c.plotID)
            else issue(r,"specialist_rule_points_invalid",c.key,class) end
        end
        issue(r,"specialist_dynamic_modifiers_unverified",c.key)
        return
    end
    if plot.district and plot.district~=false then
        issue(r,"district_plot_requires_specialist_candidate",c.key,c.plotID);return
    end
    if not integer(plot.worked) then issue(r,"citizen_destination_worker_unknown",c.key,c.plotID);return end
    if plot.worked>0 then issue(r,"citizen_destination_occupied",c.key,c.plotID);return end
    local after=citizenPlotYields(r,plot,"citizen_destination:"..tostring(plot.id))
    if not after then return end
    if not from then
        for key,n in pairs(after) do add(r,"metrics",key.."_ASSIGNMENT_POTENTIAL",n,"citizen_destination",c.cityID,c.plotID) end
        return
    end
    local before=citizenPlotYields(r,from,"citizen_origin:"..tostring(from.id))
    if not before then return end
    leaveSlot()
    for _,key in ipairs(C.YIELDS) do
        if after[key]~=nil and before[key]~=nil then
            add(r,"recurring",key,after[key],"citizen_reassignment:destination",c.cityID,plot.id)
            add(r,"recurring",key,-before[key],"citizen_reassignment:origin",c.cityID,from.id)
        end
    end
    issue(r,"citizen_food_and_growth_response_unverified",c.key)
end
local function greatPersonCost(r,rules,s,c,row)
    local mode=c.parameters and c.parameters.acquisition
    if mode~="RECRUIT" and mode~="GOLD" and mode~="FAITH" then
        issue(r,"great_person_acquisition_unknown",c.key);return
    end
    r.timing.completionTurns=0
    local class=row.GreatPersonClassType
    if type(class)~="string" then issue(r,"great_person_class_unknown",c.key);return end
    local definition=C.Row(rules,"GreatPersonClasses","GreatPersonClassType",class)
    if c.parameters.classID~=nil and definition and definition.Index~=nil
        and c.parameters.classID~=definition.Index then
        issue(r,"great_person_class_mismatch",c.key);return
    end
    local observed=s.player and s.player.greatPersonPoints and s.player.greatPersonPoints[class]
    if observed and C.Finite(observed.total) then
        r.baseline.greatPersonPoints={[class]=observed.total}
    end
    if mode=="RECRUIT" then
        local quote=c.preview and c.preview.recruitPointsCost
        if C.Finite(quote) and quote>=0 then r.costs[class.."_POINTS"]=quote
        else issue(r,"great_person_points_cost_unknown",c.key,class) end
    else
        local currency=mode=="GOLD" and "YIELD_GOLD" or "YIELD_FAITH"
        if not C.Finite(r.costs[currency]) or r.costs[currency]<0 then
            issue(r,"great_person_patronage_quote_unknown",c.key,currency)
        end
    end
end

-- Recruitment unlocks an action. Neither its later activation nor the
-- target city's future state can be assumed at recruitment time.
-- @supports-effect EFFECT_GRANT_BUILDING_IN_CITY_IGNORE
-- @supports-effect EFFECT_GRANT_PLAYER_SPECIFIC_TECH_BOOST_GREAT_PERSON
local function greatPersonDistrictAction(r,rules,s,person,action,effectType)
    local tech=effectType=="EFFECT_GRANT_PLAYER_SPECIFIC_TECH_BOOST_GREAT_PERSON"
    local expected=tech and "MODIFIER_PLAYER_GRANT_SPECIFIC_TECH_BOOST"
        or "MODIFIER_SINGLE_CITY_GRANT_BUILDING_IN_CITY_IGNORE"
    local id=action.ModifierId
    local source="GreatPersonIndividualActionModifiers:"..tostring(person.GreatPersonIndividualType)
    local definitions=C.Rows(rules,"Modifiers","ModifierId",id)
    local def=definitions[1]
    local dynamics=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local args=C.Rows(rules,"ModifierArguments","ModifierId",id)
    local target=args[1] and args[1].Value
    local district=person.ActionRequiresCompletedDistrictType
    local missing=person.ActionRequiresMissingBuildingType
    local unsupportedRequirement=false
    for key,value in pairs(person) do
        if type(key)=="string" and key:match("^ActionRequires")
            and key~="ActionRequiresOwnedTile"
            and key~="ActionRequiresCompletedDistrictType"
            and key~="ActionRequiresMissingBuildingType"
            and value~=nil and value~=0 and value~=false then
            unsupportedRequirement=true;break
        end
    end
    local linkCount=0
    for _,link in ipairs(C.Rows(rules,"GreatPersonIndividualActionModifiers",
        "GreatPersonIndividualType",person.GreatPersonIndividualType)) do
        if link.ModifierId==id then linkCount=linkCount+1 end
    end
    if not s.metadata or s.metadata.visibilityScope~="player" then
        issue(r,"great_person_action_visibility_unknown",source,id);return
    end
    if #C.Rows(rules,"GreatPersonIndividuals","GreatPersonIndividualType",
        person.GreatPersonIndividualType)~=1
        or linkCount~=1 or action.AttachmentTargetType~="GREAT_PERSON_ACTION_ATTACHMENT_TARGET_DISTRICT_IN_TILE"
        or #definitions~=1 or def.ModifierType~=expected
        or #dynamics~=1 or dynamics[1].CollectionType~="COLLECTION_OWNER"
        or dynamics[1].EffectType~=effectType
        or not exactRuleFlag(def.RunOnce,true) or not exactRuleFlag(def.NewOnly,false)
        or not exactRuleFlag(def.Permanent,true) or not exactRuleFlag(def.Repeatable,false)
        or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
        or def.OwnerRequirementSetId~=nil or def.SubjectRequirementSetId~=nil
        or type(target)~="string" or not exactIdentityArgument(args,tech and "TechType" or "BuildingType",target)
        or type(district)~="string" or not district:match("^DISTRICT_[A-Z0-9_]+$")
        or not exactRuleFlag(person.ActionRequiresOwnedTile,true)
        or not exactRuleFlag(person.ActionEffectTileHighlighting,true)
        or not C.Finite(tonumber(person.ActionCharges))
        or tonumber(person.ActionCharges)<1
        or tonumber(person.ActionCharges)~=math.floor(tonumber(person.ActionCharges))
        or unsupportedRequirement
        or (missing~=nil and (type(missing)~="string"
            or not missing:match("^BUILDING_[A-Z0-9_]+$")
            or #C.Rows(rules,"Buildings","BuildingType",missing)~=1)) then
        issue(r,tech and "great_person_tech_action_rule_unknown" or "great_person_building_action_rule_unknown",source,id)
        return
    end
    if tech then
        local boosts=C.Rows(rules,"Boosts","TechnologyType",target)
        local percent=boosts[1] and boosts[1].Boost
        if missing~=nil or not target:match("^TECH_[A-Z0-9_]+$")
            or #C.Rows(rules,"Technologies","TechnologyType",target)~=1
            or #boosts~=1 or boosts[1].CivicType~=nil
            or not C.Finite(percent) or percent<=0 or percent>100 then
            issue(r,"great_person_tech_action_rule_unknown",source,id);return
        end
        local known=(s.knownTechs or {})[target]
        local boosted=(s.techBoosts or {})[target]
        local status=known==true and "already_researched" or boosted==true and "already_boosted"
            or (known==false and boosted==false) and "not_yet_boosted" or "unknown"
        potential(r,"great_person_action_tech_boost",id,
            {greatPersonType=person.GreatPersonIndividualType,technologyType=target,
             requiredDistrictType=district,attachmentTargetType=action.AttachmentTargetType,
             activation="great_person_unit_action",baseBoostPercent=percent,
             currentResearchStatus=status,economicValue="unpriced"},
            "great_person_tech_boost_activation_and_progress_unknown")
        return
    end
    local buildingType=target
    local buildings=C.Rows(rules,"Buildings","BuildingType",buildingType)
    if not buildingType:match("^BUILDING_[A-Z0-9_]+$") or #buildings~=1
        or not exactRuleFlag(buildings[1].IsWonder,false) or buildings[1].PrereqDistrict~=district then
        issue(r,"great_person_building_action_rule_unknown",source,id);return
    end
    potential(r,"great_person_action_building_grant",id,
        {greatPersonType=person.GreatPersonIndividualType,buildingType=buildingType,
         requiredDistrictType=district,requiresMissingBuildingType=missing,
         attachmentTargetType=action.AttachmentTargetType,
         activation="great_person_unit_action",targetCityStatus="unknown",
         buildingStateStatus="unknown",economicValue="unpriced"},
        "great_person_building_action_target_and_yields_unresolved")
end
local function routeYields(r,yields,source,cityID,factor,missing)
    if type(yields)~="table" then issue(r,missing,source);return end
    for _,key in ipairs(C.YIELDS) do
        if C.Finite(yields[key]) then add(r,"recurring",key,yields[key]*factor,source,cityID)
        else issue(r,"trade_route_yield_unknown",source,key) end
    end
end
local function routeBranchYields(origin,destination,ownDestination)
    if type(origin)~="table" or (ownDestination and type(destination)~="table") then return nil end
    local combined={}
    for _,key in ipairs(C.YIELDS) do
        local first=origin[key]
        local second=ownDestination and destination[key] or 0
        if not C.Finite(first) or not C.Finite(second) then return nil end
        combined[key]=first+second
    end
    return combined
end
local function replacedRoute(r,s,c)
    local params=c.parameters or {}
    local ref=params.replacesRouteIndex or params.replacesRoute
    if ref==nil then return nil,false end
    local routes=r._city and r._city.routes
    if type(routes)~="table" then issue(r,"old_trade_route_snapshot_unknown",c.key);return nil,true end
    if type(ref)=="number" then
        if integer(ref) and ref>=1 and routes[ref] then return routes[ref],true end
    elseif type(ref)=="string" then
        local found
        for _,route in ipairs(routes) do if route.routeKey==ref then
            if found then issue(r,"old_trade_route_ambiguous",c.key,ref);return nil,true end
            found=route
        end end
        if found then return found,true end
    elseif type(ref)=="table" then
        local found
        for _,route in ipairs(routes) do
            local same=ref.DestinationCityPlayer~=nil and ref.DestinationCityID~=nil
                and route.DestinationCityPlayer==ref.DestinationCityPlayer
                and route.DestinationCityID==ref.DestinationCityID
            if ref.routeID~=nil then same=route.routeID==ref.routeID end
            if same then
                if found then issue(r,"old_trade_route_ambiguous",c.key);return nil,true end
                found=route
            end
        end
        if found then return found,true end
    end
    issue(r,"old_trade_route_not_found",c.key);return nil,true
end
local function districtTradeRules(r,rules,s,c)
    local params=c.parameters or {}
    local origin=r._city
    local rows=rules.District_TradeRouteYields
    if type(rows)~="table" then issue(r,"district_trade_route_rules_unavailable",c.key);return end
    if type(params.destinationOwner)~="number" then
        issue(r,"district_trade_route_destination_owner_unknown",c.key);return
    end
    local destinationIsOwn=params.destinationOwner==s.playerID
    local destination=destinationIsOwn and s.cities and s.cities[params.destinationCityID]
    local function observedCity(city,field,branch)
        if not city or city.districtsComplete~=true or type(city.districtInstances)~="table" then
            issue(r,"district_trade_route_districts_incomplete",c.key,branch);return
        end
        for _,instance in ipairs(city.districtInstances) do
            if instance.complete==true and instance.pillaged==false then
                for _,rule in ipairs(rows) do
                    if rule.DistrictType==instance.key then
                        local originAmount=tonumber(rule.YieldChangeAsOrigin)
                        local domesticAmount=tonumber(rule.YieldChangeAsDomesticDestination)
                        local internationalAmount=tonumber(rule.YieldChangeAsInternationalDestination)
                        local selected=tonumber(rule[field])
                        if type(rule.DistrictType)~="string" or not six[rule.YieldType]
                            or not C.Finite(originAmount) or not C.Finite(domesticAmount)
                            or not C.Finite(internationalAmount) or not C.Finite(selected) then
                            issue(r,"district_trade_route_rule_invalid",c.key,rule.DistrictType)
                        elseif selected~=0 then
                            potential(r,"district_trade_route_base_rule",
                                "District_TradeRouteYields:"..rule.DistrictType..":"..rule.YieldType,
                                {branch=branch,sourceCityID=city.id,beneficiaryCityID=c.cityID,
                                districtType=rule.DistrictType,districtPlotID=instance.plotID,
                                yieldType=rule.YieldType,rawAmount=selected,
                                rawOriginAmount=originAmount,
                                rawDomesticDestinationAmount=domesticAmount,
                                rawInternationalDestinationAmount=internationalAmount,
                                districtState="observed_complete_nonpillaged"},
                                "trade_route_base_rule_already_in_preview")
                        end
                    end
                end
            elseif instance.complete==nil or (instance.complete==true and instance.pillaged==nil) then
                issue(r,"district_trade_route_district_state_unknown",c.key,instance.key)
            end
        end
    end
    observedCity(origin,"YieldChangeAsOrigin","origin")
    if destinationIsOwn then
        observedCity(destination,"YieldChangeAsDomesticDestination","domestic_destination")
    else
        -- A visible foreign center does not reveal all of that city's
        -- districts. Export rules as possibilities, never as active yields.
        issue(r,"district_trade_route_foreign_districts_unknown",c.key)
        for _,rule in ipairs(rows) do
            local originAmount=tonumber(rule.YieldChangeAsOrigin)
            local domesticAmount=tonumber(rule.YieldChangeAsDomesticDestination)
            local internationalAmount=tonumber(rule.YieldChangeAsInternationalDestination)
            if type(rule.DistrictType)~="string" or not six[rule.YieldType]
                or not C.Finite(originAmount) or not C.Finite(domesticAmount)
                or not C.Finite(internationalAmount) then
                issue(r,"district_trade_route_rule_invalid",c.key,rule.DistrictType)
            elseif internationalAmount~=0 then
                potential(r,"district_trade_route_possible_foreign_rule",
                    "District_TradeRouteYields:"..rule.DistrictType..":"..rule.YieldType,
                    {branch="international_destination",beneficiaryCityID=c.cityID,
                    districtType=rule.DistrictType,yieldType=rule.YieldType,
                    rawAmount=internationalAmount,rawOriginAmount=originAmount,
                    rawDomesticDestinationAmount=domesticAmount,
                    rawInternationalDestinationAmount=internationalAmount,
                    districtState="foreign_district_state_unknown"},
                    "trade_route_foreign_rule_application_unknown")
            end
        end
    end
end
local function tradeRoute(r,rules,s,c)
    if not r._city then issue(r,"trade_route_origin_city_unknown",c.key);return end
    local params,preview=c.parameters or {},c.preview or {}
    districtTradeRules(r,rules,s,c)
    routeYields(r,preview.originYields,"trade_route_potential:origin:"..c.key,c.cityID,1,
        "trade_route_preview_missing")
    if params.destinationOwner==s.playerID then
        if s.cities and s.cities[params.destinationCityID] then
            routeYields(r,preview.destinationYields,"trade_route_potential:destination:"..c.key,
                params.destinationCityID,1,"trade_route_destination_yield_unknown")
        else issue(r,"trade_route_own_destination_unknown",c.key,params.destinationCityID) end
    elseif params.destinationOwner==nil then issue(r,"trade_route_destination_owner_unknown",c.key) end
    local old,requested=replacedRoute(r,s,c)
    if requested then
        if old then
            if old.OriginCityID~=c.cityID or (old.OriginCityPlayer~=nil and old.OriginCityPlayer~=s.playerID) then
                issue(r,"old_trade_route_origin_mismatch",c.key)
            else
                routeYields(r,old.originYields,"trade_route_replaced:origin:"..c.key,c.cityID,-1,
                    "old_trade_route_yield_unknown")
                if old.DestinationCityPlayer==s.playerID then
                    if s.cities and s.cities[old.DestinationCityID] then
                        routeYields(r,old.destinationYields,"trade_route_replaced:destination:"..c.key,
                            old.DestinationCityID,-1,"old_trade_route_destination_yield_unknown")
                    else issue(r,"old_trade_route_own_destination_unknown",c.key) end
                end
                if integer(old.remainingTurns) then r.timing.replacedRouteRemainingTurns=old.remainingTurns
                else issue(r,"old_trade_route_remaining_duration_unknown",c.key) end
            end
        end
    end
    if integer(preview.durationTurns) and preview.durationTurns>0 then
        r.timing.durationTurns=preview.durationTurns
    else issue(r,"trade_route_duration_unknown",c.key) end
    if requested and old and r.timing.durationTurns and integer(old.remainingTurns)
        and old.remainingTurns>=0 and old.OriginCityID==c.cityID
        and (old.OriginCityPlayer==nil or old.OriginCityPlayer==s.playerID) then
        local newOwn=params.destinationOwner==s.playerID
        local oldOwn=old.DestinationCityPlayer==s.playerID
        local newYields=routeBranchYields(preview.originYields,preview.destinationYields,newOwn)
        local oldYields=routeBranchYields(old.originYields,old.destinationYields,oldOwn)
        if newYields and oldYields then
            r.timing.routeBranch={newYields=newYields,oldYields=oldYields,
                newDurationTurns=r.timing.durationTurns,oldRemainingTurns=old.remainingTurns}
        else issue(r,"route_replacement_branch_yields_unknown",c.key) end
    end
end
-- A minor's ALL_PLAYERS attachment is evaluated for one met recipient only.
-- The peace test concerns this minor, independently of all other wars.
local function envoyAttachment(rules,id)
    local function single(t,f,v)
        local rows=C.Rows(rules,t,f,v)
        if #rows==1 then return rows[1] end
    end
    local function read(mid)
        local def=single("Modifiers","ModifierId",mid)
        if not def or def.OwnerRequirementSetId or def.OwnerStackLimit or def.SubjectStackLimit then return end
        for _,k in ipairs({"RunOnce","NewOnly","Permanent","Repeatable"}) do
            if not exactRuleFlag(def[k],false) then return end
        end
        local dyn=single("DynamicModifiers","ModifierType",def.ModifierType)
        if not dyn then return end
        local args={}
        for _,a in ipairs(C.Rows(rules,"ModifierArguments","ModifierId",mid)) do
            if type(a.Name)~="string" or args[a.Name]~=nil or a.Value==nil or a.Type~="ARGTYPE_IDENTITY"
                or a.Extra~=nil or a.SecondExtra~=nil then return end
            args[a.Name]=a.Value
        end
        return def,dyn,args
    end
    local parent,dyn,a=read(id)
    if not parent or parent.ModifierType~="MODIFIER_ALL_PLAYERS_ATTACH_MODIFIER"
        or dyn.CollectionType~="COLLECTION_ALL_PLAYERS" or dyn.EffectType~="EFFECT_ATTACH_MODIFIER"
        or not exactArgs(a,{ModifierId=true}) or type(a.ModifierId)~="string" then return end
    local setID=parent.SubjectRequirementSetId
    local set=setID and single("RequirementSets","RequirementSetId",setID)
    if not set or set.RequirementSetType~="REQUIREMENTSET_TEST_ALL" then return end
    local links=C.Rows(rules,"RequirementSetRequirements","RequirementSetId",setID)
    local tier,peace
    if #links~=2 then return end
    for _,link in ipairs(links) do
        local req=single("Requirements","RequirementId",link.RequirementId)
        if not req then return end
        for _,k in ipairs({"Triggered","Reverse","Persistent","Inverse"}) do
            if not exactRuleFlag(req[k],false) then return end
        end
        local args=C.Rows(rules,"RequirementArguments","RequirementId",link.RequirementId)
        if req.RequirementType=="REQUIREMENT_PLAYER_IS_AT_PEACE" and #args==0 then peace=true
        elseif req.RequirementType=="REQUIREMENT_PLAYER_HAS_GIVEN_INFLUENCE_TOKENS" and #args==1
            and exactIdentityArgument(args,"MinimumTokens",args[1].Value) then tier=tonumber(args[1].Value)
        else return end
    end
    if not peace or not integer(tier) or tier<1 then return end
    local child,d,b=read(a.ModifierId)
    if not child or not C.Finite(tonumber(b.Amount)) or tonumber(b.Amount)<=0 then return end
    -- @supports-effect EFFECT_ADJUST_CITY_PRODUCTION_BUILDING
    -- @supports-effect EFFECT_ADJUST_CITY_PRODUCTION_DISTRICT
    -- Flat production applies to one queue category at a time, not to the
    -- city's general production yield. Validate the child scope separately.
    local category=({EFFECT_ADJUST_CITY_PRODUCTION_BUILDING="BUILDING",
        EFFECT_ADJUST_CITY_PRODUCTION_DISTRICT="DISTRICT"})[d.EffectType]
    if category and exactArgs(b,{Amount=true}) then
        local condition={category=category,amount=tonumber(b.Amount)}
        if d.CollectionType=="COLLECTION_PLAYER_CAPITAL_CITY"
            and child.ModifierType=="MODIFIER_PLAYER_CAPITAL_CITY_ADJUST_"..category.."_PRODUCTION"
            and not child.SubjectRequirementSetId then
            condition.capital=true
        elseif d.CollectionType=="COLLECTION_PLAYER_CITIES"
            and child.ModifierType=="MODIFIER_PLAYER_CITIES_ADJUST_"..category.."_PRODUCTION_CHANGE" then
            local sid=child.SubjectRequirementSetId
            local test=sid and single("RequirementSets","RequirementSetId",sid)
            local link=test and single("RequirementSetRequirements","RequirementSetId",sid)
            local req=link and single("Requirements","RequirementId",link.RequirementId)
            if not req or test.RequirementSetType~="REQUIREMENTSET_TEST_ALL"
                or req.RequirementType~="REQUIREMENT_CITY_HAS_BUILDING" then return end
            for _,k in ipairs({"Triggered","Reverse","Persistent","Inverse"}) do
                if not exactRuleFlag(req[k],false) then return end
            end
            local args=C.Rows(rules,"RequirementArguments","RequirementId",link.RequirementId)
            if #args~=1 or not exactIdentityArgument(args,"BuildingType",args[1].Value)
                or type(args[1].Value)~="string" or not single("Buildings","BuildingType",args[1].Value) then return end
            condition.requiresBuilding=args[1].Value
        else return end
        return tier,a.ModifierId,condition
    end
    if child.SubjectRequirementSetId or not six[b.YieldType] then return end
    if child.ModifierType=="MODIFIER_PLAYER_CAPITAL_CITY_ADJUST_CITY_YIELD_CHANGE"
        and d.CollectionType=="COLLECTION_PLAYER_CAPITAL_CITY" and d.EffectType=="EFFECT_ADJUST_CITY_YIELD_CHANGE"
        and exactArgs(b,{YieldType=true,Amount=true}) then return tier,a.ModifierId end
    if child.ModifierType=="MODIFIER_PLAYER_CITIES_ADJUST_BUILDING_YIELD_CHANGE"
        and d.CollectionType=="COLLECTION_PLAYER_CITIES" and d.EffectType=="EFFECT_ADJUST_BUILDING_YIELD_CHANGE"
        and exactArgs(b,{YieldType=true,Amount=true,BuildingType=true,CityStatesOnly=true})
        and tonumber(b.CityStatesOnly)==1 and type(b.BuildingType)=="string"
        and single("Buildings","BuildingType",b.BuildingType) then return tier,a.ModifierId end
end
local function envoyProduction(r,rules,s,path)
    local cond=path.production
    local function eligible(city)
        if cond.capital then return city.isCapital end
        local keys={cond.requiresBuilding}
        if not rules.BuildingReplaces or city.buildingsComplete~=true then return end
        for _,row in ipairs(C.Rows(rules,"BuildingReplaces","ReplacesBuildingType",cond.requiresBuilding)) do
            if type(row.CivUniqueBuildingType)~="string" then return end
            keys[#keys+1]=row.CivUniqueBuildingType
        end
        local match
        for _,key in ipairs(keys) do
            local held=city.buildings and city.buildings[key]
            if type(held)~="boolean" then return end
            if held then
                if match then return end
                match=key
            end
        end
        if not match then return false end
        if not city.buildingPillaged or city.buildingPillaged[match]~=false then return end
        return true,match
    end
    local function queue(hash)
        if not C.Finite(hash) or hash==0 or hash==-1 then return end
        local kind,key
        for _,t in ipairs({"Building","District","Project","Unit"}) do
            for _,row in ipairs(C.Rows(rules,t.."s","Hash",hash)) do
                if kind or type(row[t.."Type"])~="string" then return end
                kind,key=string.upper(t),row[t.."Type"]
                if kind=="BUILDING" and not exactRuleFlag(row.IsWonder,false) then return end
            end
        end
        return kind,key
    end
    for _,city in ipairs(cityContexts(s)) do
        local ok,matched=eligible(city)
        if ok==true then
            local kind,key=queue(city.currentProduction)
            local status=not kind and "unknown" or kind==cond.category and "matches" or "different_category"
            potential(r,"envoy_queue_production",path.child,{cityID=city.id,minimumTokens=path.minimumTokens,
                category=cond.category,requiresBuilding=cond.requiresBuilding,matchedBuilding=matched,
                amountIfApplicable=cond.amount,queueStatus=status,currentItem=key,
                currentProductionChange=status=="matches" and cond.amount or nil},
                "envoy_queue_duration_and_modifiers_unverified")
        elseif ok~=false then issue(r,"envoy_city_prerequisite_unknown",path.child,city.id) end
    end
end
local function envoyBenefits(r,rules,s,c,prior)
    local state=c.baseline
    if not s.metadata or s.metadata.visibilityScope~="player" or not s.capabilities
        or s.capabilities.ownCitiesComplete~=true or state.atPeace~=true or r.legality.status~="legal" then
        issue(r,"envoy_recipient_or_peace_unverified",c.key);return
    end
    for _,city in pairs(s.cities or {}) do
        if city.owner~=s.playerID then issue(r,"envoy_scope_unknown",c.key);return end
    end
    local leader=state.leaderType
    local rows=C.Rows(rules,"Leaders","LeaderType",leader)
    if type(leader)~="string" or #rows~=1 or not rows[1].InheritFrom then
        issue(r,"envoy_leader_type_unknown",c.key);return
    end
    local traits=C.Rows(rules,"LeaderTraits","LeaderType",rows[1].InheritFrom)
    if #traits~=1 or type(traits[1].TraitType)~="string" then issue(r,"envoy_class_unknown",c.key);return end
    local trait=traits[1].TraitType
    local pending,seen={},{}
    for _,link in ipairs(C.Rows(rules,"TraitModifiers","TraitType",trait)) do
        local tier,child,production=envoyAttachment(rules,link.ModifierId)
        if tier==prior+1 then
            if seen[child] then issue(r,"envoy_attachment_duplicate",child);return end
            seen[child]=true
            pending[#pending+1]={parent=link.ModifierId,child=child,depth=1,trait=trait,
                minimumTokens=tier,recipientPlayerID=s.playerID,direction=1,production=production}
        end
    end
    for _,path in ipairs(pending) do
        r.attachmentPaths=r.attachmentPaths or {}
        r.attachmentPaths[#r.attachmentPaths+1]=path
        if path.production then envoyProduction(r,rules,s,path)
        else modifier(r,rules,s,path.child,path.parent,1,{[path.parent]=true},{snapshot=s,tokens=prior+1}) end
    end
end
local function envoy(r,rules,s,c)
    local prior=c.baseline and c.baseline.tokens
    if not integer(prior) then issue(r,"envoy_visible_count_unknown",c.key);return end
    if not r.costs or r.costs.ENVOY~=1 then issue(r,"envoy_spend_unknown",c.key);return end
    local afterMinimum=prior+1
    envoyBenefits(r,rules,s,c,prior)
    add(r,"metrics","ENVOYS_AT_CITY_STATE_MINIMUM",1,"envoy:"..c.key)
    local thresholds={}
    for _,requirement in ipairs(rules.Requirements or {}) do
        if requirement.RequirementType=="REQUIREMENT_PLAYER_HAS_GIVEN_INFLUENCE_TOKENS" then
            local args=C.Args(rules,"RequirementArguments","RequirementId",requirement.RequirementId)
            local n=tonumber(args.MinimumTokens)
            if integer(n) and n>0 then thresholds[n]=true end
        end
    end
    if next(thresholds)==nil then issue(r,"envoy_threshold_rules_unavailable",c.key) end
    r.unlocks=r.unlocks or {}
    for _,n in ipairs(C.Keys(thresholds)) do
        if prior<n and afterMinimum>=n then
            add(r,"metrics","ENVOY_THRESHOLD_"..n.."_MINIMUM",1,"envoy_rule:"..c.key)
            r.unlocks[#r.unlocks+1]={kind="EnvoyTier",key=tostring(n),status="minimum_if_action_succeeds"}
        end
    end
    local state=c.baseline or {}
    local limits=C.Rows(rules,"GlobalParameters","Name","INFLUENCE_TOKENS_MINIMUM_FOR_SUZERAIN")
    local minimum=#limits==1 and tonumber(limits[1].Value)
    if not integer(minimum) or minimum<1 then issue(r,"envoy_suzerainty_threshold_unknown",c.key)
    else
        r.envoyContest={minimum=minimum,afterMinimum=afterMinimum,shortfall=math.max(0,minimum-afterMinimum)}
        if state.mostTokensVisible==true and integer(state.mostTokens) then
            r.envoyContest.shortfallForLead=math.max(0,math.max(minimum,state.mostTokens+1)-afterMinimum)
        end
    end
    if state.suzerainStatus~="self" then
        if r.envoyContest and r.envoyContest.shortfallForLead==0
            and (state.suzerainStatus=="none" or state.suzerainStatus=="other") then
            add(r,"metrics","SUZERAINTY_GAINED_MINIMUM",1,"envoy_visible_contest:"..c.key)
        else issue(r,"envoy_suzerainty_visibility_or_contest_unknown",c.key) end
    end
    issue(r,"envoy_bonus_economic_effects_unresolved",c.key)
end
-- Government Plaza and its government buildings (plus Queen's Bibliotheque)
-- receive governor titles through GameModifiers, not their own modifier link.
-- Expose the exact rule as an unpriced completion opportunity. A global
-- major-player grant cannot be treated as an already awarded local title.
local globalGovernorTitleTargets={
    DISTRICT_GOVERNMENT="DISTRICT_GRANT_PLAYER_GOVERNOR_POINTS",
    BUILDING_GOV_CITYSTATES="GOV_BUILDING_CITYSTATES_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_CONQUEST="GOV_BUILDING_CONQUEST_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_CULTURE="GOV_BUILDING_CULTURE_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_FAITH="GOV_BUILDING_FAITH_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_MILITARY="GOV_BUILDING_MILITARY_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_SCIENCE="GOV_BUILDING_SCIENCE_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_SPIES="GOV_BUILDING_SPIES_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_TALL="GOV_BUILDING_TALL_GRANT_GOVERNOR_POINTS",
    BUILDING_GOV_WIDE="GOV_BUILDING_WIDE_GRANT_GOVERNOR_POINTS",
    BUILDING_QUEENS_BIBLIOTHEQUE="QUEENS_BIBLIOTHEQUE_GRANT_GOVERNOR_POINTS",
}
local function exactOff(v) return v==0 or v==false end
local function exactOn(v) return v==1 or v==true end
local function globalGovernorTitlePotential(r,rules,s,c)
    local modifierId=globalGovernorTitleTargets[c.key]
    if not modifierId then return end
    local kind=c.kind=="District" and "DistrictType" or "BuildingType"
    if (kind=="DistrictType" and c.kind~="District")
        or (kind=="BuildingType" and c.kind~="Building" and c.kind~="Wonder") then return end
    if not r._city or r._city.owner~=s.playerID then
        issue(r,"global_governor_title_city_unknown",c.key);return
    end
    if not s.player or s.player.isMinor~=false then
        issue(r,"global_governor_title_major_player_unknown",c.key);return
    end
    if not s.capabilities or s.capabilities.ownCitiesComplete~=true then
        issue(r,"global_governor_title_baseline_unknown",c.key,"city_list_incomplete");return
    end
    local heldKey=kind=="DistrictType" and "districts" or "buildings"
    local completeKey=kind=="DistrictType" and "districtsComplete" or "buildingsComplete"
    for _,city in ipairs(cityContexts(s)) do
        if city.owner~=s.playerID or city[completeKey]~=true or type(city[heldKey])~="table" then
            issue(r,"global_governor_title_baseline_unknown",c.key,city.id);return
        end
        -- The global requirement is already true if any owned city holds the
        -- target. Another copy cannot be treated as a new governor title.
        if city[heldKey][c.key]==true then return end
    end
    local links=C.Rows(rules,"GameModifiers","ModifierId",modifierId)
    local defs=C.Rows(rules,"Modifiers","ModifierId",modifierId)
    local def=defs[1]
    local dynamic=def and C.Rows(rules,"DynamicModifiers","ModifierType",def.ModifierType) or {}
    local args=C.Rows(rules,"ModifierArguments","ModifierId",modifierId)
    local setId=def and def.SubjectRequirementSetId
    local sets=setId and C.Rows(rules,"RequirementSets","RequirementSetId",setId) or {}
    local members=setId and C.Rows(rules,"RequirementSetRequirements","RequirementSetId",setId) or {}
    local reqId=members[1] and members[1].RequirementId
    local reqs=reqId and C.Rows(rules,"Requirements","RequirementId",reqId) or {}
    local reqArgs=reqId and C.Rows(rules,"RequirementArguments","RequirementId",reqId) or {}
    local expectedType=kind=="DistrictType" and "REQUIREMENT_PLAYER_HAS_DISTRICT"
        or "REQUIREMENT_PLAYER_HAS_BUILDING"
    if #links~=1 or #defs~=1 or not def or not setId
        or def.OwnerRequirementSetId~=nil or def.OwnerStackLimit~=nil or def.SubjectStackLimit~=nil
        or not exactOff(def.RunOnce) or not exactOff(def.NewOnly)
        or not exactOn(def.Permanent) or not exactOff(def.Repeatable)
        or #dynamic~=1 or dynamic[1].EffectType~="EFFECT_ADJUST_PLAYER_GOVERNOR_POINTS"
        or dynamic[1].CollectionType~="COLLECTION_MAJOR_PLAYERS"
        or #args~=1 or args[1].Name~="Delta" or args[1].Value~="1"
        or args[1].Type~="ARGTYPE_IDENTITY" or args[1].Extra~=nil
        or args[1].SecondExtra~=nil
        or #sets~=1 or sets[1].RequirementSetType~="REQUIREMENTSET_TEST_ALL"
        or #members~=1 or #reqs~=1 or reqs[1].RequirementType~=expectedType
        or not exactOff(reqs[1].Inverse) or not exactOff(reqs[1].Reverse)
        or not exactOff(reqs[1].Persistent) or not exactOff(reqs[1].Triggered)
        or #reqArgs~=1 or reqArgs[1].Name~=kind or reqArgs[1].Value~=c.key
        or reqArgs[1].Type~="ARGTYPE_IDENTITY" or reqArgs[1].Extra~=nil
        or reqArgs[1].SecondExtra~=nil then
        issue(r,"global_governor_title_rule_unknown",c.key,modifierId);return
    end
    potential(r,"global_governor_title_rule",modifierId,
        {targetType=c.key,cityID=r._city.id,rawTitles=1,
         subjectScope="major_players",activation="after_completion_unverified"},
        "global_governor_title_settlement_unknown")
end
-- @supports-table GlobalParameters
-- Match the settlement water guide, keeping the site component separate
-- from a future city's total housing and from actual current city output.
local function settlementWater(r,rules,s,p)
    local function unknown(reason) issue(r,reason,"settlement_water",r.candidate.plotID) end
    if not s.metadata or s.metadata.visibilityScope~="player" or not p or p.visible~=true
        or p.id~=r.candidate.plotID or p.water~=false or p.mountain~=false
        or p.isImpassable~=false or p.district~=false or type(p.freshWater)~="boolean"
        or type(p.neighbors)~="table" or #p.neighbors~=6 then
        unknown("settlement_water_context_unknown");return
    end
    local checked,coast={},false
    for _,id in ipairs(p.neighbors) do
        local other=s.plots[id]
        if not integer(id) or checked[id] or id==p.id or not other or other.visible~=true
            or other.id~=id or type(other.water)~="boolean"
            or (other.water and type(other.lake)~="boolean") then
            unknown("settlement_water_ring_incomplete");return
        end
        checked[id]=true
        if other.water and other.lake and not p.freshWater then
            unknown("settlement_water_readings_conflict");return
        end
        if other.water and not other.lake then coast=true end
    end
    local amounts={}
    for _,key in ipairs({"NO_WATER","COAST","RIVER_LAKE"}) do
        local rows=C.Rows(rules,"GlobalParameters","Name","CITY_POPULATION_"..key)
        local value=#rows==1 and tonumber(rows[1].Value)
        if not integer(value) then unknown("settlement_water_parameters_unknown");return end
        amounts[key]=value
    end
    local kind=p.freshWater and "RIVER_LAKE" or coast and "COAST" or "NO_WATER"
    potential(r,"settlement_water_housing","CITY_POPULATION_"..kind,
        {plotID=p.id,waterClass=kind,baseHousing=amounts[kind],
         bonusVsDry=amounts[kind]-amounts.NO_WATER,totalHousingStatus="unknown"},
        "settlement_housing_modifiers_unverified")
    return amounts[kind]
end
-- @supports-table Terrain_YieldChanges
-- Unowned sites expose terrain, feature and visible resources only. Do not
-- read a hidden resource or treat the new centre as an already worked tile.
local function visibleTile(rules,s,p,id,center)
    if not p or p.id~=id or p.visible~=true or not s.metadata or s.metadata.visibilityScope~="player"
        or (p.owner~=-1 and not (center and p.owner==s.playerID)) or type(p.water)~="boolean"
        or (center and p.water) or p.mountain~=false
        or p.isImpassable~=false or p.district~=false or p.improvement~=false
        or type(p.terrain)~="string" or p.feature==nil then return end
    local terrain=C.Rows(rules,"Terrains","TerrainType",p.terrain)
    if #terrain~=1 or not exactRuleFlag(terrain[1].Water,p.water)
        or not exactRuleFlag(terrain[1].Impassable,false) then return end
    local before,removed,after={}, {}, {}
    local function read(t,f,v,remove)
        if not rules[t] or #rules[t]==0 then return false end
        local seen={}
        for _,row in ipairs(C.Rows(rules,t,f,v)) do
            local k,n=row.YieldType,row.YieldChange
            if not six[k] or seen[k] or not C.Finite(n) then return false end
            seen[k]=true
            C.Add(before,k,n)
            C.Add(remove and removed or after,k,n)
        end
        return true
    end
    if not read("Terrain_YieldChanges","TerrainType",p.terrain,false) then return end
    local remove=false
    if p.feature~=false then
        local feature=C.Rows(rules,"Features","FeatureType",p.feature)
        if #feature~=1 or (center and not exactRuleFlag(feature[1].Settlement,true))
            or not exactRuleFlag(feature[1].NaturalWonder,false) then return end
        remove=center and exactRuleFlag(feature[1].Removable,true)
        if center and not remove and not exactRuleFlag(feature[1].Removable,false) then return end
        if not read("Feature_YieldChanges","FeatureType",p.feature,remove) then return end
    end
    if p.resource then
        if #C.Rows(rules,"Resources","ResourceType",p.resource)~=1
            or not read("Resource_YieldChanges","ResourceType",p.resource,false) then return end
    end
    if not center then
        for _,key in ipairs(C.YIELDS) do after[key]=after[key] or 0 end
        return after
    end
    local floors={}
    for _,key in ipairs({"YIELD_FOOD","YIELD_PRODUCTION"}) do
        local rows=C.Rows(rules,"GlobalParameters","Name",key.."_CITY_TERRAIN_REPLACE")
        local n=#rows==1 and tonumber(rows[1].Value)
        if not integer(n) then return end
        floors[key]=n
        after[key]=math.max(after[key] or 0,n)
    end
    for _,key in ipairs(C.YIELDS) do
        before[key]=before[key] or 0;after[key]=after[key] or 0
    end
    return {plotID=id,status="visible_base_prediction",floors=floors,baseBefore=before,
        removedFeatureYields=removed,featureCleared=remove,baseAfter=after,
        terrainChange=C.Difference(after,before),scope="center_tile_only_no_population_or_palace"}
end

-- @supports-table StartEras
-- Only the city components below are modelled. Free buildings at later
-- starts, traits and city modifiers remain outside this comparison.
local function foundingProjection(r,rules,s,p,water)
    local cfg=s.metadata.configuration or {}
    local function unknown(reason) issue(r,reason,"settlement_projection",p.id) end
    if not s.capabilities or s.capabilities.ownCitiesComplete~=true or type(s.cities)~="table" then
        return unknown("settlement_capital_status_unknown")
    end
    local capital=next(s.cities)==nil
    if capital then
        if not integer(cfg.startTurn) or s.turn~=cfg.startTurn then
            return unknown("settlement_capital_status_unknown")
        end
    else
        local capitals=0
        for id,city in pairs(s.cities) do
            if city.id~=id or city.owner~=s.playerID or type(city.isCapital)~="boolean" then
                return unknown("settlement_capital_status_unknown")
            end
            if city.isCapital then capitals=capitals+1 end
        end
        if capitals~=1 then return unknown("settlement_capital_status_unknown") end
    end
    local eras=C.Rows(rules,"StartEras","EraType",cfg.startEra)
    if type(cfg.startEra)~="string" or #eras~=1 then return unknown("settlement_start_era_unknown") end
    local suffix=capital and "Capital" or "OtherCities"
    local pop=eras[1]["StartingPopulation"..suffix]
    local housing=eras[1]["StartingHousing"..suffix]
    local amenities=eras[1]["StartingAmenities"..suffix]
    if not integer(pop) or pop<1 or not integer(housing) or not integer(amenities) then
        return unknown("settlement_start_era_fields_unknown")
    end
    local function parameter(name)
        local rows=C.Rows(rules,"GlobalParameters","Name",name)
        local n=#rows==1 and tonumber(rows[1].Value)
        if integer(n) then return n end
    end
    local science=parameter("SCIENCE_PERCENTAGE_YIELD_PER_POP")
    local culture=parameter("CULTURE_PERCENTAGE_YIELD_PER_POP")
    local consumption=parameter("CITY_FOOD_CONSUMPTION_PER_POPULATION")
    if not science or not culture or not consumption then return unknown("settlement_population_rules_unknown") end
    local model={status="partial_base_prediction",plotID=p.id,startEra=cfg.startEra,capital=capital,
        population=pop,populationYields={YIELD_SCIENCE=pop*science/100,YIELD_CULTURE=pop*culture/100},
        foodConsumption=pop*consumption,startHousing=housing,startAmenities=amenities,
        waterHousing=water,workOptions={},assignment="unselected",scope="before_free_buildings_and_modifiers"}
    local gross=C.Merge(C.Copy(r.cityCenter.baseAfter),model.populationYields)
    if capital then
        local rows=C.Rows(rules,"Buildings","BuildingType","BUILDING_PALACE")
        local b=rows[1]
        local changes=C.Rows(rules,"Building_YieldChanges","BuildingType","BUILDING_PALACE")
        if #rows~=1 or not exactRuleFlag(b.Capital,true) or b.PrereqDistrict~="DISTRICT_CITY_CENTER"
            or not integer(b.Housing) or not integer(b.Entertainment) or b.Maintenance~=0 or #changes==0 then
            return unknown("settlement_palace_unknown")
        end
        local palace={}
        for _,row in ipairs(changes) do
            if not six[row.YieldType] or palace[row.YieldType]~=nil or not C.Finite(row.YieldChange) then
                return unknown("settlement_palace_unknown")
            end
            palace[row.YieldType]=row.YieldChange
        end
        model.palaceYields=palace
        model.palaceHousing=b.Housing
        model.palaceAmenities=b.Entertainment
        C.Merge(gross,palace)
        housing=housing+b.Housing
        amenities=amenities+b.Entertainment
    end
    if water then model.baseHousing=water+housing end
    model.baseAmenities=amenities
    model.grossBeforeWork=gross
    model.netBeforeWork=C.Copy(gross)
    model.netBeforeWork.YIELD_FOOD=gross.YIELD_FOOD-model.foodConsumption
    r.settlementProjection=model
    -- A choice adds exactly one worked tile. No automatic yield preferences
    -- or implicit transfers from another city, even for multi-population starts.
    local ids={}
    if type(p.neighbors)~="table" or #p.neighbors~=6 then return unknown("settlement_work_ring_incomplete") end
    for _,id in ipairs(p.neighbors) do
        if not integer(id) or id==p.id or ids[id] then return unknown("settlement_work_ring_incomplete") end
        ids[id]=true
    end
    for _,id in ipairs(C.Keys(ids)) do
        local tile=visibleTile(rules,s,s.plots[id],id,false)
        if tile then
            local option={plotID=id,baseYields=tile,remainingPopulation=pop-1}
            if pop==1 then option.netIfWorked=C.Merge(C.Copy(model.netBeforeWork),tile) end
            model.workOptions[#model.workOptions+1]=option
        end
    end
    model.workOptionsScope="visible_unowned_unimproved_first_ring_if_acquired_and_workable"
    if #model.workOptions<6 then unknown("settlement_work_options_partial") end
end
function E.Evaluate(rules,s,c,options)
    options=options or {}
    local r={schemaVersion=1,metadata=C.Copy(s.metadata or {}),candidate=C.Copy(c),
        legality=C.Copy(c.legality or {status="unknown",source="not_checked"}),
        baseline={yields={}},delta={recurring={},oneTime={},duringConstruction={},metrics={},byCity={},byPlot={}},
        costs=C.Copy(c.costs or {}),timing={completionTurns=c.completionTurns},breakdown={},issues={},
        coverage={complete=true,status="modelled",validation="not_runtime_verified"}}
    r.metadata.playerID=s.playerID;r.metadata.turn=s.turn;r.metadata.phase=s.phase;r.metadata.stateVersion=s.stateVersion
    r._snapshot=s;r._city=s.cities and s.cities[c.cityID];r._plot=s.plots and s.plots[c.plotID];r._plotID=c.plotID
    if r._city then r.baseline.yields=C.Copy(r._city.yields or {}) end
    if not s.metadata or s.metadata.visibilityScope~="player" then issue(r,"visibility_scope_unverified",c.kind) end
    if not s.metadata or not s.metadata.rulesFingerprint then issue(r,"rules_fingerprint_missing",c.kind) end
    if r.legality.status~="legal" then issue(r,"candidate_legality_"..tostring(r.legality.status),c.kind,c.key) end
    for _,problem in ipairs(s.issues or {}) do issue(r,"snapshot_issue",problem.code,problem.message) end
    local root=roots[c.kind]
    if root then
        local ruleKey=c.kind=="GreatPerson" and (c.ruleKey or c.key) or c.key
        local row=C.Row(rules,root[1],root[2],ruleKey)
        local repair=(c.kind=="Building" or c.kind=="Wonder")
            and c.parameters and c.parameters.repair==true
        if not row then issue(r,"unknown_candidate",c.kind,c.key)
        elseif GSVDirectRules and GSVDirectRules.Prepare and GSVDirectRules.Prepare(rules,s,c,r,row)==false then
            issue(r,"candidate_transition_unavailable",c.kind,c.key)
        else
            if repair then
                local city=r._city
                if not city or not city.buildings or city.buildings[ruleKey]~=true
                    or not city.buildingPillaged or city.buildingPillaged[ruleKey]~=true then
                    issue(r,"building_repair_target_state_unknown",ruleKey)
                end
                -- The construction preview is not a repair delta. Avoid
                -- treating an existing pillaged building as a new building.
                issue(r,"building_repair_restoration_unverified",ruleKey)
            elseif c.kind=="Building" or c.kind=="Wonder" then building(r,rules,s,c,row)
            elseif c.kind=="District" then district(r,rules,s,c,row)
            elseif c.kind=="Improvement" then improvement(r,rules,s,c,row)
            elseif c.kind=="Project" then project(r,rules,s,c,row)
            elseif c.kind=="Technology" or c.kind=="Civic" then unlocks(r,rules,c)
            elseif c.kind=="GreatPerson" then
                greatPersonCost(r,rules,s,c,row)
                -- Recruiting a person does not itself perform their unit action.
                -- Expose those abilities as potential, never realised yield.
                r.unlocks={}
                for _,action in ipairs(C.Rows(rules,"GreatPersonIndividualActionModifiers",
                    "GreatPersonIndividualType",ruleKey)) do
                    if action.ModifierId then
                        r.unlocks[#r.unlocks+1]={kind="GreatPersonAction",key=action.ModifierId,
                            status="potential_requires_activation"}
                        local actionDef=C.Row(rules,"Modifiers","ModifierId",action.ModifierId)
                        local actionType=actionDef and C.Row(rules,"DynamicModifiers",
                            "ModifierType",actionDef.ModifierType)
                        if actionType and (actionType.EffectType=="EFFECT_GRANT_BUILDING_IN_CITY_IGNORE"
                            or actionType.EffectType=="EFFECT_GRANT_PLAYER_SPECIFIC_TECH_BOOST_GREAT_PERSON") then
                            greatPersonDistrictAction(r,rules,s,row,action,actionType.EffectType)
                        end
                    else issue(r,"great_person_action_rule_missing",ruleKey) end
                end
                if #r.unlocks>0 then issue(r,"great_person_action_context_unresolved",ruleKey) end
            end
            if not repair and (c.kind=="District" or c.kind=="Building" or c.kind=="Wonder") then
                globalGovernorTitlePotential(r,rules,s,c)
            end
            if c.kind=="Policy" or c.kind=="Government" then replaceModifierRoot(r,rules,s,c,root[3],root[2]) end
            if c.kind=="Government" and (not s.player or s.player.government~=c.key) then
                local player=s.player or {}
                if player.policySlotsComplete~=true or type(player.policySlots)~="table" then
                    issue(r,"government_policy_slot_transition_unknown",c.key,"current_slots_incomplete")
                else
                    for _,slot in ipairs(player.policySlots) do
                        if type(slot.policy)=="string" then
                            -- A government change may displace an active card
                            -- as slot counts and types change. No successor
                            -- card layout is present in the candidate.
                            issue(r,"government_policy_slot_transition_unknown",c.key,
                                "active_policy_retention_unverified")
                            break
                        end
                    end
                end
            end
            local overlaps=(c.kind=="Building" or c.kind=="Wonder") and c.preview and c.preview.buildingYields and next(c.preview.buildingYields)
                or c.kind=="Improvement" and c.preview and c.preview.plotYieldsAfter
                or c.kind=="District" and c.preview and c.preview.adjacency and next(c.preview.adjacency)
            local governorReady,governorReason=true,nil
            if c.kind=="Governor" then
                governorReady,governorReason=governorPromotionReady(r,rules,c,row)
                if not governorReady then
                    issue(r,"governor_promotion_context_unresolved",ruleKey,governorReason)
                    for _,link in ipairs(C.Rows(rules,root[3],root[2],ruleKey)) do
                        local id=link.ModifierId or link.ModifierID
                        if id then
                            potential(r,"governor_promotion_modifier",root[3]..":"..ruleKey,
                                {modifierId=id,cityID=c.cityID,reason=governorReason},
                                "governor_promotion_effect_unsettled")
                        else issue(r,"governor_promotion_modifier_rule_missing",ruleKey) end
                    end
                end
            end
            if not repair and governorReady then
                if overlaps and c.preview.includesModifiers~=false and c.preview.includesModifiers~="false" then
                    issue(r,"preview_modifier_overlap_unresolved",c.kind,c.key)
                    -- Adjacency previews cannot contain flat district base yields.
                    -- Evaluate only that proven disjoint effect and retain an issue
                    -- for every other modifier on this chain.
                    if c.kind=="District" then
                        linkedModifiers(r,rules,s,root[3],root[2],ruleKey,
                            {EFFECT_ADJUST_DISTRICT_BASE_YIELD_CHANGE=true,EFFECT_ADJUST_UNIT_PRODUCTION=true})
                    elseif c.kind=="Building" or c.kind=="Wonder" then
                        -- A six-yield potential cannot contain a granted unit,
                        -- envoy, governor title or one-time yield grant.
                        linkedModifiers(r,rules,s,root[3],root[2],ruleKey,
                            {EFFECT_GRANT_UNIT_IN_CITY=true,EFFECT_GRANT_YIELD=true,
                             EFFECT_GRANT_INFLUENCE_TOKEN=true,EFFECT_ADJUST_PLAYER_GOVERNOR_POINTS=true,
                             EFFECT_ADD_PLAYER_FAVOR=true,EFFECT_ADJUST_UNIT_PRODUCTION=true})
                    end
                else linkedModifiers(r,rules,s,root[3],root[2],ruleKey) end
            end
            if c.kind=="Belief" then issue(r,"belief_city_and_follower_context_unresolved",c.key) end
        end
    elseif c.kind=="GovernorAppointment" then
        local governor=C.Row(rules,"Governors","GovernorType",c.key)
        if not governor then issue(r,"unknown_candidate",c.kind,c.key)
        else
            local base=c.parameters and c.parameters.basePromotion
            if not base then
                for _,set in ipairs(C.Rows(rules,"GovernorPromotionSets","GovernorType",c.key)) do
                    local promotion=C.Row(rules,"GovernorPromotions","GovernorPromotionType",set.GovernorPromotion)
                    if promotion and C.Flag(promotion.BaseAbility) then
                        if base and base~=set.GovernorPromotion then
                            base=nil;issue(r,"governor_base_promotion_ambiguous",c.key);break
                        end
                        base=set.GovernorPromotion
                    end
                end
            end
            if base then
                local linked=false
                for _,set in ipairs(C.Rows(rules,"GovernorPromotionSets","GovernorType",c.key)) do
                    if set.GovernorPromotion==base then linked=true;break end
                end
                local promotion=C.Row(rules,"GovernorPromotions","GovernorPromotionType",base)
                if not linked or not promotion or not C.Flag(promotion.BaseAbility) then
                    issue(r,"governor_base_promotion_invalid",c.key,base);base=nil
                end
            end
            if base then
                r.unlocks={{kind="GovernorBasePromotion",key=base,status="potential_after_establishment"}}
            else issue(r,"governor_base_promotion_unknown",c.key) end
            issue(r,"governor_assignment_and_establishment_unresolved",c.key)
        end
    elseif c.kind=="Population" then
        population(r,rules,s,c)
    elseif c.kind=="TradeRoute" then
        tradeRoute(r,rules,s,c)
    elseif c.kind=="FeatureRemoval" or c.kind=="ResourceHarvest" then
        local plot=r._plot
        local sourceTable=c.kind=="FeatureRemoval" and "Feature_Removes" or "Resource_Harvests"
        local sourceField=c.kind=="FeatureRemoval" and "FeatureType" or "ResourceType"
        local observed=plot and (c.kind=="FeatureRemoval" and plot.feature or plot.resource)
        if not plot or plot.visible~=true or type(observed)~="string" or observed~=c.key then
            issue(r,"harvest_plot_state_changed_or_hidden",c.kind,c.key)
        else
            local rows=C.Rows(rules,sourceTable,sourceField,c.key)
            if #rows==0 then
                issue(r,"harvest_rule_missing",sourceTable,c.key)
            else
                for _,row in ipairs(rows) do
                    local n=value(row,c.kind=="FeatureRemoval" and "Yield" or "Amount")
                    local prerequisite=row.PrereqTech
                    local known=prerequisite==nil and true
                        or s.knownTechs and s.knownTechs[prerequisite]
                    if known==nil then
                        issue(r,"harvest_prerequisite_unknown",sourceTable,prerequisite)
                    elseif known==false then
                        issue(r,"harvest_prerequisite_unmet",sourceTable,prerequisite)
                    elseif n and type(row.YieldType)=="string" then
                        potential(r,"base_one_time_yield",sourceTable..":"..c.key,
                            {yieldType=row.YieldType,amount=n,plotID=c.plotID},
                            "harvest_actual_yield_unverified")
                    else
                        issue(r,"harvest_rule_amount_unknown",sourceTable,c.key)
                    end
                end
            end
            local tileSource=c.kind=="FeatureRemoval" and "Feature_YieldChanges"
                or "Resource_YieldChanges"
            for _,row in ipairs(C.Rows(rules,tileSource,sourceField,c.key)) do
                local n=value(row,"YieldChange")
                if n and type(row.YieldType)=="string" then
                    potential(r,"removed_tile_base_yield_loss",tileSource..":"..c.key,
                        {yieldType=row.YieldType,amount=-n,plotID=c.plotID,
                         worked=plot.worked,cityID=plot.cityID},
                        "harvest_future_plot_yield_loss_unknown")
                else
                    issue(r,"harvest_tile_yield_rule_invalid",tileSource,c.key)
                end
            end
            if c.kind=="FeatureRemoval" and
                #C.Rows(rules,"Feature_AdjacentYields","FeatureType",c.key)>0 then
                issue(r,"harvest_adjacent_plot_yields_unknown",c.key)
            end
        end
        -- Rule rows are base amounts. Game speed, era, current modifiers and
        -- the consuming city are resolved by the engine at action time.
        -- Removing a feature/resource can also change worked tile yields.
        issue(r,"harvest_scaling_and_beneficiary_unknown",c.kind,c.key)
        issue(r,"harvest_future_plot_yield_loss_unknown",c.kind,c.key)
        if r.legality.status=="legal" then r.timing.completionTurns=0 end
    elseif c.kind=="Settlement" then
        local p=r._plot
        local water=settlementWater(r,rules,s,p)
        if p and p.visible and p.yields then
            for _,key in ipairs(C.YIELDS) do if C.Finite(p.yields[key]) then
                add(r,"metrics",key.."_PRE_SETTLEMENT_PLOT_YIELD",p.yields[key],"settlement_plot",nil,p.id)
            else issue(r,"settlement_yield_unknown",c.key,key) end end
        else issue(r,"settlement_plot_unavailable",c.key) end
        if r.legality.status~="illegal" then r.cityCenter=visibleTile(rules,s,p,c.plotID,true) end
        if r.cityCenter then
            foundingProjection(r,rules,s,p,water)
            issue(r,"settlement_center_dynamic_yields_unknown",c.key)
        else issue(r,"settlement_city_center_yield_transform_unknown",c.key) end
        if r.legality.status=="legal" then r.timing.completionTurns=0 end
        if not c.parameters or not integer(c.parameters.unitID) then issue(r,"settler_unit_consumption_unpriced",c.key) end
        issue(r,"settlement_city_projection_unresolved",c.key)
        if s.player and s.player.traits
            and s.player.traits.TRAIT_CIVILIZATION_MEDITERRANEAN_COLONIES==true then
            noncombatAbilityOpportunity(r,rules,"TraitModifiers","TraitType",
                "TRAIT_CIVILIZATION_MEDITERRANEAN_COLONIES",
                "TRAIT_MEDITERRANEAN_COLONIES_GRANT_SETTLERS_ABILITY",
                "ABILITY_MEDITERRANEAN_COLONIES","owned_civilization_trait")
        end
    elseif c.kind=="Envoy" then envoy(r,rules,s,c)
    else issue(r,"unsupported_candidate_kind",c.kind,c.key) end
    if GSVDirectRules then GSVDirectRules.Apply(rules,s,c,r,options,add) end
    if s.player and s.player.activeModifiersObserved and s.capabilities and s.capabilities.activeModifiersComplete~=true then
        issue(r,"active_modifiers_incomplete",c.kind)
    end
    if c.preview and c.preview.validation=="not_runtime_verified" then issue(r,"preview_not_runtime_verified",c.kind,c.key) end
    r._snapshot=nil;r._city=nil;r._plot=nil;r._plotID=nil
    if not r.coverage.complete then r.coverage.status="partial" end
    return r
end
return E
