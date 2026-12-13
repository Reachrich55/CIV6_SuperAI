-- GS Valuation: pure data utilities. No game state writes or engine handles.
GSVCore = {}
local C = GSVCore
C.VERSION = 1
C.YIELDS = {"YIELD_FOOD","YIELD_PRODUCTION","YIELD_GOLD","YIELD_SCIENCE","YIELD_CULTURE","YIELD_FAITH"}
function C.Finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
function C.Flag(v) return v==true or v==1 end
function C.Copy(value,seen)
    local t=type(value)
    if t=="nil" or t=="boolean" or t=="string" then return value end
    if t=="number" then assert(C.Finite(value),"non-finite value");return value end
    assert(t=="table","only plain data may cross valuation contexts")
    assert(getmetatable(value)==nil,"metatables are not snapshot data")
    seen=seen or {};assert(not seen[value],"cyclic snapshot")
    seen[value]=true;local out={}
    for k,v in pairs(value) do
        assert(type(k)=="string" or type(k)=="number","invalid data key")
        out[k]=C.Copy(v,seen)
    end
    seen[value]=nil;return out
end
function C.Keys(t)
    local out={};for k in pairs(t or {}) do out[#out+1]=k end
    table.sort(out,function(a,b)
        if type(a)==type(b) then return a<b end
        return type(a)<type(b)
    end);return out
end
function C.Fingerprint(value)
    -- Hash the canonical stream directly. Snapshot signatures used to copy
    -- the entire map and build another full canonical string on every query.
    local a,b,length=5381,52711,0
    local function emit(chunk)
        length=length+#chunk
        for i=1,#chunk do
            local byte=chunk:byte(i)
            a=(a*33+byte)%4294967296
            b=(b*65599+byte)%4294967296
        end
    end
    local seen={}
    local function visit(v)
        local kind=type(v)
        if kind=="nil" then emit("n");return end
        if kind=="boolean" then emit(v and "t" or "f");return end
        if kind=="number" then
            assert(C.Finite(v),"non-finite fingerprint input")
            emit("d"..string.format("%.17g",v)..";")
            return
        end
        if kind=="string" then emit("s"..#v..":"..v);return end
        assert(kind=="table" and getmetatable(v)==nil,"fingerprint input must be plain data")
        assert(not seen[v],"cyclic fingerprint input")
        seen[v]=true
        emit("{")
        for _,key in ipairs(C.Keys(v)) do
            assert(type(key)=="string" or type(key)=="number","invalid data key")
            visit(key)
            visit(v[key])
        end
        emit("}")
        seen[v]=nil
    end
    visit(value)
    -- Stable cache identity, not a cryptographic compatibility assertion.
    return string.format("gsv1:%08x%08x:%d",a,b,length)
end
function C.Rows(rules,name,field,key)
    local out={};for _,row in ipairs(rules[name] or {}) do
        if field==nil or row[field]==key then out[#out+1]=row end
    end;return out
end
function C.Row(rules,name,field,key)
    for _,row in ipairs(rules[name] or {}) do if row[field]==key then return row end end
end
-- Keep a policy replacement in its actual slot. Moving other cards to
-- create space would require a separate layout and a different baseline.
function C.PolicySlots(rules,player,row)
    if not player or player.policySlotsComplete~=true or type(player.policySlots)~="table"
        or type(row.GovernmentSlotType)~="string" then return end
    local defs={}
    for _,def in ipairs(rules.GovernmentSlots or {}) do
        local name=def.GovernmentSlotType
        if type(name)~="string" or defs[name] or (not C.Flag(def.AllowsAnyPolicy)
            and def.AllowsAnyPolicy~=false and def.AllowsAnyPolicy~=0) then return end
        defs[name]=def
    end
    if not defs[row.GovernmentSlotType] then return end
    local seen,held,out={},{},{}
    for _,slot in ipairs(player.policySlots) do
        local id,key=slot.slot,slot.policy
        local name=slot.slotTypeName or slot.slotType
        local def=defs[name]
        if not def or not C.Finite(id) or id<0 or id~=math.floor(id) or seen[id] or
            (key~=nil and (type(key)~="string" or held[key])) then return end
        seen[id]=true
        if key then held[key]=true end
        if name==row.GovernmentSlotType or C.Flag(def.AllowsAnyPolicy) then
            out[#out+1]={slotID=id,slotType=name,replaces=key}
        end
    end
    table.sort(out,function(a,b) return a.slotID<b.slotID end)
    return out,held[row.PolicyType]==true or (player.policies or {})[row.PolicyType]==true
end
function C.Args(rules,tableName,field,key)
    local out={};for _,r in ipairs(C.Rows(rules,tableName,field,key)) do out[r.Name]=r.Value end;return out
end
function C.Add(out,key,n)
    if n==nil or n==0 then return end
    assert(type(key)=="string" and C.Finite(n),"invalid yield contribution")
    out[key]=(out[key] or 0)+n
end
function C.Merge(out,values,factor)
    for k,n in pairs(values or {}) do C.Add(out,k,n*(factor or 1)) end;return out
end
function C.Difference(after,before) return C.Merge(C.Merge({},after),before,-1) end
function C.Issue(result,code,source,detail,severity)
    local list=result.issues or result;local issue={code=code,source=source,detail=detail,severity=severity or "unknown"}
    for _,old in ipairs(list) do if old.code==code and old.source==source and old.detail==detail then return end end
    list[#list+1]=issue
    if result.coverage and severity~="note" then result.coverage.complete=false;result.coverage.status="partial" end
end
function C.Weighted(values,weights)
    if type(weights)~="table" then return nil,"weights_required" end
    local n=0
    for k,v in pairs(values or {}) do
        if not C.Finite(v) then return nil,"invalid_value:"..tostring(k) end
        if v~=0 then
            if not C.Finite(weights[k]) then return nil,"missing_weight:"..tostring(k) end
            n=n+v*weights[k]
        end
    end
    return n
end
local function quote(s)
    return '"'..s:gsub('[%z\1-\31\\"]',function(c)
        local escapes={['"']='\\"',['\\']='\\\\',['\n']='\\n',['\r']='\\r',['\t']='\\t'}
        return escapes[c] or string.format('\\u%04x',c:byte())
    end)..'"'
end
local arrayFields={issues=true,breakdown=true,yearly=true,assumptions=true,unlocks=true,
    rulePotentials=true,recipients=true,attachmentPaths=true,metMinors=true,workOptions=true,
    items=true,results=true,policySlots=true,neighbors=true,districtInstances=true,
    activeModifiersObserved=true,modifiers=true}
local mapFields={cities=true,plots=true,byCity=true,byPlot=true,knownTechs=true,knownCivics=true,techBoosts=true,
    buildings=true,districts=true,workedPlots=true,resources=true}
function C.ToJSON(value,hint)
    local t=type(value)
    if t=="nil" then return "null" end
    if t=="boolean" then return value and "true" or "false" end
    if t=="number" then assert(C.Finite(value),"non-finite JSON number");return string.format("%.17g",value) end
    if t=="string" then return quote(value) end
    assert(t=="table","JSON requires plain data")
    local keys=C.Keys(value);local array=arrayFields[hint] or (not mapFields[hint] and #keys>0)
    if not arrayFields[hint] then for i,k in ipairs(keys) do if k~=i then array=false;break end end end
    local out={};for _,k in ipairs(keys) do
        out[#out+1]=(array and "" or quote(tostring(k))..":")..C.ToJSON(value[k],tostring(k))
    end
    return (array and "[" or "{")..table.concat(out,",")..(array and "]" or "}")
end
function C.Export(result)
    local out=C.Copy(result)
    out.featureSchema="gs_valuation.features.v1"
    local complete=out.coverage and out.coverage.complete==true or false
    local legal=out.legality and out.legality.status=="legal" or false
    local visible=out.metadata and out.metadata.visibilityScope=="player" or false
    local modelUsable=complete and legal and visible
    local forecastUsable=modelUsable and out.forecast and out.forecast.status=="forecast"
        and out.forecast.inputProvenance=="observed_or_rule" or false
    out.featureMask={recurring=modelUsable,oneTime=modelUsable,costs=modelUsable,
        forecast=forecastUsable,legal=legal,playerVisible=visible,
        partialContributions=not modelUsable,
        rulePotentialsAvailable=type(out.rulePotentials)=="table" and #out.rulePotentials>0,
        rulePotentialsVerified=false,
        runtimeVerified=modelUsable and out.coverage.validation=="runtime_verified" or false}
    -- Missing channels become confirmed zero only when the whole candidate is
    -- modelled. Partial outputs retain contributions, never fabricated zeros.
    if modelUsable then
        out.featureValues={recurring=C.Copy(out.delta and out.delta.recurring or {}),
            oneTime=C.Copy(out.delta and out.delta.oneTime or {}),costs=C.Copy(out.costs or {})}
        for _,key in ipairs(C.YIELDS) do
            if out.featureValues.recurring[key]==nil then out.featureValues.recurring[key]=0 end
            if out.featureValues.oneTime[key]==nil then out.featureValues.oneTime[key]=0 end
        end
        if forecastUsable then out.featureValues.forecastNet=C.Copy(out.forecast.netByYield or {}) end
    else
        out.partialContributions={recurring=C.Copy(out.delta and out.delta.recurring or {}),
            oneTime=C.Copy(out.delta and out.delta.oneTime or {}),costs=C.Copy(out.costs or {}),
            rulePotentials=C.Copy(out.rulePotentials or {})}
    end
    return out
end
return C
