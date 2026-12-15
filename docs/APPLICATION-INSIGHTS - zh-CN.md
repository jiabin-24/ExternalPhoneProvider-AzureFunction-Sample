<a id="application-insights"></a>
# Application Insights

[文档](README.md) | [监视查询](MONITORING%20-%20zh-CN.md) | [日志字段](LOGGING%20-%20zh-CN.md)

使用本指南了解数据收集并诊断遥测缺失问题。
引导式设置将 Function App 连接到 Application Insights 和 Log Analytics 工作区。

<a id="collection"></a>
## 数据收集

**Functions 主机**记录调用遥测。**语言工作进程**执行处理程序并写入应用程序日志。
调查记录缺失问题时，请检查这两个层面。

| 运行时 | 存储库中的配置 | 部署后检查内容 |
| --- | --- | --- |
| [JavaScript](../javascript/host.json) | 主机 Application Insights 收集；请求不参与采样 | 跟踪中的 JSON 服务事件以及可用的依赖项覆盖情况 |
| [C#](../dotnet/host.json) | 主机 OpenTelemetry 模式；应用程序事件使用 `ILogger` | 工作进程日志收集、作用域字段、依赖项和异常 |
| [Python](../python/host.json) | 主机 Application Insights 收集；请求不参与采样 | 应用程序跟踪以及保留了哪些结构化日志属性 |

收集行为取决于运行时配置、导出器、筛选器和采样。
创建基于事件的警报前，请验证[已部署的日志格式](MONITORING%20-%20zh-CN.md#runtime-log-formats)。

如需更改检测，请遵循所选运行时的
[Azure Functions OpenTelemetry 指南](https://learn.microsoft.com/azure/azure-functions/opentelemetry-howto)。

<a id="signals-tables-and-metrics-are-different-things"></a>
<a id="signals-and-tables"></a>
## 信号和表

在关联的 **Log Analytics 工作区**中运行本存储库的查询，Application Insights 在其中使用以下表名：

| 信号 | 表 | 解释 |
| --- | --- | --- |
| HTTP 请求 | `AppRequests` | 调用持续时间、结果代码、成功状态、角色和操作 |
| 应用程序日志 | `AppTraces` | 消息、严重性和导出的属性 |
| 已检测的出站调用 | `AppDependencies` | 依赖项覆盖情况取决于活动的运行时管道 |
| 捕获的异常 | `AppExceptions` | 已处理的失败也可能以经过脱敏的应用程序日志形式出现 |

Easy Auth 可以在调用前拒绝请求。HTTP 成功和提供商接受请求与接收方实际收到消息是不同的概念。
Microsoft Entra ID 登录日志是另一个[数据源](SIGN-IN-MONITORING%20-%20zh-CN.md)。

请参阅 [Application Insights 数据模型](https://learn.microsoft.com/azure/azure-monitor/app/data-model-complete)
和 [Functions 监视参考](https://learn.microsoft.com/azure/azure-functions/monitor-functions-reference)。

<a id="single-region-configuration"></a>
<a id="single-region"></a>
## 单区域

1. 在 Function App 上，确认 `APPLICATIONINSIGHTS_CONNECTION_STRING` 选择了预期的 Application Insights 资源。
2. 在 Application Insights 上，确认关联的工作区。
3. 检查 Function 标识的数据引入访问权限。
4. 检查主机和工作进程的日志级别、导出器以及采样。
5. 运行一次经过授权的评估，等待数据引入延迟后查询 `AppRequests` 和 `AppTraces`。
6. 使用受控的实时请求单独验证提供商路径。

<a id="ingestion-identity"></a>
### 数据引入标识

设置模板配置以下内容：

- `APPLICATIONINSIGHTS_AUTHENTICATION_STRING=Authorization=AAD`。
- Function 的系统分配托管标识。
- Application Insights 资源上的 **Monitoring Metrics Publisher** 角色。
- `DisableLocalAuth: true`。

连接字符串选择目标；托管标识对数据引入进行身份验证。
出站提供商标识是独立的。

如果数据缺失，请检查目标、角色分配及其传播、导出器、筛选器、采样、DNS 和网络访问。
工作区查询访问权限与数据引入访问权限是分开的。

请参阅 [Functions 收集配置](https://learn.microsoft.com/azure/azure-functions/configure-monitoring)
和 [Microsoft Entra 身份验证的数据引入](https://learn.microsoft.com/azure/azure-monitor/app/azure-ad-authentication)。

<a id="multiple-deployments"></a>
## 多个部署

记录每个 Function App、Application Insights 组件、工作区、运行时和负责人。
独立验证每个部署的数据收集。
在[跨工作区查询](MONITORING%20-%20zh-CN.md#multiple-deployments)中使用显式资源和角色筛选器。

<a id="coverage-checks"></a>
## 覆盖情况检查

发出经过授权的请求后，在关联工作区中运行以下查询。

<a id="requests"></a>
### 请求

```kusto
AppRequests
| where TimeGenerated > ago(1h)
| summarize StoredRows = count(),
    RepresentedRequests = sum(tolong(coalesce(ItemCount, 1))),
    Latest = max(TimeGenerated)
    by _ResourceId, AppRoleName, Name, ResultCode, Success
| order by Latest desc
```

<a id="dependencies"></a>
### 依赖项

```kusto
AppDependencies
| where TimeGenerated > ago(1h)
| summarize StoredRows = count(), Latest = max(TimeGenerated)
    by _ResourceId, AppRoleName, DependencyType, Success
| order by Latest desc
```

<a id="logs"></a>
### 日志

```kusto
AppTraces
| where TimeGenerated > ago(1h)
| summarize StoredRows = count(), Latest = max(TimeGenerated)
    by _ResourceId, AppRoleName, SeverityLevel
| order by Latest desc
```

空结果并不能证明系统正常。请检查作用域、时间范围、预期流量、访问权限、筛选器和数据引入。
提供 `ItemCount` 时，它表示采样权重。

<a id="privacy-and-retention"></a>
## 隐私和保留

不要将电话号码、OTP、正文、加密有效负载、nonce、令牌、凭据、私钥和原始提供商响应写入遥测。
检查自动捕获的 URL 和异常文本。

限制查询和导出访问权限。有意识地设置保留期限和每日上限；达到上限可能造成监视缺口。
使用[监视指南](MONITORING%20-%20zh-CN.md#collection-and-data-quality)持续检查数据收集。
