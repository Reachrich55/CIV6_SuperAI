-- InGame UI context: exposes the read bridge and a bounded inspection command.
include("GSVRead")
local inspector={Version=1}
local function errorReport(code,detail)
    return {schemaVersion=1,status="unknown",issues={{code=code,detail=detail}}}
end
function inspector.Inspect(playerID,kind,subject,options)
    local api=ExposedMembers and ExposedMembers.GSValuationV1
    if not api then return errorReport("SERVICE_NOT_READY","Gameplay valuation API unavailable") end
    local snapshot,why=api.Snapshot(playerID,options)
    if not snapshot then return errorReport("SNAPSHOT_UNAVAILABLE",why) end
    local candidates,coverage=api.Candidates(snapshot,kind,subject)
    if not candidates then return errorReport("CANDIDATES_UNAVAILABLE",coverage) end
    local limit=math.min(#candidates,math.max(1,math.min(32,math.floor(tonumber(options and options.limit) or 8))))
    local selected={};for i=1,limit do selected[i]=candidates[i] end
    local results,info=api.EvaluateBatch(snapshot,selected,options)
    if not results then return errorReport("BATCH_UNAVAILABLE",info) end
    local report={schemaVersion=1,kind=kind,playerID=playerID,turn=snapshot.turn,
        candidatesTotal=#candidates,candidatesEvaluated=limit,candidateCoverage=coverage,
        results=results,metadata=snapshot.metadata,validation="not_runtime_verified"}
    local log={schemaVersion=1,kind=kind,playerID=playerID,turn=snapshot.turn,
        candidatesTotal=#candidates,candidatesEvaluated=limit,results={}}
    for _,value in ipairs(results) do
        log.results[#log.results+1]={key=value.candidate and value.candidate.key,
            plotID=value.candidate and value.candidate.plotID,
            coverage=value.coverage and value.coverage.status,
            recurring=value.delta and value.delta.recurring,
            oneTime=value.delta and value.delta.oneTime,
            payback=value.forecast and value.forecast.payback,
            issueCount=value.issues and #value.issues}
    end
    print("GSV|INSPECT|"..GSVCore.ToJSON(log))
    return report
end
ExposedMembers.GSValuationInspectorV1=inspector
print("GSV|inspector=1|read_only=1")
