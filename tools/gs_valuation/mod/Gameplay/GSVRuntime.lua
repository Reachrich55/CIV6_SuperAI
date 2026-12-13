-- Public read-only valuation API. Engine objects never cross the UI bridge.
include("GSVCore")
include("GSVRequirements")
include("GSVEvaluator")
include("GSVSpecialistRules")
include("GSVAdjacencyRules")
include("GSVPowerRules")
include("GSVDirectRules")
include("GSVForecast")

local API = {Version=1}
local generation, serial = 0, 0
-- ExposedMembers may copy plain tables between Lua contexts. Validate the
-- version and content instead of relying on Lua table identity.
local issuedByVersion, issuedOrder = {}, {}
local MAX_ISSUED_SNAPSHOTS=64
local MAX_ISSUED_CANDIDATES=8192
local batchJobs = {}
local MAX_BATCH_JOBS=16
local cancelledJobs,cancelledOrder={},{}
local MAX_CANCELLED_JOBS=64
local issuedResults,resultOrder={},{}
local MAX_ISSUED_RESULTS=8192
local nativeSnapshots={}
local nativeSerial=0
local rulesCache, rulesCacheKey
local function bridge() return ExposedMembers and ExposedMembers.GSVReadV1 end
local function issue(code, message) return {code=code,message=message} end
local function publicIssue(problem,fallback)
    local code=type(problem)=="table" and problem.code
    if type(code)~="string" or #code>64 or not code:match("^[A-Z][A-Z0-9_]*$") then code=fallback end
    return issue(code,"Read-only valuation data is unavailable")
end
local function errorResult(code, message)
    return {schemaVersion=1,issues={issue(code,message)},coverage={complete=false,status="unsupported",validation="not_runtime_verified"}}
end
local function rememberCancelled(id,job,reason)
    cancelledJobs[id]={done=true,cancelled=true,reason=reason,processed=job.index-1,
        total=job.total,results={}}
    cancelledOrder[#cancelledOrder+1]=id
    if #cancelledOrder>MAX_CANCELLED_JOBS then cancelledJobs[table.remove(cancelledOrder,1)]=nil end
end
local function fingerprint(value) return GSVCore.Fingerprint(value) end
local function cloneInput(value,maxEntries,maxBytes)
    local seen,budget={}, {entries=0,bytes=0}
    local function copy(v,depth)
        if depth>8 then error("input_depth_limit") end
        local kind=type(v)
        if kind=="nil" or kind=="boolean" then return v end
        if kind=="number" then
            if not GSVCore.Finite(v) then error("non_finite_input") end
            return v
        end
        if kind=="string" then
            budget.bytes=budget.bytes+#v
            if budget.bytes>maxBytes then error("input_byte_limit") end
            return v
        end
        if kind~="table" or getmetatable(v)~=nil or seen[v] then error("non_plain_input") end
        seen[v]=true
        local out={}
        for k,item in pairs(v) do
            budget.entries=budget.entries+1
            if budget.entries>maxEntries then error("input_entry_limit") end
            if type(k)~="string" and type(k)~="number" then error("invalid_input_key") end
            out[copy(k,depth+1)]=copy(item,depth+1)
        end
        seen[v]=nil
        return out
    end
    return copy(value,0)
end

function API.Capabilities()
    local b=bridge()
    local provider
    if b and type(b.Capabilities)=="function" then
        local ok,value=pcall(b.Capabilities)
        if ok and type(value)=="table" then provider=value end
    end
    return {apiVersion=1,readOnly=true,uiReady=provider~=nil,nativeEnabled=false,
        decisionPlayerScope="Game.GetLocalPlayer_only",nonLocalAIValidated=false,
        ruleset="RULESET_EXPANSION_2",multiplayerValidated=false,
        status="experimental",runtimeValidation="not_runtime_verified",
        provider=provider}
end

function API.Invalidate(reason)
    generation=generation+1
    for id,job in pairs(batchJobs) do rememberCancelled(id,job,reason or "state_invalidated") end
    batchJobs={}
    issuedResults={};resultOrder={}
    nativeSnapshots={}
end

local function snapshotFingerprint(snapshot)
    local fields={}
    for k,v in pairs(snapshot) do if k~="stateVersion" then fields[k]=v end end
    return fingerprint(fields)
end

function API.Snapshot(playerID, options)
    if type(playerID)~="number" or playerID<0 or playerID>63 or playerID~=math.floor(playerID) then
        return nil,issue("INVALID_PLAYER","playerID must be an integer from 0 to 63")
    end
    local okOptions,readOptions=pcall(cloneInput,options or {},4096,256*1024)
    if not okOptions then return nil,issue("INVALID_SNAPSHOT_OPTIONS","Options exceed plain-data limits") end
    local b=bridge()
    if not b then return nil,issue("UI_NOT_READY","The read-only InGame UI bridge has not loaded") end
    local ok,snapshot,err=pcall(b.Snapshot,playerID,readOptions)
    if not ok then return nil,issue("SNAPSHOT_READ_ERROR","Read-only snapshot failed") end
    if not snapshot then return nil,publicIssue(err,"SNAPSHOT_UNAVAILABLE") end
    serial=serial+1
    -- Fingerprint the just-observed data once. StateSignature() independently
    -- resamples on later queries, but a second full read here is redundant.
    local okFingerprint,signature=pcall(fingerprint,snapshot)
    if not okFingerprint then return nil,issue("SNAPSHOT_FINGERPRINT_FAILED","Observed data cannot be fingerprinted") end
    snapshot.stateVersion=tostring(generation)..":"..tostring(serial)..":"..signature
    issuedByVersion[snapshot.stateVersion]={playerID=playerID,generation=generation,
        signature=signature,candidateHashes={},candidateOrder={}}
    issuedOrder[#issuedOrder+1]=snapshot.stateVersion
    if #issuedOrder>MAX_ISSUED_SNAPSHOTS then
        issuedByVersion[table.remove(issuedOrder,1)]=nil
    end
    return snapshot
end

local function validate(snapshot)
    local token=type(snapshot)=="table" and type(snapshot.stateVersion)=="string"
        and issuedByVersion[snapshot.stateVersion]
    if not token then return nil,issue("UNISSUED_SNAPSHOT","Use Snapshot() for live evaluation; offline fixtures belong to GSVEvaluator") end
    if token.generation~=generation then return nil,issue("STALE_SNAPSHOT","An observed game event invalidated this snapshot") end
    local okIntegrity,integrity=pcall(snapshotFingerprint,snapshot)
    if not okIntegrity or integrity~=token.signature then
        return nil,issue("SNAPSHOT_CHANGED","The supplied snapshot no longer matches the observed data")
    end
    local b=bridge()
    if not b then return nil,issue("UI_NOT_READY","Read bridge is unavailable") end
    -- Fresh reads detect changes inside the same turn, even when an event is absent.
    local ok,signature=pcall(b.StateSignature,token.playerID)
    if not ok then return nil,issue("STATE_SIGNATURE_ERROR","Live state signature failed") end
    if not signature or signature~=token.signature then return nil,issue("STALE_SNAPSHOT","Live state changed since capture") end
    return b
end

function API.Candidates(snapshot, kind, subjectID)
    if type(kind)~="string" or #kind>32 then
        return nil,issue("INVALID_KIND","Candidate kind must be a short name")
    end
    local okSubject,plainSubject=pcall(cloneInput,subjectID,2048,128*1024)
    if not okSubject then return nil,issue("INVALID_SUBJECT","Subject exceeds plain-data limits") end
    local b,err=validate(snapshot)
    if not b then return nil,err end
    local ok,items,coverage=pcall(b.Candidates,snapshot,kind,plainSubject)
    if not ok then return nil,issue("CANDIDATE_READ_ERROR","Candidate catalog failed") end
    if not items then return nil,publicIssue(coverage,"CANDIDATES_UNAVAILABLE") end
    if type(items)~="table" or #items>MAX_ISSUED_CANDIDATES then
        return nil,issue("CANDIDATE_DATA_INVALID","Candidate catalogue exceeds plain-data limits")
    end
    local plainOk,plainItems=pcall(cloneInput,items,262144,16*1024*1024)
    if not plainOk then return nil,issue("CANDIDATE_DATA_INVALID","Candidate catalogue exceeds plain-data limits") end
    local issued=issuedByVersion[snapshot.stateVersion]
    if not issued then return nil,issue("STALE_SNAPSHOT","Snapshot was released") end
    for _,item in ipairs(plainItems) do
        local okHash,hash=pcall(fingerprint,item)
        if not okHash then return nil,issue("CANDIDATE_DATA_INVALID","Candidate catalogue cannot be fingerprinted") end
        if not issued.candidateHashes[hash] then
            issued.candidateHashes[hash]=true
            issued.candidateOrder[#issued.candidateOrder+1]=hash
            if #issued.candidateOrder>MAX_ISSUED_CANDIDATES then
                issued.candidateHashes[table.remove(issued.candidateOrder,1)]=nil
            end
        end
    end
    return plainItems,coverage
end

local function candidateIssued(snapshot,candidate)
    local issued=issuedByVersion[snapshot.stateVersion]
    if not issued or type(candidate)~="table" then return false end
    local ok,hash=pcall(fingerprint,candidate)
    return ok and issued.candidateHashes[hash]==true
end

local function issueResult(snapshot,value)
    if type(value)~="table" or not value.metadata or value.metadata.stateVersion~=snapshot.stateVersion then return end
    local ok,hash=pcall(fingerprint,value)
    if not ok then return end
    if not issuedResults[hash] then resultOrder[#resultOrder+1]=hash end
    issuedResults[hash]={stateVersion=snapshot.stateVersion,playerID=snapshot.playerID,generation=generation}
    if #resultOrder>MAX_ISSUED_RESULTS then issuedResults[table.remove(resultOrder,1)]=nil end
end

local function evaluate(snapshot,candidate,options,b)
    local meta=snapshot.metadata or {}
    local key=tostring(meta.rulesFingerprint)..":"..tostring(meta.configurationFingerprint)
    if rulesCacheKey~=key then
        local loaded,why=b.Rules()
        if not loaded then
            local safe=publicIssue(why,"RULES_UNAVAILABLE")
            return errorResult(safe.code,safe.message)
        end
        rulesCache=loaded
        rulesCacheKey=key
    end
    local rules=rulesCache
    local specialistCheck
    if GSVSpecialistRules and GSVSpecialistRules.ValidateCandidate then
        specialistCheck=GSVSpecialistRules.ValidateCandidate(rules,snapshot,candidate)
    end
    local adjacencyCheck
    if GSVAdjacencyRules and GSVAdjacencyRules.ValidateCandidate then
        adjacencyCheck=GSVAdjacencyRules.ValidateCandidate(rules,snapshot,candidate)
    end
    local powerCheck
    if GSVPowerRules and GSVPowerRules.ValidateCandidate then
        powerCheck=GSVPowerRules.ValidateCandidate(rules,snapshot,candidate)
    end
    local result=GSVEvaluator.Evaluate(rules,snapshot,candidate,options or {})
    if GSVPowerRules and GSVPowerRules.ReconcileResult then
        GSVPowerRules.ReconcileResult(candidate,result)
    end
    if specialistCheck then
        if specialistCheck.status=="static_components_only" then
            result.rulePotentials=result.rulePotentials or {}
            for _,component in ipairs(specialistCheck.components or {}) do
                result.rulePotentials[#result.rulePotentials+1]=component
            end
        end
        GSVCore.Issue(result,specialistCheck.reason,"specialist_base_rule_check")
    end
    if adjacencyCheck then
        if adjacencyCheck.status=="static_rule_potentials" then
            result.rulePotentials=result.rulePotentials or {}
            for _,component in ipairs(adjacencyCheck.components or {}) do
                result.rulePotentials[#result.rulePotentials+1]=component
            end
        end
        GSVCore.Issue(result,adjacencyCheck.reason,"adjacency_direct_rule_check")
    end
    if powerCheck then
        if powerCheck.status=="static_rule_potentials" then
            result.rulePotentials=result.rulePotentials or {}
            for _,component in ipairs(powerCheck.components or {}) do
                result.rulePotentials[#result.rulePotentials+1]=component
            end
        end
        GSVCore.Issue(result,powerCheck.reason,"power_direct_rule_check")
    end
    if GSVForecast and GSVForecast.Apply then
        local forecasted=GSVForecast.Apply(result,snapshot,options or {},rules)
        if forecasted then result=forecasted end
    end
    return result
end

function API.Evaluate(snapshot, candidate, options)
    local b,err=validate(snapshot)
    if not b then return errorResult(err.code,err.message) end
    local okInput,copiedCandidate,copiedOptions=pcall(function()
        return cloneInput(candidate,4096,256*1024),cloneInput(options or {},4096,256*1024)
    end)
    if not okInput then return errorResult("INVALID_EVALUATION_DATA","Candidate or options exceed plain-data limits") end
    if not candidateIssued(snapshot,copiedCandidate) then
        return errorResult("UNISSUED_CANDIDATE","Use a candidate from Candidates() for this snapshot")
    end
    local ok,result=pcall(function() return evaluate(snapshot,copiedCandidate,copiedOptions,b) end)
    if not ok then return errorResult("EVALUATION_ERROR","Valuation failed") end
    issueResult(snapshot,result)
    return result
end

-- Bounded resumable batches avoid monopolising the game UI. Calling ResumeBatch
-- advances at most count candidates; CancelBatch changes only this tool's job.
local function denseBatchLength(candidates,limit)
    if type(candidates)~="table" then return nil,"INVALID_BATCH" end
    local count,highest=0,0
    for key in pairs(candidates) do
        if type(key)~="number" or not GSVCore.Finite(key) or key<1 or key~=math.floor(key) then
            return nil,"INVALID_BATCH"
        end
        if key>limit then return nil,"BATCH_TOO_LARGE" end
        count=count+1
        if count>limit then return nil,"BATCH_TOO_LARGE" end
        if key>highest then highest=key end
    end
    if highest~=count then return nil,"INVALID_BATCH" end
    return count
end

function API.BeginBatch(snapshot,candidates,options)
    local b,err=validate(snapshot)
    if not b then return nil,err end
    local candidateCount,shapeError=denseBatchLength(candidates,8192)
    if not candidateCount then
        return nil,issue(shapeError,shapeError=="BATCH_TOO_LARGE"
            and "A job may contain at most 8192 candidates" or "Candidates must be a dense array")
    end
    local jobs=0;for _ in pairs(batchJobs) do jobs=jobs+1 end
    if jobs>=MAX_BATCH_JOBS then return nil,issue("TOO_MANY_BATCHES","Release an existing batch before starting another") end
    local ok,copyCandidates,copyOptions=pcall(function()
        return cloneInput(candidates,262144,16*1024*1024),cloneInput(options or {},4096,256*1024)
    end)
    if not ok then return nil,issue("INVALID_BATCH_DATA","Batch exceeds plain-data limits") end
    for _,candidate in ipairs(copyCandidates) do
        if not candidateIssued(snapshot,candidate) then
            return nil,issue("UNISSUED_CANDIDATE","Use candidates from Candidates() for this snapshot")
        end
    end
    serial=serial+1
    local id="gsv-batch-"..serial
    batchJobs[id]={snapshot=snapshot,candidates=copyCandidates,options=copyOptions,index=1,total=candidateCount}
    return id
end
function API.CancelBatch(id)
    local job=batchJobs[id]
    if job then rememberCancelled(id,job,"cancelled_by_caller");batchJobs[id]=nil end
    return job~=nil
end
function API.ResumeBatch(id,count)
    local job=batchJobs[id]
    if not job then
        local cancelled=cancelledJobs[id]
        if cancelled then cancelledJobs[id]=nil;return cancelled end
        return nil,issue("UNKNOWN_BATCH","Batch does not exist or was already released")
    end
    local b,err=validate(job.snapshot)
    if not b then batchJobs[id]=nil;return {done=true,cancelled=true,reason=err.code,
        processed=job.index-1,total=job.total,results={}} end
    count=tonumber(count)
    if not GSVCore.Finite(count) then count=8 end
    count=math.max(1,math.min(32,math.floor(count)))
    local first=job.index
    local chunk={}
    for _=1,count do
        local candidate=job.candidates[job.index]
        if not candidate then break end
        local ok,result=pcall(evaluate,job.snapshot,candidate,job.options,b)
        if ok then issueResult(job.snapshot,result) end
        chunk[#chunk+1]=ok and result or errorResult("EVALUATION_ERROR","Valuation failed")
        job.index=job.index+1
    end
    local done=job.index>#job.candidates
    local response={done=done,cancelled=false,fromIndex=first,processed=job.index-1,
        total=job.total,results=chunk}
    if done then batchJobs[id]=nil end
    return response
end
function API.EvaluateBatch(snapshot,candidates,options)
    -- Convenient synchronous route for modest sets; larger callers use BeginBatch.
    local candidateCount,shapeError=denseBatchLength(candidates,128)
    if not candidateCount then
        return nil,issue(shapeError,shapeError=="BATCH_TOO_LARGE"
            and "Use BeginBatch/ResumeBatch for more than 128 candidates" or "Candidates must be a dense array")
    end
    local id,err=API.BeginBatch(snapshot,candidates,options)
    if not id then return nil,err end
    local result,all=nil,{}
    repeat
        result=API.ResumeBatch(id,32)
        if result then for _,item in ipairs(result.results or {}) do all[#all+1]=item end end
    until not result or result.done
    return result and all,result
end
function API.ExportFeatures(result)
    local okInput,plain=pcall(cloneInput,result,32768,2*1024*1024)
    if not okInput or type(plain)~="table" or plain.schemaVersion~=1 then
        return errorResult("INVALID_FEATURE_INPUT","Feature input must be a bounded valuation result")
    end
    local okHash,hash=pcall(fingerprint,plain)
    local original=okHash and issuedResults[hash]
    if not original then return errorResult("UNISSUED_RESULT","Use a result from Evaluate() for feature export") end
    local token=issuedByVersion[original.stateVersion]
    if not token or token.generation~=generation or original.generation~=generation then
        return errorResult("STALE_RESULT","Valuation result no longer belongs to the current state")
    end
    local b=bridge()
    if not b then return errorResult("UI_NOT_READY","Read bridge is unavailable") end
    local okSignature,current=pcall(b.StateSignature,original.playerID)
    if not okSignature or not current or current~=token.signature then
        return errorResult("STALE_RESULT","Live state changed since evaluation")
    end
    local ok,features=pcall(GSVCore.Export,plain)
    if not ok then return errorResult("INVALID_FEATURE_INPUT","Feature input must be plain finite data") end
    return features
end

for _,name in ipairs({"PlayerTurnActivated","PlayerTurnDeactivated","CityPopulationChanged","CityProductionCompleted",
    "CityProductionChanged","CityAddedToMap","CityRemovedFromMap","CityOwnershipChanged","ResearchCompleted",
    "CivicCompleted","GovernmentChanged","GovernmentPolicyChanged","ImprovementAddedToMap","ImprovementRemovedFromMap",
    "DistrictAddedToMap","DistrictRemovedFromMap","BuildingAddedToMap","BuildingPillageStateChanged",
    "LoadGameViewStateDone"}) do
    if Events and Events[name] and Events[name].Add then Events[name].Add(function() API.Invalidate(name) end) end
end
ExposedMembers.GSValuationV1=API
-- A fixed, bounded JSON dispatch for the experimental native bridge.
-- Never serialize a whole map into a single pipe response.
local NATIVE_RESPONSE_BYTES,NATIVE_PAGE_BYTES=512*1024,256*1024
local function nativeJSON(value)
    local encoded=GSVCore.ToJSON(value)
    if #encoded<=NATIVE_RESPONSE_BYTES then return encoded end
    return GSVCore.ToJSON(errorResult("NATIVE_RESPONSE_TOO_LARGE","Use bounded native pages"))
end
function ExposedMembers.GSValuationNativeReadV1(operation,playerID,kind,subjectID,key,plotID)
    local result=nativeJSON
    if operation=="capabilities" then return result(API.Capabilities()) end
    if type(playerID)~="number" or playerID<0 or playerID>63 or playerID~=math.floor(playerID) then
        return result(errorResult("INVALID_PLAYER","playerID must be an integer from 0 to 63"))
    end
    local b=bridge()
    local okLocal,localPlayer=false,nil
    if b and type(b.LocalPlayerID)=="function" then
        okLocal,localPlayer=pcall(b.LocalPlayerID)
    end
    if not okLocal or type(localPlayer)~="number" or localPlayer<0 or localPlayer>63
        or localPlayer~=math.floor(localPlayer) then
        return result(errorResult("PLAYER_SCOPE_UNAVAILABLE","The local decision player cannot be verified"))
    end
    if playerID~=localPlayer then
        return result(errorResult("PLAYER_SCOPE_DENIED","Only the local decision player can be queried"))
    end
    if operation=="snapshot" then
        return result(errorResult("NATIVE_FULL_SNAPSHOT_DISABLED","Use snapshot_summary and snapshot_page"))
    end
    if operation=="snapshot_summary" then
        if not b or type(b.NativeSummary)~="function" then
            return result(errorResult("NATIVE_BOUNDED_READER_UNAVAILABLE","Bounded UI reader is unavailable"))
        end
        local ok,summary,why=pcall(b.NativeSummary,playerID)
        if not ok or not summary then
            local problem=publicIssue(why,"NATIVE_SUMMARY_UNAVAILABLE")
            return result(errorResult(problem.code,problem.message))
        end
        if type(summary)~="table" or summary.playerID~=playerID
            or not GSVCore.Finite(summary.turn) or summary.turn<0
            or summary.turn>1000000 or summary.turn~=math.floor(summary.turn)
            or not GSVCore.Finite(summary.plotCount) or summary.plotCount<0
            or summary.plotCount>25000 or summary.plotCount~=math.floor(summary.plotCount)
            or type(summary.cityHeaders)~="table" or #summary.cityHeaders>256 then
            return result(errorResult("NATIVE_SUMMARY_UNAVAILABLE","Bounded summary shape is invalid"))
        end
        local hashOk,hash=pcall(GSVCore.Fingerprint,summary)
        if not hashOk then
            return result(errorResult("NATIVE_SUMMARY_UNAVAILABLE","Bounded summary cannot be fingerprinted"))
        end
        nativeSerial=nativeSerial+1
        local version="native:"..tostring(generation)..":"..tostring(nativeSerial)..":"..hash
        nativeSnapshots[playerID]={summary=summary,signature=hash,
            stateVersion=version,generation=generation}
        return result({schemaVersion=1,playerID=playerID,turn=summary.turn,phase="query",
            stateVersion=version,plotCount=summary.plotCount,
            cityCount=#(summary.cityHeaders or {}),
            configurationFingerprint=summary.configurationFingerprint,
            configurationStatus=summary.configurationStatus,
            rulesStatus="not_read",visiblePlotCountStatus="not_read",
            completeness="partial",consistency="live_pages_unpinned",
            pageByteLimit=NATIVE_PAGE_BYTES,pagePlotLimit=64,pageCityLimit=8,
            validation="not_runtime_verified"})
    end
    if operation=="snapshot_page" then
        local entry=nativeSnapshots[playerID]
        if not entry then return result(errorResult("SNAPSHOT_REQUIRED","Call snapshot_summary first")) end
        if kind~="plots" and kind~="cities" then
            return result(errorResult("INVALID_PAGE_KIND","Use plots or cities"))
        end
        local total=kind=="plots" and entry.summary.plotCount
            or #(entry.summary.cityHeaders or {})
        local maximum=kind=="plots" and 64 or 8
        if type(subjectID)~="number" or subjectID~=math.floor(subjectID)
            or subjectID<0 or subjectID>total
            or type(plotID)~="number" or plotID~=math.floor(plotID)
            or plotID<1 or plotID>maximum then
            return result(errorResult("INVALID_PAGE_RANGE","Page range exceeds native bounds"))
        end
        if entry.generation~=generation or not b or type(b.NativeSummary)~="function"
            or type(b.NativePage)~="function" then
            nativeSnapshots[playerID]=nil
            return result(errorResult("STALE_SNAPSHOT","Native diagnostic session changed"))
        end
        local freshOk,fresh=pcall(b.NativeSummary,playerID)
        local hashOk,freshHash=pcall(GSVCore.Fingerprint,fresh)
        if not freshOk or not fresh or not hashOk or freshHash~=entry.signature then
            nativeSnapshots[playerID]=nil
            return result(errorResult("STALE_SNAPSHOT","Native diagnostic summary changed"))
        end
        local readOk,pageItems,problem=pcall(b.NativePage,playerID,kind,subjectID,plotID,entry.summary)
        if not readOk or type(pageItems)~="table" then
            local public=publicIssue(problem,"NATIVE_PAGE_UNAVAILABLE")
            return result(errorResult(public.code,public.message))
        end
        if #pageItems>plotID then
            return result(errorResult("NATIVE_PAGE_UNAVAILABLE","Bounded reader exceeded requested page"))
        end
        local items,bytes={},0
        for _,item in ipairs(pageItems) do
            local ok,encoded=pcall(GSVCore.ToJSON,item)
            if not ok or #encoded>NATIVE_PAGE_BYTES then
                return result(errorResult("NATIVE_PAGE_ITEM_TOO_LARGE","A snapshot item exceeds the page budget"))
            end
            if bytes+#encoded>NATIVE_PAGE_BYTES then break end
            items[#items+1]=item;bytes=bytes+#encoded
        end
        if #items==0 and subjectID<total then
            return result(errorResult("NATIVE_PAGE_ITEM_TOO_LARGE","A snapshot item exceeds the page budget"))
        end
        local nextOffset=subjectID+#items
        return result({schemaVersion=1,kind=kind,stateVersion=entry.stateVersion,
            offset=subjectID,nextOffset=nextOffset,total=total,done=nextOffset>=total,
            items=items,completeness="partial",consistency="live_pages_unpinned",
            validation="not_runtime_verified"})
    end
    if operation=="candidates" or operation=="evaluate" then
        return result(errorResult("NATIVE_EVALUATION_DISABLED","Use the public UI valuation service"))
    end
    return result(errorResult("UNKNOWN_OPERATION",tostring(operation)))
end
print("GSV|api=1|read_only=1|runtime_verified=0")
