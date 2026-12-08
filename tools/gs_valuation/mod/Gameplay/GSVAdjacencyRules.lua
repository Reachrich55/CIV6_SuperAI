-- Direct adjacency rows describe possible inputs, not an applied yield.
-- The engine's plot preview remains the only candidate total readout.
-- @supports-table District_Adjacencies
-- @supports-table Improvement_Adjacencies
-- @supports-table Adjacency_YieldChanges
GSVAdjacencyRules={}
local A,C=GSVAdjacencyRules,GSVCore

local columns={ID=true,Description=true,YieldType=true,YieldChange=true,
    TilesRequired=true,OtherDistrictAdjacent=true,AdjacentSeaResource=true,
    AdjacentTerrain=true,AdjacentFeature=true,AdjacentRiver=true,
    AdjacentWonder=true,AdjacentNaturalWonder=true,
    AdjacentImprovement=true,AdjacentDistrict=true,PrereqCivic=true,
    PrereqTech=true,ObsoleteCivic=true,ObsoleteTech=true,
    AdjacentResource=true,AdjacentResourceClass=true,Self=true}
local flags={"OtherDistrictAdjacent","AdjacentSeaResource","AdjacentRiver",
    "AdjacentWonder","AdjacentNaturalWonder","AdjacentResource","Self"}
local optionals={AdjacentTerrain="TERRAIN_",AdjacentFeature="FEATURE_",
    AdjacentImprovement="IMPROVEMENT_",AdjacentDistrict="DISTRICT_",
    PrereqCivic="CIVIC_",PrereqTech="TECH_",ObsoleteCivic="CIVIC_",
    ObsoleteTech="TECH_"}
local six={};for _,name in ipairs(C.YIELDS) do six[name]=true end

local function flag(value)
    return value==true or value==false or value==0 or value==1
end
local function identifier(value,prefix)
    return type(value)=="string" and value:sub(1,#prefix)==prefix
        and value:match("^[A-Z0-9_]+$")~=nil
end
local function valid(row)
    if type(row)~="table" then return false end
    for key,value in pairs(row) do
        local kind=type(value)
        if not columns[key] or kind~="string" and kind~="number" and kind~="boolean" then
            return false
        end
    end
    if type(row.ID)~="string" or row.ID==""
        or type(row.Description)~="string" or row.Description==""
        or not six[row.YieldType] or not C.Finite(row.YieldChange)
        or not C.Finite(row.TilesRequired) or row.TilesRequired~=math.floor(row.TilesRequired)
        or row.TilesRequired<1 or row.TilesRequired>6 then return false end
    for _,key in ipairs(flags) do if not flag(row[key]) then return false end end
    for key,prefix in pairs(optionals) do
        if row[key]~=nil and not identifier(row[key],prefix) then return false end
    end
    return row.AdjacentResourceClass=="NO_RESOURCECLASS"
        or identifier(row.AdjacentResourceClass,"RESOURCECLASS_")
end
function A.ValidateCandidate(rules,snapshot,candidate)
    if type(candidate)~="table" or candidate.kind~="District"
        and candidate.kind~="Improvement" then return nil end
    local function unknown(reason) return {status="unknown",reason=reason} end
    local district=candidate.kind=="District"
    local linkTable=district and "District_Adjacencies" or "Improvement_Adjacencies"
    local linkKey=district and "DistrictType" or "ImprovementType"
    if type(rules)~="table" or type(rules.Adjacency_YieldChanges)~="table"
        or type(rules[linkTable])~="table" then
        return unknown("adjacency_rule_tables_unavailable")
    end
    if type(snapshot)~="table" or type(snapshot.plots)~="table"
        or district and type(snapshot.cities)~="table" then
        return unknown("adjacency_candidate_state_unavailable")
    end
    local city=district and snapshot.cities[candidate.cityID]
    local plot=snapshot.plots[candidate.plotID]
    if not plot or plot.visible~=true
        or district and (not city or city.owner~=snapshot.playerID)
        or not district and plot.owner~=snapshot.playerID then
        return unknown("adjacency_candidate_context_unavailable")
    end
    local linked,seenLink={},{}
    for _,link in ipairs(rules[linkTable]) do
        if type(link)~="table" then return unknown("adjacency_link_invalid") end
        if link[linkKey]==candidate.key then
            if type(link.YieldChangeId)~="string" or link.YieldChangeId=="" then
                return unknown("adjacency_link_invalid")
            end
            if seenLink[link.YieldChangeId] then return unknown("adjacency_link_duplicate") end
            seenLink[link.YieldChangeId]=true
            for key in pairs(link) do
                if key~=linkKey and key~="YieldChangeId" then
                    return unknown("adjacency_link_invalid")
                end
            end
            linked[#linked+1]=link.YieldChangeId
            if #linked>256 then return unknown("adjacency_link_limit_exceeded") end
        end
    end
    if #linked==0 then return nil end
    local indexed={}
    for _,row in ipairs(rules.Adjacency_YieldChanges) do
        if type(row)~="table" or type(row.ID)~="string" or indexed[row.ID] then
            return unknown("adjacency_rule_identity_invalid")
        end
        indexed[row.ID]=row
    end
    local components={}
    local preview=candidate.preview and candidate.preview[
        district and "adjacency" or "plotYieldsAfter"]
    local missingPreview=false
    for _,id in ipairs(linked) do
        local row=indexed[id]
        if not valid(row) then return unknown("adjacency_rule_row_invalid") end
        local present=type(preview)=="table" and C.Finite(preview[row.YieldType])
        if not present then missingPreview=true end
        local rule={kind="direct_adjacency_rule",source="Adjacency_YieldChanges:"..id,
            status="static_rule_applicability_unresolved",cityID=candidate.cityID,
            plotID=candidate.plotID,linkSource=linkTable,
            yieldType=row.YieldType,yieldChange=row.YieldChange,
            tilesRequired=row.TilesRequired,previewChannelObserved=present,
            previewChannelKind=district and "district_adjacency_total"
                or "post_action_plot_total"}
        rule[linkKey:sub(1,1):lower()..linkKey:sub(2)]=candidate.key
        for _,key in ipairs(flags) do rule[key]=row[key] end
        for key in pairs(optionals) do if row[key]~=nil then rule[key]=row[key] end end
        rule.AdjacentResourceClass=row.AdjacentResourceClass
        components[#components+1]=rule
    end
    return {status="static_rule_potentials",components=components,
        reason=missingPreview and (district and "adjacency_preview_channel_unknown"
            or "improvement_adjacency_post_action_yield_unknown")
            or "adjacency_rule_applicability_and_stacking_unverified"}
end
