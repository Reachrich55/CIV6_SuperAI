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

-- Visible read-only panel. It never samples on load or while hidden. Every
-- Snapshot/Candidates/Evaluate call starts with an explicit button click.
local panel={Version=1}
ExposedMembers.GSValuationPanelV1=panel
local kinds={
    {"Building","建筑"},{"Wonder","奇观"},{"District","区域"},
    {"Improvement","改良"},{"FeatureRemoval","砍伐"},{"ResourceHarvest","收获"},
    {"Project","项目"},{"Population","市民"},{"TradeRoute","商路"},
    {"Settlement","建城"},{"Technology","科技"},{"Civic","市政"},
    {"Policy","政策"},{"Government","政体"},{"Governor","总督晋升"},
    {"GovernorAppointment","总督任命"},{"Belief","信条"},{"Envoy","使者"},
    {"GreatPerson","伟人"}
}
local six=GSVCore.YIELDS
local sixSet={};for _,key in ipairs(six) do sixSet[key]=true end
local plotKinds={District=true,Wonder=true,Improvement=true,
    FeatureRemoval=true,ResourceHarvest=true,Population=true,Settlement=true}
local MAX_PLOT_CHOICES=2048
local kindIndex,cityIndex,plotIndex,candidateIndex,detailPage=1,1,1,1,1
local cityIDs,plotChoices,candidates,detailLines={}, {},nil,{"点击“读取当前状态”后显示收益详情。"}
local plotChoiceTotal=0
local currentSnapshot,busy=nil,false
local DETAIL_PAGE_SIZE,MAX_DETAIL_LINES=22,1024

local function clean(value)
    local s=tostring(value or "unknown")
    s=s:gsub("%[","("):gsub("%]",")"):gsub("[\r\n]"," ")
    if #s>480 then s=s:sub(1,477).."..." end
    return s
end
local function scalar(value)
    if type(value)=="number" and GSVCore.Finite(value) then
        return string.format("%.17g",value)
    end
    if type(value)=="boolean" then return value and "true" or "false" end
    if type(value)=="string" then return clean(value) end
    return "unknown"
end
local function put(lines,value)
    if #lines<MAX_DETAIL_LINES then lines[#lines+1]=clean(value)
    else lines.truncated=true end
end
local function tree(lines,prefix,value,depth)
    if type(value)~="table" then put(lines,prefix.."："..scalar(value));return end
    if depth>7 then put(lines,prefix.."：嵌套层级过深，详情未知");return end
    local keys=GSVCore.Keys(value)
    if #keys==0 then put(lines,prefix.."：无已记录项");return end
    for _,key in ipairs(keys) do
        if #lines>=MAX_DETAIL_LINES then lines.truncated=true;return end
        tree(lines,prefix.."."..tostring(key),value[key],depth+1)
    end
end
local function vector(lines,title,values,complete,baseline)
    put(lines,title)
    for _,key in ipairs(six) do
        local value=type(values)=="table" and values[key] or nil
        local shown
        if GSVCore.Finite(value) then shown=scalar(value)
        elseif complete and not baseline then shown="0（模型未列出）"
        else shown="unknown（未确认）" end
        put(lines,"  "..key.."："..shown)
    end
    if type(values)=="table" then
        for _,key in ipairs(GSVCore.Keys(values)) do
            if not sixSet[key] then tree(lines,"  "..tostring(key),values[key],0) end
        end
    end
end
function panel.FormatResult(value)
    if type(value)~="table" then return {"估值不可用；没有可展示的结果。"} end
    local lines={}
    local c=value.candidate or {}
    local meta=value.metadata or {}
    local coverage=value.coverage or {}
    local delta=value.delta or {}
    put(lines,"候选："..scalar(c.kind).." / "..scalar(c.key).."  城市="..scalar(c.cityID).." 地块="..scalar(c.plotID))
    put(lines,"玩家="..scalar(meta.playerID).." 回合="..scalar(meta.turn).." 阶段="..scalar(meta.phase))
    put(lines,"规则指纹="..scalar(meta.rulesFingerprint).." 配置指纹="..scalar(meta.configurationFingerprint))
    put(lines,"合法性="..scalar(value.legality and value.legality.status)
        .." 覆盖="..scalar(coverage.status).." 验证="..scalar(coverage.validation))
    put(lines,"提示：partial 结果未列出的收益为 unknown；所有模型增量仍需游戏结算对拍。")
    local forecast=value.forecast or {}
    if value.cityCenter then
        vector(lines,"建城中心基础预测（不含人口和宫殿）",value.cityCenter.baseAfter,false,true)
        tree(lines,"中心地块相对原地形变化",value.cityCenter.terrainChange,0)
    end
    local founding=value.settlementProjection
    if founding then
        put(lines,"建城基础预测（未计额外赠送建筑及动态修正） "..scalar(founding.startEra)
            ..(founding.capital and " 首都" or " 分城").." 人口="..scalar(founding.population))
        put(lines,"基础住房="..scalar(founding.baseHousing).." 基础宜居="..scalar(founding.baseAmenities)
            .." 人口耗粮="..scalar(founding.foodConsumption))
        tree(lines,"人口基础产出",founding.populationYields,0)
        if founding.palaceYields then tree(lines,"宫殿基础产出",founding.palaceYields,0) end
        vector(lines,"分配市民前净产出（已扣耗粮）",founding.netBeforeWork,false,true)
        put(lines,"首环可见无主裸地或地貌，假设取得且可工作，各选项互斥")
        for _,option in ipairs(founding.workOptions or {}) do
            vector(lines,"地块 "..scalar(option.plotID)..(option.netIfWorked and " 上岗后全城基础净产出" or " 单人工作增量"),
                option.netIfWorked or option.baseYields,false,true)
            if option.adjacentWonder then tree(lines,"工作格自然奇观相邻",option.adjacentWonder,0) end
            if option.netWithAdjacency then tree(lines,"含相邻的全城净产出方案（互斥）",option.netWithAdjacency,0) end
            if option.adjacencyStatus=="unknown" then put(lines,"该工作格相邻加成未确认") end
        end
    end
    if value.researchPlan then tree(lines,"研究成本、时代与解锁约束",value.researchPlan,0) end
    if value.policyPlan then tree(lines,"政策槽位和被替换卡",value.policyPlan,0) end
    if value.buildingPlan then tree(lines,"建筑队列、购买和条件收益",value.buildingPlan,0) end
    if value.populationReference then tree(lines,"人口阈值和宜居需求参考",value.populationReference,0) end
    if value.envoyContest then tree(lines,"宗主门槛与可见竞争差额",value.envoyContest,0) end
    if value.tradeReference then tree(lines,"全程可见商路的距离和往返情景",value.tradeReference,0) end
    if value.unusedPointScenarios then tree(lines,"伟人类别耗尽时的信仰转换情景",value.unusedPointScenarios,0) end
    if value.appealHousing then tree(lines,"社区住房（当前魅力预测）",value.appealHousing,0) end
    if value.aqueductHousing then tree(lines,"引水渠水源与区域住房",value.aqueductHousing,0) end
    if value.districtCapacity then tree(lines,"区域容量与下个解锁人口",value.districtCapacity,0) end
    if value.chargeProduction then tree(lines,"一次建造加速（取整前，未消耗次数）",value.chargeProduction,0) end
    if value.extraction then tree(lines,"战略资源基础开采（未计库存上限）",value.extraction,0) end
    if value.projectResource then tree(lines,"项目开工资源需求（未重复扣除）",value.projectResource,0) end
    if value.researchCostRange then tree(lines,"研究成本备选值与当前报价",value.researchCostRange,0) end
    if value.policyUnlock then tree(lines,"本次调整共用的解锁报价",value.policyUnlock,0) end
    if value.adjacentWonder then tree(lines,"自然奇观相邻（按奇观与按格两种方案互斥）",value.adjacentWonder,0) end
    if value.fertilityScenario then tree(lines,"假设地块受灾的增产情景（不计损失）",value.fertilityScenario,0) end
    if value.fertilityAlternatives then
        put(lines,"受灾地块条件增产均值（分情景，未计发生率、减灾和损失）")
        for _,event in ipairs(GSVCore.Keys(value.fertilityAlternatives)) do
            tree(lines,event,value.fertilityAlternatives[event].conditionalMean,0)
        end
    end
    if value.powerProjection then tree(lines,"电力与燃料情景（未结算）",value.powerProjection,0) end
    if value.specialist then tree(lines,"在岗专家读数与岗位收益变化",value.specialist,0) end
    if value.specialistOrigin then tree(lines,"调出一名专家的原岗位收益（已扣除）",value.specialistOrigin,0) end
    for _,rule in ipairs(value.rulePotentials or {}) do
        if rule.kind=="settlement_water_housing" then
            local water={RIVER_LAKE="淡水",COAST="沿海",NO_WATER="无水"}
            put(lines,"水源基础住房预测  "..scalar(water[rule.waterClass]).." "..scalar(rule.baseHousing)
                .."  相对无水地块增加 "..scalar(rule.bonusVsDry).."  建城总住房未知")
        elseif rule.kind=="envoy_queue_production" then
            local status={matches="当前队列匹配",different_category="当前队列不匹配",unknown="当前队列未确认"}
            put(lines,"使者跨档 "..scalar(rule.minimumTokens).." 城市 "..scalar(rule.cityID)
                ..(rule.category=="BUILDING" and " 建筑" or " 区域").." 条件生产力 +"..scalar(rule.amountIfApplicable)
                .." "..scalar(status[rule.queueStatus]).."（同城两类互斥）")
        end
    end
    local function eta(n)
        if n==-1 then return "停止增长" end
        if GSVCore.Finite(n) then return scalar(n).." 回合后" end
        return "未知"
    end
    for _,row in ipairs(forecast.population or {}) do
        if row.amenityLoyalty then
            put(lines,"城市 "..scalar(row.cityID).." 宜居度带来的每回合忠诚度 "
                ..scalar(row.amenityLoyalty.before).." → "..scalar(row.amenityLoyalty.after))
        elseif row.amenityLoyaltyStatus=="unknown" then put(lines,"宜居度带来的忠诚度未确认") end
        if row.growthSource or row.growthReason then
            put(lines,"城市 "..scalar(row.cityID).." 首次增口预测  基线 "..eta(row.baselineFirstGrowthTurn)
                .." → 候选 "..eta(row.candidateFirstGrowthTurn))
            if row.baselineFoodPerTurn and row.candidateFoodPerTurn then
                put(lines,"  每回合食物积累 "..scalar(row.baselineFoodPerTurn).." → "..scalar(row.candidateFoodPerTurn))
            end
            if row.nonFoodYieldPercentagePoints then
                put(lines,"  非食物产出修正变化 "..scalar(row.nonFoodYieldPercentagePoints).." 个百分点")
            end
            put(lines,"  "..scalar(row.growthReason or row.growthSource).." / "..scalar(row.status))
        end
    end
    tree(lines,"合法性详情",value.legality,0)
    tree(lines,"候选参数",c.parameters,0)
    tree(lines,"候选预览",c.preview,0)
    vector(lines,"当前城市实际读数",value.baseline and value.baseline.yields,nil,true)
    vector(lines,"模型每回合边际",delta.recurring,coverage.complete==true,false)
    vector(lines,"模型一次性边际",delta.oneTime,coverage.complete==true,false)
    tree(lines,"建设期边际",delta.duringConstruction,0)
    tree(lines,"其他经济指标",delta.metrics,0)
    if value.regional then
        put(lines,"conditionalDelta 为各供电情景下的完整边际值，不再叠加基础值。")
        tree(lines,"区域覆盖与重叠",value.regional,0)
    end
    if value.attachmentPaths then tree(lines,"附加修正路径",value.attachmentPaths,0) end
    tree(lines,"跨城归属",delta.byCity,0)
    tree(lines,"地块归属",delta.byPlot,0)
    tree(lines,"各币种成本",value.costs,0)
    tree(lines,"维护和完成时间",value.timing,0)
    tree(lines,"回本",forecast.payback,0)
    tree(lines,"分项来源",value.breakdown,0)
    tree(lines,"未结算规则潜力",value.rulePotentials,0)
    tree(lines,"潜在解锁",value.unlocks,0)
    tree(lines,"预测假设",value.assumptions,0)
    tree(lines,"缺失与不支持原因",value.issues,0)
    tree(lines,"有限期预测与回本",value.forecast,0)
    if lines.truncated then lines[#lines]="显示行数达到上限；请缩小候选范围并参阅规则覆盖报告。" end
    return lines
end

local function control(name)
    return Controls and Controls[name] or nil
end
local function setText(name,value)
    local c=control(name)
    if c and type(c.SetText)=="function" then c:SetText(clean(value)) end
end
local function setStatus(message) setText("GSVStatus",message) end
local function issueCode(why)
    if type(why)=="table" then
        if type(why.code)=="string" then return why.code end
        if type(why.issues)=="table" and type(why.issues[1])=="table" then
            return why.issues[1].code or "UNAVAILABLE"
        end
    end
    return "UNAVAILABLE"
end
local function renderDetail()
    local pageCount=math.max(1,math.ceil(#detailLines/DETAIL_PAGE_SIZE))
    detailPage=math.max(1,math.min(detailPage,pageCount))
    local shown={}
    for i=(detailPage-1)*DETAIL_PAGE_SIZE+1,math.min(#detailLines,detailPage*DETAIL_PAGE_SIZE) do
        shown[#shown+1]=detailLines[i]
    end
    setText("GSVDetailPageText","详情 "..detailPage.."/"..pageCount)
    -- Lines were sanitized in put(); retain the engine's newline token here.
    local label=control("GSVDetailText")
    if label and type(label.SetText)=="function" then
        label:SetText(table.concat(shown,"[NEWLINE]"))
    end
    local stack,scroll=control("GSVDetailStack"),control("GSVDetailScroll")
    if stack and type(stack.CalculateSize)=="function" then stack:CalculateSize() end
    if stack and type(stack.ReprocessAnchoring)=="function" then stack:ReprocessAnchoring() end
    if scroll and type(scroll.CalculateInternalSize)=="function" then scroll:CalculateInternalSize() end
end
local function renderSelectors()
    setText("GSVKindText",kinds[kindIndex][2].." ("..kinds[kindIndex][1]..")")
    setText("GSVCityText",cityIDs[cityIndex] and "城市 ID "..cityIDs[cityIndex] or "无本方城市")
    local plot=plotChoices[plotIndex]
    if plot then
        local suffix=plotChoiceTotal>#plotChoices and "（仅前 "..#plotChoices.."/"..plotChoiceTotal.."）" or ""
        setText("GSVPlotText",plotIndex.."/"..#plotChoices.." ID "..plot.id
            .." ("..scalar(plot.x)..","..scalar(plot.y)..")"..suffix)
    elseif plotKinds[kinds[kindIndex][1]] then
        setText("GSVPlotText",plotChoiceTotal>0 and "可见地块超过选择上限" or "无适用的可见地块")
    else setText("GSVPlotText","本类别无需地块") end
    local candidate=candidates and candidates[candidateIndex]
    if candidate then
        local p=candidate.parameters or {}
        local target=" 地块="..scalar(candidate.plotID)
        if candidate.kind=="Policy" and p.slotID~=nil then
            target=" 槽位="..scalar(p.slotID).." 原卡="..scalar(p.replaces or "空")
        end
        setText("GSVCandidateText",candidateIndex.."/"..#candidates.." "
            ..scalar(candidate.key)..target)
    else setText("GSVCandidateText",candidates and "0 项候选" or "尚未读取") end
end
local function resetResults(message)
    currentSnapshot=nil;candidates=nil;candidateIndex=1;detailPage=1
    detailLines={message or "点击“读取当前状态”采集此类别的候选。"}
    renderSelectors();renderDetail()
end
local function selectedCity()
    return cityIDs[cityIndex]
end
local function selectedPlot()
    return plotChoices[plotIndex]
end
local function evaluateSelected()
    local candidate=candidates and candidates[candidateIndex]
    if not candidate or not currentSnapshot then
        detailLines={"当前没有可评估候选。"};detailPage=1;renderSelectors();renderDetail();return
    end
    local api=ExposedMembers and ExposedMembers.GSValuationV1
    if not api or type(api.Evaluate)~="function" then
        setStatus("估值服务不可用");return
    end
    setStatus("正在评估选中候选…")
    local ok,value,why=pcall(api.Evaluate,currentSnapshot,candidate,{})
    if not ok or type(value)~="table" then
        setStatus("估值未返回："..(ok and issueCode(why) or "EVALUATE_ERROR").."；请重新读取")
        detailLines={"状态或候选已变化，未提供已确认的零收益。"}
        detailPage=1;renderSelectors();renderDetail();return
    end
    local formatted,lines=pcall(panel.FormatResult,value)
    detailLines=formatted and type(lines)=="table" and lines
        or {"估值已返回，但详情格式化失败；本项收益保持 unknown。"}
    detailPage=1
    setStatus("已评估 "..candidateIndex.."/"..#candidates.."；覆盖="
        ..scalar(value.coverage and value.coverage.status).."；验证="
        ..scalar(value.coverage and value.coverage.validation))
    renderSelectors();renderDetail()
end
local function ownCityIDs(snapshot,playerID,previous)
    local ids={}
    for id,city in pairs(snapshot.cities or {}) do
        if type(id)=="number" and id==math.floor(id) and type(city)=="table"
            and city.owner==playerID then ids[#ids+1]=id end
    end
    table.sort(ids)
    local index=1
    for i,id in ipairs(ids) do if id==previous then index=i;break end end
    return ids,index
end
local function visiblePlotChoices(snapshot,kind,cityID,playerID,previous)
    local choices={}
    if not plotKinds[kind] then return choices,1,0 end
    for id,plot in pairs(snapshot.plots or {}) do
        if type(id)=="number" and id>=0 and id==math.floor(id)
            and type(plot)=="table" and plot.visible==true then
            local include=false
            if kind=="Settlement" then
                include=plot.water~=true and plot.mountain~=true
            elseif plot.owner==playerID and plot.cityID==cityID then
                if kind=="Population" then
                    include=(plot.district==false or (type(plot.district)=="string" and plot.district~="DISTRICT_CITY_CENTER"))
                        and GSVCore.Finite(plot.worked)
                        and plot.worked>0
                elseif kind=="FeatureRemoval" then include=type(plot.feature)=="string"
                elseif kind=="ResourceHarvest" then include=type(plot.resource)=="string"
                else include=plot.district==false end
            end
            if include then choices[#choices+1]={id=id,x=plot.x,y=plot.y} end
        end
    end
    table.sort(choices,function(a,b) return a.id<b.id end)
    local total=#choices
    for i=total,MAX_PLOT_CHOICES+1,-1 do choices[i]=nil end
    local index=1
    for i,plot in ipairs(choices) do if plot.id==previous then index=i;break end end
    return choices,index,total
end
function panel.Refresh()
    if busy then return end
    busy=true
    local api=ExposedMembers and ExposedMembers.GSValuationV1
    if not api or type(api.Snapshot)~="function" or type(api.Candidates)~="function" then
        resetResults("公开只读服务尚未就绪。");setStatus("只读服务不可用");busy=false;return
    end
    local okPlayer,playerID=pcall(function() return Game.GetLocalPlayer() end)
    if not okPlayer or type(playerID)~="number" or playerID<0 or playerID>63
        or playerID~=math.floor(playerID) then
        resetResults("本地玩家身份不可用。");setStatus("本地玩家不可用");busy=false;return
    end
    local previous=selectedCity()
    local previousPlot=selectedPlot() and selectedPlot().id
    cityIDs={};cityIndex=1
    plotChoices={};plotIndex=1;plotChoiceTotal=0
    resetResults("正在读取本玩家状态…");setStatus("正在读取本玩家状态…")
    local okSnapshot,snapshot,why=pcall(api.Snapshot,playerID,{})
    if not okSnapshot or type(snapshot)~="table" then
        setStatus("快照未返回："..(okSnapshot and issueCode(why) or "SNAPSHOT_ERROR"))
        busy=false;return
    end
    cityIDs,cityIndex=ownCityIDs(snapshot,playerID,previous)
    local kind=kinds[kindIndex][1]
    plotChoices,plotIndex,plotChoiceTotal=visiblePlotChoices(snapshot,kind,selectedCity(),playerID,previousPlot)
    renderSelectors()
    if plotKinds[kind] and #plotChoices==0 and kind~="Population" then
        detailLines={"该类别需要适用的可见地块；当前选择无可用地块。"}
        detailPage=1;setStatus("地块不可用；请选择其他城市或类别")
        renderDetail();busy=false;return
    end
    local subject={}
    if kind~="Settlement" then subject.cityID=selectedCity() end
    if selectedPlot() and kind=="Population" then
        subject.fromPlotID=selectedPlot().id
    elseif selectedPlot() and plotKinds[kind] then
        subject.plotID=selectedPlot().id
    end
    local okCandidates,items,problem=pcall(api.Candidates,snapshot,kind,subject)
    if not okCandidates or type(items)~="table" then
        setStatus("候选目录未返回："..(okCandidates and issueCode(problem) or "CANDIDATES_ERROR"))
        busy=false;return
    end
    if #items>8192 then
        setStatus("候选数超过面板上限");busy=false;return
    end
    if kind=="Settlement" and selectedPlot() then
        local selected={}
        for _,item in ipairs(items) do
            if item.plotID==selectedPlot().id then selected[#selected+1]=item end
        end
        items=selected
    end
    currentSnapshot=snapshot;candidates=items;candidateIndex=1
    if #items==0 then
        detailLines={"此类别当前没有可见候选。目录不保证完整合法行动集。"}
        detailPage=1;setStatus("候选 0 项；覆盖未知")
        renderSelectors();renderDetail()
    else evaluateSelected() end
    busy=false
end
function panel.Open()
    local window,handle=control("GSVWindow"),control("GSVOpenButton")
    if window then window:SetHide(false) end
    if handle then handle:SetHide(true) end
    setStatus("点击“读取当前状态”后查询；不会自动扫描")
    renderSelectors();renderDetail()
end
function panel.Close()
    local window,handle=control("GSVWindow"),control("GSVOpenButton")
    if window then window:SetHide(true) end
    if handle then handle:SetHide(false) end
    cityIDs={};cityIndex=1
    plotChoices={};plotIndex=1;plotChoiceTotal=0
    resetResults("点击“读取当前状态”后显示收益详情。")
end
local function cycleKind(step)
    if busy then return end
    kindIndex=(kindIndex-1+step+#kinds)%#kinds+1
    plotChoices={};plotIndex=1;plotChoiceTotal=0
    resetResults("类别已变更；点击“读取当前状态”。")
    setStatus("类别已变更，等待手动读取")
end
local function cycleCity(step)
    if busy or #cityIDs==0 then return end
    cityIndex=(cityIndex-1+step+#cityIDs)%#cityIDs+1
    plotChoices={};plotIndex=1;plotChoiceTotal=0
    resetResults("城市已变更；点击“读取当前状态”。")
    setStatus("城市已变更，等待手动读取")
end
local function cyclePlot(step)
    if busy or #plotChoices==0 then return end
    plotIndex=(plotIndex-1+step+#plotChoices)%#plotChoices+1
    resetResults("地块已变更；点击“读取当前状态”。")
    setStatus("地块已变更，等待手动读取")
end
local function cycleCandidate(step)
    if busy or not candidates or #candidates==0 then return end
    candidateIndex=(candidateIndex-1+step+#candidates)%#candidates+1
    busy=true;evaluateSelected();busy=false
end
local function cycleDetail(step)
    detailPage=detailPage+step;renderDetail()
end
local function bind(name,fn)
    local c=control(name)
    if c and type(c.RegisterCallback)=="function" and Mouse and Mouse.eLClick then
        c:RegisterCallback(Mouse.eLClick,fn)
    end
end
if control("GSVOpenButton") and control("GSVWindow") then
    bind("GSVOpenButton",panel.Open);bind("GSVCloseButton",panel.Close)
    bind("GSVRefreshButton",panel.Refresh)
    bind("GSVPrevKind",function() cycleKind(-1) end)
    bind("GSVNextKind",function() cycleKind(1) end)
    bind("GSVPrevCity",function() cycleCity(-1) end)
    bind("GSVNextCity",function() cycleCity(1) end)
    bind("GSVPrevPlot",function() cyclePlot(-1) end)
    bind("GSVNextPlot",function() cyclePlot(1) end)
    bind("GSVPrevCandidate",function() cycleCandidate(-1) end)
    bind("GSVNextCandidate",function() cycleCandidate(1) end)
    bind("GSVPrevDetail",function() cycleDetail(-1) end)
    bind("GSVNextDetail",function() cycleDetail(1) end)
    control("GSVWindow"):SetHide(true)
    control("GSVOpenButton"):SetHide(false)
end
