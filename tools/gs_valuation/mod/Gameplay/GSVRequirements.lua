-- Three-valued conditions: missing evidence never becomes false or zero.
GSVRequirements={}
local Q,C=GSVRequirements,GSVCore
local handlers={}
Q.Handlers=handlers
local function boolField(t,key) if t and t[key]~=nil then return C.Flag(t[key]) end end
local function has(t,key) if t and key and t[key]~=nil then return C.Flag(t[key]) end end
local function replacementPresence(rules,owned,key,tableName,baseField,uniqueField)
    if not key then return nil end
    local held=has(owned,key)
    if held==true then return true end
    if not rules then return nil end
    local unknown=held==nil
    for _,row in ipairs(C.Rows(rules,tableName,baseField,key)) do
        local unique=has(owned,row[uniqueField])
        if unique==true then return true end
        if unique==nil then unknown=true end
    end
    if not unknown then return false end
end
local function minimum(n,a)
    local low=tonumber(a.Amount or a.MinimumAmount or a.MinAmount or a.MinRange or a.MinimumTokens)
    if n~=nil and low~=nil then return n>=low end
end
local function field(p,k,value) if p and p[k]~=nil then return p[k]==value end end
local function visibleNeighbors(x,predicate)
    local plot,plots=x.plot,x.snapshot and x.snapshot.plots
    if not plot or type(plot.neighbors)~="table" or type(plots)~="table" then return nil end
    local unknown=false
    for _,id in ipairs(plot.neighbors) do
        local neighbor=plots[id]
        if not neighbor or neighbor.visible~=true then unknown=true
        else
            local matched=predicate(neighbor)
            if matched==true then return true end
            if matched==nil then unknown=true end
        end
    end
    if not unknown then return false end
end
local function nearbyDistances(x,maxRange)
    local source,plots=x.plot,x.snapshot and x.snapshot.plots
    if not source or source.visible~=true or type(source.neighbors)~="table"
        or type(plots)~="table" or #source.neighbors>6 then return nil end
    local distances,queue={},{{plot=source,distance=0}}
    if source.id~=nil then distances[source.id]=0 end
    local head=1
    while head<=#queue do
        local current=queue[head];head=head+1
        if current.distance<maxRange and type(current.plot.neighbors)=="table"
            and #current.plot.neighbors<=6 then
            for _,id in ipairs(current.plot.neighbors) do
                if distances[id]==nil then
                    local distance=current.distance+1
                    distances[id]=distance
                    local plot=plots[id]
                    if plot and plot.visible==true then
                        queue[#queue+1]={plot=plot,distance=distance}
                        if #queue>512 then return nil end
                    end
                end
            end
        end
    end
    return distances
end
local function ownedBuildingNearby(x,key,minRange,maxRange,distances)
    local cities=x.snapshot and x.snapshot.cities
    local plots=x.snapshot and x.snapshot.plots
    if type(cities)~="table" or type(plots)~="table" or not key or not distances then return nil end
    for _,city in pairs(cities) do
        if city.owner==x.snapshot.playerID and city.buildings and C.Flag(city.buildings[key])
            and city.buildingPillaged and city.buildingPillaged[key]==false then
            local id=city.buildingLocations and city.buildingLocations[key]
            local distance=id and distances[id]
            local plot=id and plots[id]
            if distance and distance>=minRange and distance<=maxRange and plot
                and plot.visible==true and plot.owner==x.snapshot.playerID then return true end
        end
    end
end
local function cityFeatureCount(x,feature)
    if not x.city or not x.snapshot or not x.snapshot.plots or not feature then return nil end
    local count=0
    for _,plot in pairs(x.snapshot.plots) do
        if plot.visible==true and plot.owner==x.snapshot.playerID and plot.cityID==x.city.id
            and plot.feature==feature then count=count+1 end
    end
    return count
end
local function eraAtLeast(rules,current,minimumEra)
    if not rules or not current or not minimumEra then return nil end
    local now=C.Row(rules,"Eras","EraType",current)
    local required=C.Row(rules,"Eras","EraType",minimumEra)
    local a=now and tonumber(now.ChronologyIndex)
    local b=required and tonumber(required.ChronologyIndex)
    if a and b then return a>=b end
end
local function foundedReligion(rules,value)
    if type(value)=="number" then
        if value<0 then return false end
        local row=rules and C.Row(rules,"Religions","Index",value)
        if row and row.ReligionType then return row.ReligionType~="RELIGION_PANTHEON" end
    elseif type(value)=="string" then
        if value=="" then return false end
        return value~="RELIGION_PANTHEON"
    end
end
local officialDifficultyOrder={"DIFFICULTY_SETTLER","DIFFICULTY_CHIEFTAIN",
    "DIFFICULTY_WARLORD","DIFFICULTY_PRINCE","DIFFICULTY_KING",
    "DIFFICULTY_EMPEROR","DIFFICULTY_IMMORTAL","DIFFICULTY_DEITY"}
local function officialDifficultyRank(rules,key)
    if type(key)~="string" or type(rules)~="table" or type(rules.Difficulties)~="table" then return nil end
    local found
    for rank,difficulty in ipairs(officialDifficultyOrder) do
        local row=C.Row(rules,"Difficulties","DifficultyType",difficulty)
        local index=row and tonumber(row.Index)
        -- The current GS GameInfo table uses this exact official order. A
        -- changed or incomplete modded table must not inherit that ranking.
        if not C.Finite(index) or index~=rank-1 then return nil end
        if key==difficulty then found=rank end
    end
    return found
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_TECHNOLOGY
handlers.REQUIREMENT_PLAYER_HAS_TECHNOLOGY=function(x,a) return has(x.snapshot.knownTechs,a.TechnologyType) end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_CIVIC
handlers.REQUIREMENT_PLAYER_HAS_CIVIC=function(x,a) return has(x.snapshot.knownCivics,a.CivicType) end
-- @supports-requirement REQUIREMENT_CITY_HAS_BUILDING
handlers.REQUIREMENT_CITY_HAS_BUILDING=function(x,a)
    local held=x.city and replacementPresence(x.rules,x.city.buildings,a.BuildingType,
        "BuildingReplaces","ReplacesBuildingType","CivUniqueBuildingType")
    if held==false and x.city.buildingsComplete~=true then return nil end
    return held
end
-- @supports-requirement REQUIREMENT_CITY_HAS_DISTRICT
handlers.REQUIREMENT_CITY_HAS_DISTRICT=function(x,a)
    local held=x.city and replacementPresence(x.rules,x.city.districts,a.DistrictType,
        "DistrictReplaces","ReplacesDistrictType","CivUniqueDistrictType")
    if held==false and x.city.districtsComplete~=true then return nil end
    return held
end
-- @supports-requirement REQUIREMENT_CITY_HAS_X_POPULATION
handlers.REQUIREMENT_CITY_HAS_X_POPULATION=function(x,a) return minimum(x.city and x.city.population,a) end
-- @supports-requirement REQUIREMENT_CITY_IS_CAPITAL
handlers.REQUIREMENT_CITY_IS_CAPITAL=function(x) return boolField(x.city,"isCapital") end
-- @supports-requirement REQUIREMENT_CITY_IS_POWERED
handlers.REQUIREMENT_CITY_IS_POWERED=function(x) return boolField(x.city,"powered") end
-- @supports-requirement REQUIREMENT_CITY_IS_ORIGINAL_OWNER
handlers.REQUIREMENT_CITY_IS_ORIGINAL_OWNER=function(x)
    if x.city and x.city.originalOwner~=nil then return x.city.originalOwner==x.city.owner end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_FULL_LOYALTY
handlers.REQUIREMENT_CITY_HAS_FULL_LOYALTY=function(x)
    local loyalty=x.city and x.city.loyalty
    if type(loyalty)=="number" then return loyalty>=100 end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_NATIONAL_PARK
handlers.REQUIREMENT_CITY_HAS_NATIONAL_PARK=function(x) return boolField(x.city,"hasNationalPark") end
-- @supports-requirement REQUIREMENT_CITY_HAS_GARRISON_UNIT
handlers.REQUIREMENT_CITY_HAS_GARRISON_UNIT=function(x) return boolField(x.city,"hasGarrisonUnit") end
-- @supports-requirement REQUIREMENT_CITY_IS_OWNER_CAPITAL_CONTINENT
handlers.REQUIREMENT_CITY_IS_OWNER_CAPITAL_CONTINENT=function(x)
    local city=x.city
    local player=x.snapshot and x.snapshot.player
    if city and player and city.continent~=nil and player.capitalContinent~=nil then
        return city.continent==player.capitalContinent
    end
end
-- @supports-requirement REQUIREMENT_CITY_FOLLOWS_RELIGION
handlers.REQUIREMENT_CITY_FOLLOWS_RELIGION=function(x)
    local religion=x.city and x.city.majorityReligion
    if type(religion)=="number" then
        if religion<0 then return false end
        local row=x.rules and C.Row(x.rules,"Religions","Index",religion)
        if row and row.ReligionType then return row.ReligionType~="RELIGION_PANTHEON" end
    end
    if type(religion)=="string" then
        if religion=="" then return false end
        return religion~="RELIGION_PANTHEON"
    end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_X_FEATURE_TYPE
handlers.REQUIREMENT_CITY_HAS_X_FEATURE_TYPE=function(x,a)
    local count=cityFeatureCount(x,a.FeatureType)
    local needed=tonumber(a.Amount)
    if count==nil or needed==nil then return nil end
    if count>=needed then return true end
    if x.snapshot.capabilities and x.snapshot.capabilities.allOwnedPlotsVisible==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_FEATURE
handlers.REQUIREMENT_CITY_HAS_FEATURE=function(x,a)
    local count=cityFeatureCount(x,a.FeatureType)
    if count==nil then return nil end
    if count>0 then return true end
    if x.snapshot.capabilities and x.snapshot.capabilities.allOwnedPlotsVisible==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_X_SPECIALTY_DISTRICTS
handlers.REQUIREMENT_CITY_HAS_X_SPECIALTY_DISTRICTS=function(x,a) return minimum(x.city and x.city.specialtyDistrictCount,a) end
-- @supports-requirement REQUIREMENT_CITY_HAS_NUM_SPECIALTY_DISTRICTS
handlers.REQUIREMENT_CITY_HAS_NUM_SPECIALTY_DISTRICTS=function(x,a)
    return minimum(x.city and x.city.specialtyDistrictCount,{Amount=a.NumSpecialtyDistricts or a.Amount})
end
-- @supports-requirement REQUIREMENT_CITY_HAS_GOVERNOR
handlers.REQUIREMENT_CITY_HAS_GOVERNOR=function(x)
    local governor=x.city and x.city.governor
    if governor~=nil then return governor~=false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_SPECIFIC_GOVERNOR_PROMOTION_TYPE
handlers.REQUIREMENT_CITY_HAS_SPECIFIC_GOVERNOR_PROMOTION_TYPE=function(x,a)
    local governor=x.city and x.city.governor
    if governor==false then return false end
    if type(governor)=="table" then
        if a.Established~=nil then
            -- The official renewable-energy rule explicitly requires an
            -- established governor. Unknown establishment stays unknown.
            if a.Established~="1" and a.Established~=1 then return nil end
            if governor.established==false or governor.established==0 then return false end
            if governor.established~=true and governor.established~=1 then return nil end
        end
        return has(governor.promotions,a.GovernorPromotionType)
    end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_GOVERNOR_WITH_X_TITLES
handlers.REQUIREMENT_CITY_HAS_GOVERNOR_WITH_X_TITLES=function(x,a)
    local governor=x.city and x.city.governor
    if governor==false then return false end
    if type(governor)~="table" then return nil end
    if tonumber(a.Established)==1 then
        if governor.established==false then return false end
        if governor.established==nil then return nil end
    end
    local needed=tonumber(a.Amount)
    if not needed or type(governor.promotions)~="table" then return nil end
    local count=0
    for _,held in pairs(governor.promotions) do if C.Flag(held) then count=count+1 end end
    if count>=needed then return true end
    if x.city.governorPromotionsComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_GOVERNMENT_BUILDING_TIER
handlers.REQUIREMENT_CITY_HAS_GOVERNMENT_BUILDING_TIER=function(x,a)
    local city,rules=x.city,x.rules
    if not city or not rules or type(rules.Buildings)~="table" or not a.GovernmentBuildingTier then return nil end
    local found,unknown=false,false
    for _,row in ipairs(rules.Buildings) do
        if row.GovernmentTierRequirement==a.GovernmentBuildingTier then
            found=true
            local held=replacementPresence(rules,city.buildings,row.BuildingType,
                "BuildingReplaces","ReplacesBuildingType","CivUniqueBuildingType")
            if held==true then return true end
            if held==nil then unknown=true end
        end
    end
    if not found then return nil end
    if not unknown and city.buildingsComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_ANY_WONDER
handlers.REQUIREMENT_CITY_HAS_ANY_WONDER=function(x)
    local city,rules=x.city,x.rules
    if not city or not rules or type(rules.Buildings)~="table" then return nil end
    local found,unknown=false,false
    for _,row in ipairs(rules.Buildings) do
        if C.Flag(row.IsWonder) then
            found=true
            local held=has(city.buildings,row.BuildingType)
            if held==true then return true end
            if held==nil then unknown=true end
        end
    end
    if found and not unknown and city.buildingsComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_HAS_HIGH_ADJACENCY_DISTRICT
handlers.REQUIREMENT_CITY_HAS_HIGH_ADJACENCY_DISTRICT=function(x,a)
    local city=x.city
    local needed=tonumber(a.Amount)
    if not city or not needed or not a.DistrictType or not a.YieldType then return nil end
    local held=replacementPresence(x.rules,city.districts,a.DistrictType,
        "DistrictReplaces","ReplacesDistrictType","CivUniqueDistrictType")
    if held==false and city.districtsComplete==true then return false end
    for _,district in ipairs(city.districtInstances or {}) do
        local same=district.key==a.DistrictType
        if not same and x.rules then
            local replacement=C.Row(x.rules,"DistrictReplaces","CivUniqueDistrictType",district.key)
            same=replacement and replacement.ReplacesDistrictType==a.DistrictType
        end
        if same and C.Flag(district.complete) and district.pillaged==false then
            local value=district.adjacency and district.adjacency[a.YieldType]
            if type(value)=="number" and value>=needed then return true end
        end
    end
    -- Adjacency may include active multipliers. A lower observed value does
    -- not prove the engine's requirement test would be false in a branch.
end
-- @supports-requirement REQUIREMENT_PLAYER_IS_AT_PEACE
handlers.REQUIREMENT_PLAYER_IS_AT_PEACE=function(x) return boolField(x.snapshot.player,"atPeace") end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_PANTHEON
handlers.REQUIREMENT_PLAYER_HAS_PANTHEON=function(x)
    if x.snapshot.player.pantheon~=nil then return x.snapshot.player.pantheon~=false and x.snapshot.player.pantheon~=-1 end
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_GOLDEN_AGE
handlers.REQUIREMENT_PLAYER_HAS_GOLDEN_AGE=function(x) return boolField(x.snapshot.player,"isGoldenAge") end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_DARK_AGE
handlers.REQUIREMENT_PLAYER_HAS_DARK_AGE=function(x) return boolField(x.snapshot.player,"isDarkAge") end
-- @supports-requirement REQUIREMENT_GAME_ERA_IS
handlers.REQUIREMENT_GAME_ERA_IS=function(x,a) return field(x.snapshot,"gameEra",a.EraType) end
-- @supports-requirement REQUIREMENT_GAME_ERA_ATLEAST_EXPANSION
handlers.REQUIREMENT_GAME_ERA_ATLEAST_EXPANSION=function(x,a)
    return eraAtLeast(x.rules,x.snapshot.gameEra,a.EraType)
end
-- @supports-requirement REQUIREMENT_PLAYER_ERA_AT_LEAST
handlers.REQUIREMENT_PLAYER_ERA_AT_LEAST=function(x,a)
    return eraAtLeast(x.rules,x.snapshot.player and x.snapshot.player.currentEra,a.EraType)
end
-- @supports-requirement REQUIREMENT_PLAYER_IS_HUMAN
handlers.REQUIREMENT_PLAYER_IS_HUMAN=function(x) return boolField(x.snapshot.player,"isHuman") end
-- @supports-requirement REQUIREMENT_PLAYER_HANDICAP_AT_OR_ABOVE
handlers.REQUIREMENT_PLAYER_HANDICAP_AT_OR_ABOVE=function(x,a)
    local current=x.snapshot and x.snapshot.player and x.snapshot.player.difficulty
    local have=officialDifficultyRank(x.rules,current)
    local need=officialDifficultyRank(x.rules,a.Handicap)
    if have and need then return have>=need end
end
-- @supports-requirement REQUIREMENT_PLAYER_IS_MINOR
handlers.REQUIREMENT_PLAYER_IS_MINOR=function(x) return boolField(x.snapshot.player,"isMinor") end
-- @supports-requirement REQUIREMENT_PLAYER_IS_AT_PEACE_WITH_ALL_MAJORS
handlers.REQUIREMENT_PLAYER_IS_AT_PEACE_WITH_ALL_MAJORS=function(x)
    return boolField(x.snapshot.player,"isAtPeaceWithAllMajors")
end
-- @supports-requirement REQUIREMENT_PLAYER_ON_NON_HOME_CONTINENT
handlers.REQUIREMENT_PLAYER_ON_NON_HOME_CONTINENT=function(x)
    local player=x.snapshot and x.snapshot.player
    local continent=(x.plot and x.plot.continent) or (x.city and x.city.continent)
    if player and player.homeContinent~=nil and continent~=nil then
        return continent~=player.homeContinent
    end
end
-- @supports-requirement REQUIREMENT_FOUNDED_NO_RELIGION
handlers.REQUIREMENT_FOUNDED_NO_RELIGION=function(x)
    local founded=foundedReligion(x.rules,x.snapshot.player and x.snapshot.player.religion)
    if founded~=nil then return not founded end
end
-- @supports-requirement REQUIREMENT_PLAYER_IS_RELIGION_FOUNDER
handlers.REQUIREMENT_PLAYER_IS_RELIGION_FOUNDER=function(x)
    return foundedReligion(x.rules,x.snapshot.player and x.snapshot.player.religion)
end
-- @supports-requirement REQUIREMENT_PLAYER_FOUNDED_OUR_RELIGION
handlers.REQUIREMENT_PLAYER_FOUNDED_OUR_RELIGION=function(x)
    return foundedReligion(x.rules,x.snapshot and x.snapshot.player
        and x.snapshot.player.religion)
end
-- @supports-requirement REQUIREMENT_PLAYER_FOUNDED_RELIGION_WITH_BELIEF
handlers.REQUIREMENT_PLAYER_FOUNDED_RELIGION_WITH_BELIEF=function(x,a)
    if type(a.BeliefType)~="string" or a.BeliefType=="" then return nil end
    local player=x.snapshot and x.snapshot.player
    local founded=foundedReligion(x.rules,player and player.religion)
    if founded==false then return false end
    if founded~=true then return nil end
    -- Current UI snapshots do not enumerate beliefs of the founded religion.
    -- The pantheon field is not evidence for this requirement. A later reader
    -- may provide a player-visible, explicitly complete religionBeliefs map.
    local beliefs=player and player.religionBeliefs
    if type(beliefs)~="table" then return nil end
    if has(beliefs,a.BeliefType)==true then return true end
    if player.religionBeliefsComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_PLAYER_OWNS_OBJECT
handlers.REQUIREMENT_PLAYER_OWNS_OBJECT=function(x)
    local snapshot=x.snapshot
    if not snapshot or not C.Finite(snapshot.playerID) then return nil end
    if x.city then
        if C.Finite(x.city.owner) then return x.city.owner==snapshot.playerID end
        return nil
    end
    local plot=x.plot
    if plot and plot.visible==true and C.Finite(plot.owner) then
        return plot.owner==snapshot.playerID
    end
end
-- @supports-requirement REQUIREMENT_COLLECTION_COUNT_ATLEAST
handlers.REQUIREMENT_COLLECTION_COUNT_ATLEAST=function(x,a)
    if a.CollectionType~="COLLECTION_PLAYER_CAPITAL_CITY" then return nil end
    local needed=tonumber(a.Count)
    local cities=x.snapshot and x.snapshot.cities
    if not needed or type(cities)~="table" then return nil end
    local count,unknown=0,false
    for _,city in pairs(cities) do
        if city.isCapital==true then count=count+1
        elseif city.isCapital==nil then unknown=true end
    end
    if count>=needed then return true end
    if not unknown and x.snapshot.capabilities and x.snapshot.capabilities.ownCitiesComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_FOLLOWS_PANTHEON
handlers.REQUIREMENT_CITY_FOLLOWS_PANTHEON=function(x) return boolField(x.city,"followsPantheon") end
-- @supports-requirement REQUIREMENT_PLAYER_IS_SUZERAIN
handlers.REQUIREMENT_PLAYER_IS_SUZERAIN=function(x) return boolField(x,"suzerain") end
-- @supports-requirement REQUIREMENT_PLAYER_IS_SUZERAIN_BONUS_ENABLED
handlers.REQUIREMENT_PLAYER_IS_SUZERAIN_BONUS_ENABLED=function(x) return boolField(x,"suzerainBonusEnabled") end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_GIVEN_INFLUENCE_TOKENS
handlers.REQUIREMENT_PLAYER_HAS_GIVEN_INFLUENCE_TOKENS=function(x,a) return minimum(x.tokens,a) end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_AT_LEAST_NUMBER_CITIES
handlers.REQUIREMENT_PLAYER_HAS_AT_LEAST_NUMBER_CITIES=function(x,a)
    local low=tonumber(a.Amount or a.MinimumAmount)
    local cities=x.snapshot and x.snapshot.cities
    if not cities or not low then return nil end
    local count=0;for _ in pairs(cities) do count=count+1 end
    if count>=low then return true end
    -- A partial city enumeration must not make the condition falsely fail.
    if x.snapshot.capabilities and x.snapshot.capabilities.ownCitiesComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_DISTRICT
handlers.REQUIREMENT_PLAYER_HAS_DISTRICT=function(x,a)
    if not a.DistrictType then return nil end
    local cities=x.snapshot and x.snapshot.cities
    if not cities then return nil end
    local unknown=false
    for _,city in pairs(cities) do
        local held=replacementPresence(x.rules,city.districts,a.DistrictType,
            "DistrictReplaces","ReplacesDistrictType","CivUniqueDistrictType")
        if held==true then return true end
        if held==nil then unknown=true end
        if city.districtsComplete~=true then unknown=true end
    end
    if not unknown and x.snapshot.capabilities and x.snapshot.capabilities.ownCitiesComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_RESOURCE_VISIBILITY
handlers.REQUIREMENT_PLAYER_HAS_RESOURCE_VISIBILITY=function(x,a)
    local resources=x.snapshot and x.snapshot.player and x.snapshot.player.resources
    if resources and a.ResourceType and resources[a.ResourceType]~=nil then return true end
    -- The amount getter may be absent even for a visible zero-stock resource.
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_RESOURCE_IMPROVED
handlers.REQUIREMENT_PLAYER_HAS_RESOURCE_IMPROVED=function(x,a)
    local plots=x.snapshot and x.snapshot.plots
    if type(plots)~="table" or not a.ResourceType then return nil end
    for _,plot in pairs(plots) do
        if plot.visible==true and plot.owner==x.snapshot.playerID and plot.resource==a.ResourceType
            and type(plot.improvement)=="string" and plot.improvementPillaged==false then return true end
    end
    -- Unseen owned plots and undiscovered resources share the same nil value;
    -- absence cannot be proved from this player-visible snapshot.
end
-- @supports-requirement REQUIREMENT_MAP_HAS_FEATURE
handlers.REQUIREMENT_MAP_HAS_FEATURE=function(x,a)
    local plots=x.snapshot and x.snapshot.plots
    if type(plots)~="table" or not a.FeatureType then return nil end
    for _,plot in pairs(plots) do
        if plot.visible==true and plot.feature==a.FeatureType then return true end
    end
    if x.snapshot.capabilities and x.snapshot.capabilities.allMapPlotsVisible==true then return false end
end
-- @supports-requirement REQUIREMENT_CITY_OCCUPIED
handlers.REQUIREMENT_CITY_OCCUPIED=function(x,a)
    if a.OnlyOwnersCity~=nil and tonumber(a.OnlyOwnersCity)~=0 then return nil end
    return boolField(x.city,"isOccupied")
end
-- @supports-requirement REQUIREMENT_DISTRICT_TYPE_MATCHES
handlers.REQUIREMENT_DISTRICT_TYPE_MATCHES=function(x,a)
    local d=x.district or (x.plot and x.plot.district)
    if d~=nil then
        if d==a.DistrictType then return true end
        local r=C.Row(x.rules,"DistrictReplaces","CivUniqueDistrictType",d)
        return r~=nil and r.ReplacesDistrictType==a.DistrictType
    end
end
-- @supports-requirement REQUIREMENT_PLOT_DISTRICT_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_DISTRICT_TYPE_MATCHES=handlers.REQUIREMENT_DISTRICT_TYPE_MATCHES
-- @supports-requirement REQUIREMENT_PLOT_TERRAIN_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_TERRAIN_TYPE_MATCHES=function(x,a) return field(x.plot,"terrain",a.TerrainType) end
-- @supports-requirement REQUIREMENT_PLOT_FEATURE_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_FEATURE_TYPE_MATCHES=function(x,a) return field(x.plot,"feature",a.FeatureType) end
-- @supports-requirement REQUIREMENT_PLOT_IMPROVEMENT_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_IMPROVEMENT_TYPE_MATCHES=function(x,a) return field(x.plot,"improvement",a.ImprovementType) end
-- @supports-requirement REQUIREMENT_PLOT_RESOURCE_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_RESOURCE_TYPE_MATCHES=function(x,a) return field(x.plot,"resource",a.ResourceType) end
-- @supports-requirement REQUIREMENT_PLOT_HAS_ANY_FEATURE
handlers.REQUIREMENT_PLOT_HAS_ANY_FEATURE=function(x)
    if x.plot and x.plot.feature~=nil then return x.plot.feature~=false end
end
-- @supports-requirement REQUIREMENT_PLOT_IS_LAKE
handlers.REQUIREMENT_PLOT_IS_LAKE=function(x) return boolField(x.plot,"lake") end
-- @supports-requirement REQUIREMENT_PLOT_IS_FRESH_WATER
handlers.REQUIREMENT_PLOT_IS_FRESH_WATER=function(x) return boolField(x.plot,"freshWater") end
-- @supports-requirement REQUIREMENT_PLOT_IS_COAST
handlers.REQUIREMENT_PLOT_IS_COAST=function(x)
    return field(x.plot,"terrain","TERRAIN_COAST")
end
-- @supports-requirement REQUIREMENT_PLOT_IS_IMPASSABLE
handlers.REQUIREMENT_PLOT_IS_IMPASSABLE=function(x) return boolField(x.plot,"isImpassable") end
-- @supports-requirement REQUIREMENT_PLOT_IS_OWNER_CAPITAL_CONTINENT
handlers.REQUIREMENT_PLOT_IS_OWNER_CAPITAL_CONTINENT=function(x)
    local plot=x.plot
    local player=x.snapshot and x.snapshot.player
    if plot and player and plot.continent~=nil and player.capitalContinent~=nil then
        return plot.continent==player.capitalContinent
    end
end
-- @supports-requirement REQUIREMENT_PLOT_IS_COASTAL_LAND
handlers.REQUIREMENT_PLOT_IS_COASTAL_LAND=function(x)
    local water=boolField(x.plot,"isWater")
    if water==true then return false end
    if water==false then return handlers.REQUIREMENT_PLOT_ADJACENT_TO_COAST(x) end
end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TO_LAKE
handlers.REQUIREMENT_PLOT_ADJACENT_TO_LAKE=function(x)
    return visibleNeighbors(x,function(plot) return boolField(plot,"lake") end)
end
-- @supports-requirement REQUIREMENT_PLOT_IS_MOUNTAIN
handlers.REQUIREMENT_PLOT_IS_MOUNTAIN=function(x)
    local v=boolField(x.plot,"mountain")
    if v~=nil then return v end
    return boolField(x.plot,"isMountain")
end
-- @supports-requirement REQUIREMENT_PLOT_RESOURCE_CLASS_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_RESOURCE_CLASS_TYPE_MATCHES=function(x,a)
    if not x.plot or x.plot.resource==nil then return nil end
    local r=C.Row(x.rules,"Resources","ResourceType",x.plot.resource)
    return r~=nil and r.ResourceClassType==a.ResourceClassType
end
-- @supports-requirement REQUIREMENT_PLOT_IMPROVED_RESOURCE_CLASS_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_IMPROVED_RESOURCE_CLASS_TYPE_MATCHES=function(x,a)
    local plot=x.plot
    if not plot or not a.ResourceClassType then return nil end
    if plot.improvement==false then return false end
    if type(plot.improvement)~="string" or plot.improvementPillaged~=false or plot.resource==nil then return nil end
    if plot.resource==false then return false end
    local resource=x.rules and C.Row(x.rules,"Resources","ResourceType",plot.resource)
    if resource and resource.ResourceClassType then return resource.ResourceClassType==a.ResourceClassType end
end
-- @supports-requirement REQUIREMENT_PLOT_RESOURCE_VISIBLE
handlers.REQUIREMENT_PLOT_RESOURCE_VISIBLE=function(x)
    if x.plot and type(x.plot.resource)=="string" then return true end
    -- Nil means both no resource and an undiscovered one in the UI adapter.
end
-- @supports-requirement REQUIREMENT_PLOT_FEATURE_TAG_MATCHES
handlers.REQUIREMENT_PLOT_FEATURE_TAG_MATCHES=function(x,a)
    local feature=x.plot and x.plot.feature
    if feature==false then return false end
    if type(feature)~="string" or not x.rules or type(x.rules.TypeTags)~="table" or not a.Tag then return nil end
    for _,row in ipairs(x.rules.TypeTags) do
        if row.Type==feature and row.Tag==a.Tag then return true end
    end
    return false
end
-- @supports-requirement REQUIREMENT_PLOT_TERRAIN_CLASS_MATCHES
handlers.REQUIREMENT_PLOT_TERRAIN_CLASS_MATCHES=function(x,a)
    local terrain=x.plot and x.plot.terrain
    local rows=x.rules and x.rules.TerrainClass_Terrains
    if type(terrain)~="string" or type(rows)~="table" or not a.TerrainClass then return nil end
    local knownClass=false
    for _,row in ipairs(rows) do
        if row.TerrainClassType==a.TerrainClass then
            knownClass=true
            if row.TerrainType==terrain then return true end
        end
    end
    if knownClass then return false end
end
-- @supports-requirement REQUIREMENT_PLOT_HAS_ANY_RESOURCE
handlers.REQUIREMENT_PLOT_HAS_ANY_RESOURCE=function(x)
    if x.plot and x.plot.resource~=nil then return x.plot.resource~=false end
end
-- @supports-requirement REQUIREMENT_PLOT_HAS_RESOURCE
handlers.REQUIREMENT_PLOT_HAS_RESOURCE=handlers.REQUIREMENT_PLOT_HAS_ANY_RESOURCE
-- @supports-requirement REQUIREMENT_PLOT_HAS_ANY_IMPROVEMENT
handlers.REQUIREMENT_PLOT_HAS_ANY_IMPROVEMENT=function(x)
    if x.plot and x.plot.improvement~=nil then return x.plot.improvement~=false end
end
-- @supports-requirement REQUIREMENT_PLOT_IS_HILLS
handlers.REQUIREMENT_PLOT_IS_HILLS=function(x) return boolField(x.plot,"isHills") end
-- @supports-requirement REQUIREMENT_PLOT_IS_WATER
handlers.REQUIREMENT_PLOT_IS_WATER=function(x) return boolField(x.plot,"isWater") end
-- @supports-requirement REQUIREMENT_PLOT_IS_RIVER
handlers.REQUIREMENT_PLOT_IS_RIVER=function(x) return boolField(x.plot,"isRiver") end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TO_COAST
handlers.REQUIREMENT_PLOT_ADJACENT_TO_COAST=function(x)
    return visibleNeighbors(x,function(plot) return field(plot,"terrain","TERRAIN_COAST") end)
end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TO_OWNER
handlers.REQUIREMENT_PLOT_ADJACENT_TO_OWNER=function(x,a)
    -- The official requirement also accepts distance arguments (for example
    -- Serasker's ten-plot combat radius). Without a matching distance model,
    -- only a witnessed adjacent owner plot is a safe positive.
    if not x.plot or x.plot.visible~=true or a.MinDistance~=nil or a.MaxDistance~=nil then return nil end
    local playerID=x.snapshot and x.snapshot.playerID
    if playerID==nil then return nil end
    local adjacent=visibleNeighbors(x,function(plot) return field(plot,"owner",playerID) end)
    if adjacent==true then return true end
end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TO_RIVER
handlers.REQUIREMENT_PLOT_ADJACENT_TO_RIVER=function(x)
    -- IsRiver is the official visible plot's river-edge read. No river edge on
    -- this plot does not prove the broader engine adjacency predicate false.
    if x.plot and x.plot.visible==true and C.Flag(x.plot.isRiver) then return true end
end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TO_WONDER
handlers.REQUIREMENT_PLOT_ADJACENT_TO_WONDER=function(x)
    local distances=nearbyDistances(x,1)
    if not distances or not x.rules or type(x.rules.Buildings)~="table" then return nil end
    local cities=x.snapshot and x.snapshot.cities
    if type(cities)~="table" then return nil end
    for _,city in pairs(cities) do
        if city.owner==x.snapshot.playerID and type(city.buildingLocations)=="table" then
            for key,id in pairs(city.buildingLocations) do
                local row=C.Row(x.rules,"Buildings","BuildingType",key)
                local plot=x.snapshot.plots and x.snapshot.plots[id]
                if row and C.Flag(row.IsWonder) and city.buildings and C.Flag(city.buildings[key])
                    and distances[id]==1 and plot and plot.visible==true
                    and plot.owner==x.snapshot.playerID then return true end
            end
        end
    end
end
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_BUILDING_TYPE_MATCHES
handlers.REQUIREMENT_PLOT_ADJACENT_BUILDING_TYPE_MATCHES=function(x,a)
    local minRange=a.MinRange==nil and 1 or tonumber(a.MinRange)
    local maxRange=a.MaxRange==nil and 1 or tonumber(a.MaxRange)
    if not a.BuildingType or not minRange or not maxRange
        or minRange~=math.floor(minRange) or maxRange~=math.floor(maxRange)
        or minRange<0 or minRange>1 or maxRange<minRange or maxRange>6 then return nil end
    return ownedBuildingNearby(x,a.BuildingType,minRange,maxRange,nearbyDistances(x,maxRange))
end
-- @supports-requirement REQUIREMENT_PLOT_IS_APPEAL_BETWEEN
handlers.REQUIREMENT_PLOT_IS_APPEAL_BETWEEN=function(x,a)
    if not x.plot or x.plot.appeal==nil then return nil end
    return x.plot.appeal>=(tonumber(a.MinimumAppeal) or -math.huge) and x.plot.appeal<=(tonumber(a.MaximumAppeal) or math.huge)
end
-- @supports-requirement REQUIREMENT_PLAYER_HAS_BUILDING
handlers.REQUIREMENT_PLAYER_HAS_BUILDING=function(x,a)
    local unknown=false
    for _,city in pairs(x.snapshot.cities or {}) do
        local v=replacementPresence(x.rules,city.buildings,a.BuildingType,
            "BuildingReplaces","ReplacesBuildingType","CivUniqueBuildingType")
        if v then return true end;if v==nil then unknown=true end
        if city.buildingsComplete~=true then unknown=true end
    end
    if not unknown and x.snapshot.capabilities and x.snapshot.capabilities.ownCitiesComplete==true then return false end
end
-- @supports-requirement REQUIREMENT_PLOT_PROPERTY_MATCHES
handlers.REQUIREMENT_PLOT_PROPERTY_MATCHES=function(x,a)
    local props=x.plot and x.plot.properties
    if props and props[a.PropertyName]~=nil then return tostring(props[a.PropertyName])==tostring(a.PropertyValue) end
end
local adjacent={REQUIREMENT_PLOT_ADJACENT_DISTRICT_TYPE_MATCHES={"district","DistrictType"},
    REQUIREMENT_PLOT_ADJACENT_FEATURE_TYPE_MATCHES={"feature","FeatureType"},
    REQUIREMENT_PLOT_ADJACENT_TERRAIN_TYPE_MATCHES={"terrain","TerrainType"},
    REQUIREMENT_PLOT_ADJACENT_IMPROVEMENT_TYPE_MATCHES={"improvement","ImprovementType"}}
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_DISTRICT_TYPE_MATCHES
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_FEATURE_TYPE_MATCHES
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_TERRAIN_TYPE_MATCHES
-- @supports-requirement REQUIREMENT_PLOT_ADJACENT_IMPROVEMENT_TYPE_MATCHES
for kind,spec in pairs(adjacent) do
    local fieldName,arg=spec[1],spec[2]
    handlers[kind]=function(x,a)
        if not x.plot or not x.plot.neighbors or not a[arg] then return nil end
        local unknown=false
        for _,id in ipairs(x.plot.neighbors) do
            local p=x.snapshot.plots[id]
            if not p or p.visible~=true or p[fieldName]==nil then unknown=true
            elseif p[fieldName]==a[arg] then return true end
        end
        if not unknown then return false end
    end
end
-- @supports-requirement REQUIREMENT_REQUIREMENTSET_IS_MET
function Q.Evaluate(rules,setID,ctx,issues,trail)
    if not setID or setID=="" then return true end
    trail=trail or {};if trail[setID] then C.Issue(issues,"requirement_cycle",setID);return nil end
    local set=C.Row(rules,"RequirementSets","RequirementSetId",setID)
    if not set then C.Issue(issues,"missing_requirement_set",setID);return nil end
    if set.RequirementSetType~="REQUIREMENTSET_TEST_ANY" and set.RequirementSetType~="REQUIREMENTSET_TEST_ALL" then
        C.Issue(issues,"unsupported_requirement_set",setID,set.RequirementSetType);return nil
    end
    trail[setID]=true;local any=set.RequirementSetType=="REQUIREMENTSET_TEST_ANY";local unknown=false
    ctx.rules=rules
    for _,link in ipairs(C.Rows(rules,"RequirementSetRequirements","RequirementSetId",setID)) do
        local req=C.Row(rules,"Requirements","RequirementId",link.RequirementId)
        local v
        if not req then C.Issue(issues,"missing_requirement",link.RequirementId)
        elseif C.Flag(req.Triggered) or C.Flag(req.Persistent) or C.Flag(req.Reverse) then
            C.Issue(issues,"historical_requirement",req.RequirementId)
        else
            local a=C.Args(rules,"RequirementArguments","RequirementId",req.RequirementId)
            if req.RequirementType=="REQUIREMENT_REQUIREMENTSET_IS_MET" then v=Q.Evaluate(rules,a.RequirementSetId,ctx,issues,trail)
            elseif handlers[req.RequirementType] then v=handlers[req.RequirementType](ctx,a)
            else C.Issue(issues,"unsupported_requirement",req.RequirementId,req.RequirementType) end
            if v~=nil and req.RequirementType=="REQUIREMENT_CITY_HAS_HIGH_ADJACENCY_DISTRICT" then
                C.Issue(issues,"adjacency_requirement_runtime_unverified",req.RequirementId)
            end
            if v~=nil and C.Flag(req.Inverse) then v=not v end
        end
        if v==nil then unknown=true
        elseif v==any then trail[setID]=nil;return any end
    end
    trail[setID]=nil;if unknown then return nil end;return not any
end
return Q
