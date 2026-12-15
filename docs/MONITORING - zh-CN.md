<a id="monitor-the-endpoint"></a>
# 监视终结点

<a id="monitoring-setup-and-sample-queries"></a>

[文档](README.md) | [Application Insights](APPLICATION-INSIGHTS%20-%20zh-CN.md) | [日志字段](LOGGING%20-%20zh-CN.md) | [故障排除](../setup/docs/Troubleshooting.md#after-deployment-triage)

引导式设置创建 Application Insights 和 Log Analytics。从这里开始确认遥测、检查失败和延迟，并创建警报。

| 任务 | 从这里开始 |
| --- | --- |
| 确认数据正在到达 | [打开资源](#open-the-monitoring-resources) |
| 检查请求、失败和延迟 | [Function 请求](#function-requests) |
| 检查评估和提供商结果 | [应用程序事件](#application-events) |
| 查找 Python 或 .NET 日志字段 | [运行时日志格式](#runtime-log-formats) |
| 监视多个部署 | [多个部署](#multiple-deployments) |
| 创建通知 | [警报](#alerts) |
| 诊断数据缺失 | [收集和数据质量](#collection-and-data-quality) |
| 监视 Microsoft Entra ID 登录 | [登录监视](SIGN-IN-MONITORING%20-%20zh-CN.md) |

仅在[经过授权的测试](ONBOARDING%20-%20zh-CN.md#validate-the-deployed-endpoint)之后运行查询。
不要将电话号码、OTP、请求正文、凭据、令牌、nonce 和原始提供商响应放入查询、警报、导出内容和截图中。

<a id="1-record-the-deployment-and-confirm-telemetry"></a>
<a id="find-the-linked-resources-in-the-portal"></a>
<a id="open-the-monitoring-resources"></a>
## 打开监视资源

1. 从部署摘要中打开 Function App。
2. 选择 **Monitoring > Application Insights**（监视 > Application Insights），然后打开关联的资源。

    ![Function App 的 Monitoring 菜单及其关联的 Application Insights 资源](images/onboarding/monitoring-link.png)

3. 在 Application Insights 的 **Overview**（概述）中打开 **Logs workspace**（日志工作区）。
4. 在工作区中选择 **Logs**（日志），并使用 **KQL mode**（KQL 模式）。

    ![Application Insights 概述，其中突出显示了关联的日志工作区](images/onboarding/monitoring-workspace.png)

    *截图展示测试部署。标识符和连接详细信息已隐藏。*

记录 Function App、Application Insights 资源、工作区、运行时、区域、部署版本、负责人，以及预期流量或测试计划。

连接字符串和资源标识符属于私密的运维数据。仅授予所需工作区的读取权限。
应用程序遥测使用 `AppRequests`、`AppTraces` 和相关表。Function 平台日志和资源诊断可能使用其他表。
请参阅[遥测表](APPLICATION-INSIGHTS%20-%20zh-CN.md#signals-tables-and-metrics-are-different-things)。

<a id="discover-the-deployed-role-and-request-name"></a>
### 发现已部署的角色和请求名称

在经过授权的请求后运行：

```kusto
AppRequests
| where TimeGenerated >= ago(24h)
| summarize StoredRows = count(), LastSeen = max(TimeGenerated)
    by _ResourceId, AppRoleName, Name
| order by LastSeen desc
```

将后续查询中的资源、角色和请求名称占位符替换为观察到的 `_ResourceId`、`AppRoleName` 和 `Name`。

<a id="run-a-first-query-and-read-the-results"></a>
<a id="first-check"></a>
### 首次检查

```kusto
AppRequests
| where TimeGenerated >= ago(48h)
| where AppRoleName == "<function-role-name>" and Name == "<request-name>"
| summarize StoredRows = count() by ResultCode, Success
| order by ResultCode asc
```

![工作区日志，展示限定作用域的请求查询及聚合结果](images/onboarding/logs-query-results.png)

`StoredRows` 统计存储的遥测，而不是已传送的消息。采样可能改变计数。
评估和实时调用都可能返回 `200`。没有行表示该作用域和时间范围内没有匹配的数据，
并不能证明终结点正常。

<a id="2-single-region-function-queries"></a>
<a id="function-requests"></a>
## Function 请求

<a id="requests-failures-and-latency"></a>
### 请求、失败和延迟

```kusto
AppRequests
| where TimeGenerated >= ago(1h)
| where _ResourceId =~ "<application-insights-resource-id>"
| where AppRoleName == "<function-role-name>" and Name == "<request-name>"
| extend Weight = tolong(coalesce(ItemCount, 1))
| summarize Requests = sum(Weight),
    Failed = sumif(Weight, Success == false),
    UnknownOutcome = sumif(Weight, isnull(Success)),
    P50Ms = percentilew(DurationMs, Weight, 50),
    P95Ms = percentilew(DurationMs, Weight, 95),
    P99Ms = percentilew(DurationMs, Weight, 99)
    by bin(TimeGenerated, 5m)
| extend FailurePct = 100.0 * Failed / Requests
| order by TimeGenerated asc
```

`ItemCount` 为采样记录赋予权重。空时间桶表示没有数据。
`Success` 是 HTTP 请求结果，而不是确认接收方收到短信或电话。

<a id="failure-status"></a>
### 失败状态

```kusto
AppRequests
| where TimeGenerated >= ago(1h)
| where _ResourceId =~ "<application-insights-resource-id>"
| where AppRoleName == "<function-role-name>" and Name == "<request-name>"
| where Success == false
| summarize Failed = sum(tolong(coalesce(ItemCount, 1)))
    by ResultCode, bin(TimeGenerated, 5m)
| order by TimeGenerated asc
```

将应用程序 `4xx` 与提供商或主机 `5xx` 分开调查。
Easy Auth 可以在 Function 运行前拒绝请求，因此一些 `401` 或 `403` 响应可能不会创建
`AppRequests` 行或应用程序事件。

<a id="4-javascript-service-event-queries"></a>
<a id="application-events"></a>
## 应用程序事件

JavaScript 运行时将 JSON 服务事件写入 `AppTraces.Message`。
使用这些查询之前，请确认部署中的格式。Python 和 .NET 使用不同格式。

<a id="separate-evaluated-accepted-and-failed-completions"></a>
<a id="evaluation-and-delivery-outcomes"></a>
### 评估和传送结果

```kusto
AppTraces
| where TimeGenerated >= ago(1h)
| where _ResourceId =~ "<application-insights-resource-id>"
    and AppRoleName == "<function-role-name>"
| extend Event = parse_json(Message)
| where tostring(Event.logType) == "service"
    and tostring(Event.eventName) == "request_completed"
| extend Result = tostring(Event.result),
    Evaluation = case(tobool(Event.evaluation) == true, "evaluation",
                      tobool(Event.evaluation) == false, "live", "unclassified")
| summarize EstimatedEvents = sum(tolong(coalesce(ItemCount, 1)))
    by Result, Evaluation, bin(TimeGenerated, 5m)
| order by TimeGenerated asc
```

当前完成结果为 `evaluated`、`accepted` 或 `failed`。
`accepted` 表示提供商接受，而不是接收方收到消息。

<a id="request-and-credential-failures"></a>
### 请求和凭据失败

```kusto
AppTraces
| where TimeGenerated >= ago(1h)
| where _ResourceId =~ "<application-insights-resource-id>"
    and AppRoleName == "<function-role-name>"
| extend Event = parse_json(Message)
| where tostring(Event.logType) == "service"
| where tostring(Event.eventName) in
    ("request_failed", "unexpected_error")
| summarize EstimatedEvents = sum(tolong(coalesce(ItemCount, 1)))
    by EventName = tostring(Event.eventName),
       FailureStage = tostring(Event.failureStage),
       FailureReason = tostring(Event.failureReason),
       bin(TimeGenerated, 5m)
| order by TimeGenerated asc
```

凭据获取失败在失败请求上具有 `failureStage=provider_credentials` 和 `failureReason=credential_unavailable`。
通过受控实时测试单独验证提供商授权。

此前的 `provider_credential_resolution_failed` 事件包含安全的 `aadstsCode`（.NET 中为 `AadstsCode`）。
请参阅[凭据诊断](LOGGING%20-%20zh-CN.md#credential-diagnostics)。
不要将它与 `request_failed` 计为两个失败请求，也不要启用原始 SDK/正文日志记录。

<a id="runtime-specific-log-discovery"></a>
<a id="runtime-log-formats"></a>
## 运行时日志格式

| 运行时 | 完成事件 | 要验证的内容 |
| --- | --- | --- |
| JavaScript | JSON `request_completed` 服务事件 | 解析 `Message` 并使用 camelCase 字段，例如 `httpStatus` 和 `result`。 |
| Python | 带有日志额外属性的消息 `OTP request completed` | 检查 `event_name`、`result` 和 `httpStatus` 是否出现在 `Properties` 中。 |
| .NET | 事件 `request_completed` (1401)，消息以 `Request completed: HTTP` 开头 | 检查 `Result`、`HttpStatus`、`ElapsedMs` 和请求作用域字段是否出现在 `Properties` 中。 |

发现属性名称而不返回消息正文：

```kusto
AppTraces
| where TimeGenerated >= ago(1h)
| where _ResourceId =~ "<application-insights-resource-id>"
    and AppRoleName == "<function-role-name>"
| mv-expand PropertyName = bag_keys(Properties)
| summarize StoredRows = count() by PropertyName = tostring(PropertyName)
| order by StoredRows desc
```

导出器配置可能重命名或移除结构化属性。创建警报前，请验证一次受控的非生产调用。
有关事件顺序、标识符和安全字段，请参阅[日志字段参考](LOGGING%20-%20zh-CN.md)。

<a id="multiple-deployments"></a>
## 多个部署

如果部署共享工作区，则查询一次 `AppRequests` 并按 `_ResourceId` 和 `AppRoleName` 分组。
对于独立的工作区，请使用显式引用并为每个分支添加标签：

```kusto
union
    (workspace("<workspace-a-id>").AppRequests
     | where TimeGenerated >= ago(1h)
     | where _ResourceId =~ "<insights-a-resource-id>"
         and AppRoleName == "<role-a>" and Name == "<request-name-a>"
     | extend Region = "region-a"),
    (workspace("<workspace-b-id>").AppRequests
     | where TimeGenerated >= ago(1h)
     | where _ResourceId =~ "<insights-b-resource-id>"
         and AppRoleName == "<role-b>" and Name == "<request-name-b>"
     | extend Region = "region-b")
| extend Weight = tolong(coalesce(ItemCount, 1))
| summarize Requests = sum(Weight),
    Failed = sumif(Weight, Success == false),
    UnknownOutcome = sumif(Weight, isnull(Success)),
    P95Ms = percentilew(DurationMs, Weight, 95),
    P99Ms = percentilew(DurationMs, Weight, 99)
    by Region, _ResourceId, AppRoleName, bin(TimeGenerated, 5m)
| extend FailurePct = 100.0 * Failed / Requests
| order by TimeGenerated asc, Region asc
```

不要对区域百分比或百分位数取平均值。保持无法访问的工作区和查询错误可见。
一个正常区域不能掩盖另一区域的数据缺失或失败。

<a id="missing-telemetry"></a>
### 遥测缺失

当列出的每个部署都应收到请求时，请使用显式的预期清单。
此示例将两个工作区筛选到相同的已观察请求名称：

```kusto
let Expected = datatable(Region:string, Component:string, Role:string)
[
    "region-a", "<insights-a-resource-id>", "<role-a>",
    "region-b", "<insights-b-resource-id>", "<role-b>"
]
| extend Component = tolower(Component);
let Observed =
    union workspace("<workspace-a-id>").AppRequests,
          workspace("<workspace-b-id>").AppRequests
    | where TimeGenerated between (ago(20m) .. ago(5m))
    | where Name == "<request-name>"
    | summarize StoredRows = count(), LastSeen = max(TimeGenerated)
        by Component = tolower(_ResourceId), Role = AppRoleName;
Expected
| join kind=leftouter Observed on Component, Role
| extend StoredRows = coalesce(StoredRows, tolong(0))
| extend MissingTelemetry = StoredRows == 0
| project Region, Component, Role, StoredRows, LastSeen, MissingTelemetry
```

用于警报时，追加 `| where MissingTelemetry`，并在表行数大于零时触发。
仅在预期有流量或经过授权的计划测试时使用。空闲部署没有请求行可能是正常情况。

<a id="alerts"></a>
## 警报

1. 在 **Azure Monitor > Alerts > Action groups**（Azure Monitor > 警报 > 操作组）中，[创建并测试通知路由][action-groups]。
2. 为每个明确的运维条件创建一条规则。
3. 在正常、失败和空数据时段预览查询。
4. 在非生产环境中测试触发、通知和解决。
5. 记录负责人、严重性、阈值、维护流程和操作手册。

| 初始警报 | 作用域和条件 |
| --- | --- |
| 请求失败 | 五分钟 `AppRequests` 汇总，具有最小请求数以及基于正常流量的阈值。 |
| 高延迟 | 五分钟请求汇总，具有经过审查的 p95 阈值和最小请求数。 |
| JavaScript 凭据失败 | 15 分钟窗口内 `failureStage=provider_credentials` 的 `request_failed` 事件。 |
| 区域遥测缺失 | 筛选为 `MissingTelemetry` 的预期清单查询。 |
| 证书或凭据续订 | 独立的清单提醒和获批的续订操作手册。 |

对于 KQL 规则，请使用 [Custom log search（自定义日志搜索）][log-alerts]，并验证规则标识可以读取每个工作区。
仅在确认信号存在于已部署的 FC1 或 EP1 计划上后使用 Function 指标。
根据实测流量和成本调整所有示例阈值。

<a id="certificate-credential-and-cost-ownership"></a>
<a id="operational-ownership"></a>
### 运维责任

为证书续订、提供商凭据、警报路由、遥测保留和成本指定负责人。
遵循[证书生命周期操作手册](../setup/docs/README.md#encryption-certificate-lifecycle)。
新的 Key Vault 证书版本不会自动更新 Function 固定的引用或 Microsoft Entra ID 注册。

在部署后创建警报规则、通知路由和证书联系人。
成本预算会发出通知，但不会停止支出。

<a id="workbook"></a>
## 工作簿

<a id="6-build-a-shared-operations-workbook"></a>

要创建[运维工作簿][workbooks]，请对以下内容使用已验证的查询：

- 请求量、失败百分比和 p95/p99 延迟
- 预期部署和最后观察到的状态
- 已验证的运行时完成事件和凭据事件
- 当前警报、部署版本和负责人

将每个面板绑定到选定的时间和资源作用域。不要将空面板显示为正常。
工作簿读取者仍需访问底层数据。

<a id="7-availability-authenticated-functions-and-fc1"></a>
<a id="availability"></a>
## 可用性

保持 `SendOtp` 受 Easy Auth 保护。未经身份验证的 `401` 或 `403` 确认的是拒绝，而非终结点可用性。

受支持的端到端检查使用经过授权的调用方、有效的加密评估请求，以及不记录 nonce 的 nonce 验证。
评估不测试提供商接受或传送。实时检查需要单独批准、受控接收方和成本限制。

FC1 可以缩减到零。空闲时段可能没有请求日志，首个经过授权的请求可能包含冷启动延迟。
频繁探测可能同时改变成本和观察到的延迟。

<a id="9-sampling-ingestion-gaps-privacy-and-validation"></a>
<a id="collection-and-data-quality"></a>
## 收集和数据质量

- **数据缺失不等于成功。**检查资源作用域、角色名称、表、时间范围、访问权限、数据引入延迟、筛选器、采样、上限、保留和导出器配置。
- **采样会改变计数。**可用时使用 `ItemCount`。加权总数仍是估计值。
- **管道有所不同。**主机请求、工作进程日志、资源指标、诊断和 Microsoft Entra ID 登录是独立的数据源。
- **保护客户数据。**不要收集电话号码、OTP、正文、加密有效负载、令牌、凭据、私钥、nonce 或原始提供商响应。
- **测试监视器。**在非生产环境中验证查询、规则标识、操作组、通知、解决和数据缺失行为。

有关管道设置和数据引入缺失检查，请使用 [Application Insights](APPLICATION-INSIGHTS%20-%20zh-CN.md)。
有关终结点失败，请使用[故障排除](../setup/docs/Troubleshooting.md#after-deployment-triage)。

[action-groups]: https://learn.microsoft.com/azure/azure-monitor/alerts/action-groups
[log-alerts]: https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-create-log-alert-rule
[workbooks]: https://learn.microsoft.com/azure/azure-monitor/visualize/workbooks-overview
