<a id="estimate-provider-and-azure-hosting-costs"></a>
# 估算提供商费用和 Azure 托管费用

[文档](README.md) | [部署指南](GETTING-STARTED%20-%20zh-CN.md) | [托管计划](../setup/docs/README.md#service-plan-selection)

在接入提供商之前估算短信和语音流量。报表按国家/地区呼叫代码对最近的
身份验证步骤进行分组。应用提供商费率来估算电信预算。
本指南还介绍在估算提供商集成的独立托管费用时
需要纳入的 Azure 资源。

本指南将估算分为两部分：

1. 基于估算的短信和语音请求量计算电信提供商费用。
2. 运行和监视提供商集成所需的 Azure 托管费用。

<a id="1-estimate-telecom-provider-costs"></a>
## 1. 估算电信提供商费用

> [!IMPORTANT]
> 这不是账单报表。请与提供商确认重试、消息分段、
> 目标位置、税费、其他费用和定价。

| 步骤 | 任务 |
| --- | --- |
| 1 | [准备访问权限](#prerequisites) |
| 2 | [生成报表](#generate-the-activity-report) |
| 3 | [计算估算值](#convert-activity-into-a-cost-estimate) |
| 4 | [确认提供商费率](#confirm-provider-rates) |

报表使用 `authenticationDetails`，该字段目前通过
[Microsoft Graph beta API](https://learn.microsoft.com/en-us/graph/api/resources/authenticationdetail?view=graph-rest-beta) 提供。
每次进行规划之前，请检查 beta API 和脚本。脚本将脱敏后的末尾
数字与已注册的电话方法匹配，以推导呼叫代码。

<a id="prerequisites"></a>
### 先决条件

在安全的管理员工作站上使用 PowerShell 7 运行脚本。登录
帐户必须获准同意或使用以下 Microsoft Graph 委派权限：

- `AuditLog.Read.All`
- `UserAuthenticationMethod.Read.All`

读取其他用户的电话方法需要
[受支持的 Microsoft Entra ID 角色](https://learn.microsoft.com/en-us/graph/api/authentication-list-phonemethods?view=graph-rest-1.0#permissions)。
身份验证管理员会收到脱敏后的电话号码。无法解析的呼叫代码显示为 `Unknown`。

访问权限还取决于 Microsoft Entra ID 许可、角色和保留期限。脚本导出
汇总的呼叫代码、方法和计数，而不是完整电话号码。请保护输出。

从私有工作文件夹运行脚本。CSV 会保存在该文件夹中。

<a id="generate-the-activity-report"></a>
### 生成活动报表

脚本会安装所需模块、查找短信和语音身份验证步骤、将脱敏
详细信息与已注册的电话方法匹配，并对结果进行分组。默认时间范围为最近
七天；请在可用的登录记录保留期限内调整时间范围。

```powershell
$ErrorActionPreference = 'Stop'

# 1. Install required modules if they are missing
"Microsoft.Graph.Beta.Reports", "Microsoft.Graph.Identity.SignIns" |
    Where-Object { -not (Get-Module -ListAvailable $_) } |
    ForEach-Object {
        Install-Module $_ -Scope CurrentUser -Force -AllowClobber | Out-Null
    }

# 2. Connect to Graph API
Connect-MgGraph `
    -Scopes "AuditLog.Read.All", "UserAuthenticationMethod.Read.All" |
    Out-Null

# 3. Choose the reporting window in UTC
$endUtc = [DateTime]::UtcNow
$start = $endUtc.AddDays(-7).ToString("yyyy-MM-ddTHH:mm:ssZ")
$end = $endUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")

# 4. Cache registered phone methods and resolve masked sign-in details
$phoneMethodsByUser = @{}

$activity = Get-MgBetaAuditLogSignIn `
    -Filter "createdDateTime ge $start and createdDateTime le $end" `
    -All `
    -ErrorAction Stop |
    ForEach-Object {
        $signIn = $_
        $phoneDetails = @(
            $signIn.AuthenticationDetails |
                Where-Object {
                    $_.AuthenticationMethod -in "SMS", "Text message", "Voice"
                }
        )

        if ($phoneDetails.Count -gt 0) {
            if ([string]::IsNullOrWhiteSpace($signIn.UserId)) {
                $registeredMethods = @()
            }
            else {
                if (-not $phoneMethodsByUser.ContainsKey($signIn.UserId)) {
                    $phoneMethodsByUser[$signIn.UserId] = @(
                        Get-MgUserAuthenticationPhoneMethod `
                            -UserId $signIn.UserId `
                            -ErrorAction Stop
                    )
                }

                $registeredMethods = $phoneMethodsByUser[$signIn.UserId]
            }

            $phoneDetails |
            ForEach-Object {
                $authenticationDetail = $_
                $authenticationMethod = if (
                    $authenticationDetail.AuthenticationMethod -in "SMS", "Text message"
                ) {
                    "SMS"
                }
                else {
                    "Voice"
                }

                $visibleDigits = $authenticationDetail.AuthenticationMethodDetail -replace '\D', ''

                $matchingMethods = @(
                    $registeredMethods |
                        Where-Object {
                            $registeredDigits = $_.PhoneNumber -replace '\D', ''
                            $supportsMethod = (
                                $authenticationMethod -eq "Voice" -or
                                $_.PhoneType -in "mobile", "alternateMobile"
                            )

                            $supportsMethod -and
                            $visibleDigits.Length -ge 2 -and
                            $registeredDigits.EndsWith($visibleDigits)
                        }
                )

                $callingCode = if (
                    $matchingMethods.Count -eq 1 -and
                    $matchingMethods[0].PhoneNumber -match '^\s*(\+\d{1,3})(?:\s|$)'
                ) {
                    $Matches[1]
                }
                else {
                    "Unknown"
                }

                [PSCustomObject]@{
                    CountryCallingCode = $callingCode
                    AuthenticationMethod = $authenticationMethod
                }
            }
        }
    }

# 5. Group and count by calling code and authentication method
$report = $activity |
    Group-Object CountryCallingCode, AuthenticationMethod |
    ForEach-Object {
        [PSCustomObject]@{
            CountryCallingCode   = $_.Group[0].CountryCallingCode
            AuthenticationMethod = $_.Group[0].AuthenticationMethod
            EstimatedRequests    = $_.Count
        }
    } |
    Sort-Object CountryCallingCode, AuthenticationMethod

# 6. Display and export the aggregated report
$report | Format-Table -AutoSize
$report | Export-Csv -LiteralPath .\SMS_Voice_SignIns_By_Calling_Code.csv -NoTypeInformation -NoClobber
```

脚本接受 `SMS`、`Text message` 和 `Voice`，然后将文本消息统一为 `SMS`。

对于 `+x XXXXXXXX90` 这样的脱敏值，脚本会将可见的后缀与一个已注册
方法匹配，并提取其呼叫代码。

短信使用 `mobile` 和 `alternateMobile` 注册项。语音可以使用任意电话类型。
当无法找到唯一匹配时，报表会使用 `Unknown` 而不是猜测。请检查该项总数。

脚本不使用登录地理位置。大型租户应考虑 Microsoft Graph
限流和执行时间。遇到错误时会停止生成报表，而不是返回部分结果。

Microsoft Graph
[list signIns API 文档](https://learn.microsoft.com/en-us/graph/api/signin-list?view=graph-rest-1.0&tabs=http)
指出：**“最大和默认页面大小为 1,000 个对象，默认情况下首先返回
最近的登录。仅提供 Microsoft Entra ID 默认保留期限内发生的
登录事件。”** 选择更早的
`$start` 日期并不能访问可用保留期限之外的事件。

<a id="convert-activity-into-a-cost-estimate"></a>
### 将活动转换为费用估算

导出的报表为每个呼叫代码和身份验证方法提供一行。
它将每个短信或语音身份验证步骤计为一个估算请求：

```text
Estimated SMS/voice requests = matching authentication-step count
Estimated cost               = estimated requests x provider price per request
Projected cost               = estimated cost x projected days / observed days
```

例如，如果报表涵盖 30 天且包含 10,000 个匹配的身份验证
步骤：

```text
Estimated SMS/voice requests = 10,000
```

将提供商针对各目标位置的费率应用于这些估算请求。如果费率因目标位置、
发送方类型、路由或消息类别而不同，请使用单独的行。为
增长、重试和季节性峰值预留余量。

<a id="confirm-the-final-estimate-with-your-provider"></a>
<a id="confirm-provider-rates"></a>
### 确认提供商费率

请与提供商确认以下事项：

- 各国际呼叫代码如何映射到提供商的目标位置定价。
- 国家/地区和运营商覆盖范围、发送方注册以及特定路由的费率。
- 短信分段规则，包括 Unicode 和超过一个分段的消息。
- 最低承诺用量、用量阶梯、税费、监管费用和其他附加费。
- 失败、拒绝、重试或重复提交的收费。
- 针对身份验证策略和用户，短信发送量与登录次数的预期比率。

部署后，将估算值与提供商账单及获批的运营
遥测进行比较。不要将此报表视为消息提交、接受、送达
或提供商开票金额的证明。

<a id="2-estimate-azure-hosting-costs"></a>
## 2. 估算 Azure 托管费用

电信提供商费用和 Azure 托管费用是分开的。估算接收身份验证请求、
调用提供商并返回结果所需的 Azure
资源。使用 [Azure 定价计算器](https://azure.microsoft.com/pricing/calculator/)
确认部署区域和协议对应的当前价格。价格、免费额度
和服务功能可能变化，因此不要将旧估算值作为获批预算。

<a id="choose-the-deployed-hosting-plan"></a>
### 选择部署的托管计划

引导式设置提供两种计划：

| 计划 | 费用考虑因素 |
| --- | --- |
| Flex Consumption (`FC1`) | 按需计算，每个实例为 2048 MB，始终就绪实例数为零。应用符合条件的免费用量额度，然后估算执行次数和 GB 秒数。 |
| Premium (`EP1`) | 一个预热实例，配置的弹性工作实例上限为三个。即使终结点空闲，也要计入基准费用。 |

使用[设置配置](../setup/docs/README.md#service-plan-selection)和当前
区域价格。在试点期间测量执行时长和遥测量。

<a id="include-supporting-resources"></a>
### 纳入配套资源

| Azure 资源 | 在提供商集成中的用途 | 主要费用驱动因素 |
| --- | --- | --- |
| Azure Functions 托管 | 验证并解密请求、调用配置的提供商并返回结果。 | 所选计划、请求量、执行时长、内存和实例数。 |
| Function App | 托管应用程序及其 HTTPS 终结点。 | 没有单独的基础费用；计算费用通过所选 Functions 托管计划收取。 |
| Application Insights 和 Log Analytics | 提供运营监视、请求诊断、提供商延迟、故障数据和故障排除遥测。 | 遥测量和保留期限。 |
| 存储帐户 | 存储 Function 主机信息和部署包。设置使用 Standard LRS 存储。 | 存储容量和事务数。 |
| Key Vault | 保存加密证书及其私钥支持机密。 | 证书和机密操作。 |
| 出站带宽 | 承载 Azure Functions 与提供商之间的 API 请求和响应。 | 超过适用 Azure 额度的出站数据。提供商 API 有效负载通常在这方面用量很小。 |

在创建估算之前收集以下输入：

- 每月短信和语音身份验证请求量，包括身份验证、注册、
  恢复和测试流量。
- 平均 Function 执行时长，包括提供商 API 延迟。
- 预期的重试和流量增长余量。
- Function 内存分配和每个请求生成的运营日志量。
- 部署区域和所选托管计划。
- Azure 定价、折扣、免费额度、税费和货币。

在整个估算中一致地使用调整后的请求量：

```text
Adjusted monthly requests = monthly authentication requests x planning multiplier
Execution GB-seconds      = adjusted monthly requests x execution seconds x memory in GB
Monitoring data in GB     = adjusted monthly requests x logging KB per request / 1,048,576
Estimated Azure total     = Functions + monitoring + storage + Key Vault
                            + outbound bandwidth
```

应用 Azure 定价计算器中的当前服务费率和免费额度，而不是
在估算中嵌入固定费率。员工数量不能适当地替代
请求量。峰值流量决定所需容量，而每月请求
量、执行时长和遥测量决定了大部分按用量费用。

验证所选计划的冷启动和实时请求延迟。在试点后复查估算，
包括 Azure 用量、提供商发票和遥测保留期限。
设置预算警报并指定费用负责人；预算通知不会停止支出。
