<a id="monitor-microsoft-entra-id-sign-ins"></a>
# 监视 Microsoft Entra ID 登录

[文档](README.md) | [Function 监视](MONITORING%20-%20zh-CN.md)

登录记录解释标识活动。请通过各自的数据源监视 Function 执行、提供商接受和传送。

| 任务 | 从这里开始 |
| --- | --- |
| 调查一次登录 | [查找登录](#find-a-sign-in) |
| 创建持续警报 | [设置监视](#set-up-monitoring) |
| 选择首批警报 | [推荐的监视器](#recommended-monitors) |
| 修复数据缺失或静默问题 | [收集运行状况](#collection-health) |
| 检查字段和查询设计 | [查询参考](#query-reference) |

<a id="recommended-monitors"></a>
## 推荐的监视器

选择确切的租户、应用程序、服务主体、托管标识和资源 ID。
显示名称可能变化，不适合作为可靠的警报筛选器。

<a id="integration-sign-in-failures"></a>
### 集成登录失败

- **表：**`AADServicePrincipalSignInLogs` 和 `AADManagedIdentitySignInLogs`
- **作用域：**源租户中的已知标识和预期资源
- **通知条件：**重复或异常失败
- **首先检查：**错误代码、上次成功、凭据、联合、权限、预期计划、令牌缓存和收集运行状况

<a id="credential-and-permission-changes"></a>
### 凭据和权限更改

- **表：**`AuditLogs`
- **作用域：**集成的应用程序和服务主体对象 ID
- **通知条件：**意外的、成功完成的凭据、同意、权限、信任或服务主体更改
- **首先检查：**执行者、目标、时间、获批维护、结果和已更改的属性名称

<a id="repeated-user-sign-in-failures"></a>
### 重复的用户登录失败

- **表：**交互式登录使用 `SigninLogs`，后台令牌或会话失败使用 `AADNonInteractiveUserSignInLogs`
- **作用域：**面向客户的应用和源租户
- **通知条件：**重复发生的错误或高于正常基线的失败
- **首先检查：**整体结果、最近的应用或策略更改，以及后续恢复记录

保持各数据流独立。成功的身份验证步骤不意味着完整登录成功。
根据具有代表性的流量设置阈值，而不是使用通用的示例值。

<a id="1-choose-your-tenant-and-access"></a>
<a id="find-a-sign-in"></a>
## 查找登录

<a id="1-choose-the-tenant"></a>
### 1. 选择租户

1. 打开 [Microsoft Entra 管理中心](https://entra.microsoft.com)。
2. 在 **Settings > Directories + subscriptions**（设置 > 目录 + 订阅）中，选择用户登录的租户。
3. 从 **Overview**（概述）记录其 **Tenant ID**（租户 ID）。
4. 申请 **Reports Reader** 角色以查看活动日志。工作区访问权限是独立的。

登录租户可能不同于托管 Function 的租户。外部租户使用与员工租户不同的导出设置。

<a id="2-find-one-sign-in"></a>
<a id="2-review-the-record"></a>
### 2. 检查记录

1. 打开 **Entra ID > Monitoring & health > Sign-in logs**（Entra ID > 监视和运行状况 > 登录日志）。
2. 按日期和应用程序筛选，然后打开一条获准查看的记录。
3. 在 **Basic info**（基本信息）中检查应用程序、应用程序 ID、资源、结果和时间。
   保留应用程序的客户端 ID，用于后续筛选。
4. 在 **Authentication Details**（身份验证详细信息）中检查每种方法、步骤结果和策略上下文。

![Microsoft Entra ID 登录活动详细信息，其中选中了身份验证详细信息，两个 Previously satisfied 步骤标记为 true](images/sign-in-monitoring/sign-in-activity-details-authentication.png)

*Microsoft Entra ID 示例来自
[Microsoft 的活动详细信息说明](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/concept-sign-in-log-activity-details#authentication-details)。
[原始截图](https://github.com/MicrosoftDocs/entra-docs/blob/927efa819a6f89a40b39b178d702b30f49b63f00/docs/identity/monitoring-health/media/concept-sign-in-log-activity-details/sign-in-activity-details-authentication.png)，
Copyright (c) Microsoft Corporation。门户布局可能有所不同。*

`Previously satisfied` 不能证明发生了新的电话质询或提供商发送。
使用[登录错误指南](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/howto-troubleshoot-sign-in-errors)
检查整体结果。对于终结点或提供商问题，请使用
[Function 监视](MONITORING%20-%20zh-CN.md#runtime-specific-log-discovery)。

<a id="set-up-monitoring"></a>
## 设置监视

<a id="3-export-logs-for-ongoing-monitoring"></a>
<a id="3-export-the-required-logs"></a>
### 3. 导出所需日志

对于**员工租户**，请准备：

- Microsoft Entra ID 中的 Security Administrator 角色
- Azure 订阅和 Log Analytics 工作区
- 配置目标所需的 Azure 访问权限

对于**外部租户**，请遵循
[External ID Azure Monitor 设置](https://learn.microsoft.com/en-us/entra/external-id/customers/how-to-azure-monitor#prerequisites)。
工作区通过员工租户托管，可能需要 Azure Lighthouse 委派。

然后：

1. 在源租户中打开 **Entra ID > Monitoring & health > Diagnostic settings**（Entra ID > 监视和运行状况 > 诊断设置）。
2. 与现有设置的负责人一起检查这些设置。
3. 添加或编辑设置，并选择 **Send to Log Analytics workspace**（发送到 Log Analytics 工作区）。
4. 选择下面的监视器所需的类别。
5. 保存，重新打开设置，并确认目标。

![Microsoft Entra 管理中心，其中突出显示了监视和运行状况、诊断设置以及添加诊断设置](images/sign-in-monitoring/diagnostic-settings-start.png)

*Microsoft Entra 管理中心示例来自
[Microsoft 的诊断设置说明](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/howto-configure-diagnostic-settings#how-to-access-diagnostic-settings)。
[原始截图](https://github.com/MicrosoftDocs/entra-docs/blob/927efa819a6f89a40b39b178d702b30f49b63f00/docs/identity/monitoring-health/media/howto-configure-diagnostic-settings/diagnostic-settings-start.png)，
Copyright (c) Microsoft Corporation。可用类别和菜单可能有所不同。*

| 诊断类别 | 工作区表 |
| --- | --- |
| `SignInLogs` | `SigninLogs` |
| `NonInteractiveUserSignInLogs` | `AADNonInteractiveUserSignInLogs` |
| `ServicePrincipalSignInLogs` | `AADServicePrincipalSignInLogs` |
| `ManagedIdentitySignInLogs` | `AADManagedIdentitySignInLogs` |
| `AuditLogs` | `AuditLogs` |

首次导出不会立即完成，也不会回填所有门户历史记录。
设置警报窗口前，请记录观察到的到达延迟。

<a id="4-check-your-data-and-choose-a-query"></a>
<a id="4-confirm-the-data"></a>
### 4. 确认数据

1. 打开 **Log Analytics workspace > Logs**（Log Analytics 工作区 > 日志）。
2. 找到选定的表并预览最近的记录。
3. 将 `AADTenantId` 和 `AppId` 与源租户和应用程序客户端 ID 核对。
4. 使用表架构验证结果类型和 ID。
5. 从 [Azure Monitor 查询集合](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/queries/signinlogs)中选择官方查询。
6. 在聚合前添加租户和应用程序筛选器。
7. 在正常、高峰和静默时段运行查询，然后将其连同作用域和基线一起保存。

没有匹配行并不表示正常。请检查目标、类别、时间范围、访问权限、源活动和数据引入延迟。

对于首个警报，官方 **Failed Signin reasons**（登录失败原因）查询是有用的起点。
`ResultType` 在 `SigninLogs` 中是字符串。单独处理空结果，不要混淆身份验证代码和提供商 HTTP 状态代码。

<a id="5-create-your-first-alert"></a>
<a id="5-create-the-alert"></a>
### 5. 创建警报

1. 在 **Azure Monitor > Alerts > Create > Alert rule**（Azure Monitor > 警报 > 创建 > 警报规则）中，选择工作区作为作用域。
2. 选择 **Custom log search**（自定义日志搜索），粘贴保存的查询，并检查 **Preview**（预览）。
3. 将警报度量与查询输出匹配。汇总查询需要使用其数值列。
4. 根据实测基线和数据引入延迟选择窗口、评估频率、阈值及数据缺失行为。
5. 选择或创建操作组，并验证每个接收方。
6. 选择可以读取工作区的查询标识。
7. 如果必须在创建后授予访问权限，则以禁用状态创建规则，待角色传播和测试后再启用。

创建警报需要工作区读取权限、规则写入权限和操作组访问权限。
操作员成功执行交互式查询并不能证明警报标识可以读取数据。

<a id="6-test-then-hand-over"></a>
<a id="6-test-and-hand-over"></a>
### 6. 测试并移交

1. 测试操作组，并确认团队收到通知。
2. 使用获准查看的现有记录测试临时的非生产规则。
3. 验证触发和解决，然后删除临时设置。
4. 不要通过生成实时 OTP、反复输入错误代码或更改生产策略来创建数据。
5. 记录工作区、查询、规则、标识、操作组、阈值、负责人和支持渠道。
6. 添加独立的收集运行状况检查。

仅在这些检查通过后启用持续通知。

<a id="optional-reference"></a>
<a id="query-reference"></a>
## 查询参考

<a id="ids-and-results"></a>
### ID 和结果

| 需求 | 使用 |
| --- | --- |
| 源租户 | `AADTenantId` |
| 应用程序客户端 | `AppId` |
| 服务主体对象 | `ServicePrincipalId` |
| 目标资源 | 检查表架构后使用 `ResourceIdentity` 或 `ResourceServicePrincipalId` |
| 整体结果 | `ResultType`、`ResultSignature` 和 `ResultDescription` |
| 审核目标 | `TargetResources` 对象 ID 和类型 |

不要仅使用显示名称限定作用域。标准工作区 `TenantId` 不是源目录 ID。
门户字段名称和 Log Analytics 列名称可能不同。

<a id="authentication-steps"></a>
### 身份验证步骤

`AuthenticationDetails` 解释步骤，但不替代整体结果。以前的令牌声明可能满足某个步骤。
方法为空或步骤数据缺失不能证明没有 MFA。

如果解析步骤数组，请将步骤数与登录数分开统计。
不要将电话标识符和原始身份验证详细信息放入共享仪表板和通知中。

<a id="audit-records"></a>
### 审核记录

使用 `ActivityDisplayName`、`ActivityDateTime`、`Result`、`ResultReason`、`InitiatedBy` 和 `TargetResources`。
匹配目标对象 ID，而不是应用程序客户端 ID。成功的审核结果表示更改已完成，而不表示已获批准。

<a id="alert-design"></a>
### 警报设计

- 在聚合前添加作用域筛选器。
- 保持交互式、非交互式、服务主体和托管标识数据流独立。
- 对齐查询时间筛选器、警报窗口和评估频率。
- 为比率警报使用最小流量计数。
- 除非确有需要，否则避免使用用户、IP、请求或关联 ID 等高基数维度。
- 限制个人数据结果和通知的访问。
- 不要根据启发式警报自动阻止用户、禁用帐户或更改策略。

<a id="monitor-ingestion-separately"></a>
<a id="collection-health"></a>
## 收集运行状况

警报静默可能意味着流量较少，也可能意味着导出已停止。单独监视收集：

1. 在实测延迟之后，将最近的门户记录与工作区记录进行比较。
2. 检查没有行、到达时间过旧、查询错误和数据引入时间戳缺失的情况。
3. 检查诊断设置、工作区访问权限、转换、限制和服务运行状况。
4. 使用正常、空和延迟窗口测试收集规则。
5. 将收集失败路由给能够修复导出或查询访问权限的负责人。

证据缺失不意味着失败减少。

<a id="privacy-licensing-and-costs"></a>
## 隐私、许可和成本

- Microsoft Entra ID 角色和 Azure RBAC 是独立的。
- 外部租户具有不同的订阅和导出安排。
- 风险和高级报告功能可能需要额外许可，并且可能不适用于外部租户。
- 登录记录可能包含个人数据。限制工作区、警报、工作簿、导出和事件访问权限。
- 有意识地设置保留和预算警报。成本控制不能替代收集运行状况监视。

计数是存储的记录数，不是唯一用户、会话、质询、发送或已传送消息数。
使用 [Function 监视](MONITORING%20-%20zh-CN.md)检查终结点执行，使用提供商报告检查传送和计费。

<a id="references"></a>
## 参考资料

- [访问 Microsoft Entra 活动日志](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/howto-access-activity-logs#prerequisites)
- [将活动日志导出到 Azure Monitor](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/howto-integrate-activity-logs-with-azure-monitor-logs)
- [诊断日志类别](https://learn.microsoft.com/en-us/entra/identity/monitoring-health/concept-diagnostic-settings-logs-options)
- [登录日志表](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/signinlogs)
- [服务主体登录表](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/aadserviceprincipalsigninlogs)
- [托管标识登录表](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/aadmanagedidentitysigninlogs)
- [创建日志搜索警报](https://learn.microsoft.com/en-us/azure/azure-monitor/alerts/alerts-create-log-alert-rule)
- [创建和测试操作组](https://learn.microsoft.com/en-us/azure/azure-monitor/alerts/action-groups)
- [Microsoft Entra 许可](https://learn.microsoft.com/en-us/entra/fundamentals/licensing#microsoft-entra-monitoring-and-health)
