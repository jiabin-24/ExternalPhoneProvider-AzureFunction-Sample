# 使用 API 设置自己的电话提供商的短信和语音服务

**适用对象：** 在自己的 Azure 订阅中部署电话提供商已发布的自带电话 (Bring Your Own Telephony，BYOT) 集成的客户。

> **您是正在构建集成的电话服务提供商？** 请改用[电话服务提供商指南：自带电话 (BYOT)](Telephony%20provider%20guide-%20Bring%20Your%20Own%20Telephony%20%28BYOT%29%20-%20zh-CN.md)。

自选电话提供商 (Choose Your Own Telephony Provider，CYOT) 是短信和语音身份验证的推荐选项。如果受支持的 CYOT 提供商能够满足贵组织的需求，应优先使用。设置说明见[使用 CYOT 提供商设置短信和语音服务](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-set-up)。仅当法规、合规或其他特定要求需要使用受支持的 CYOT 提供商之外的服务时，才使用 BYOT。使用 BYOT 时，您直接向提供商开设账户，在自己的 Azure 订阅中部署提供商已发布的集成，并配置 Microsoft Entra 将短信或语音身份验证请求路由至该提供商。

**重要：** 在遵循本指南之前，请先取得包含您的电话提供商适配器、可直接部署的集成软件包及其设置说明。提供商可使用[电话服务提供商指南：自带电话 (BYOT)](Telephony%20provider%20guide-%20Bring%20Your%20Own%20Telephony%20%28BYOT%29%20-%20zh-CN.md)准备集成。

本文介绍端到端设置流程，包括设置提供商账户、部署集成、配置身份验证方法策略，以及在投入生产之前测试体验。

## 集成的工作原理

BYOT 使用您 Azure 订阅中的 Azure Function 连接 Microsoft Entra 与电话提供商。Azure Function 处理来自 Microsoft Entra 的短信或语音请求，并将其发送给提供商进行投递。

请求流程：Microsoft Entra → 您 Azure 订阅中的 Azure Function → 您的电话提供商 → 收件人。

<a id="prerequisites"></a>
## 先决条件

开始之前，请准备：

- 包含您的电话提供商适配器、可直接部署的集成软件包及其设置说明。开始设置前，请向提供商获取这些内容。
- 一个 Microsoft Entra 员工租户。
- 一个具有有效付款方式的 Azure 订阅，用于托管集成。电话提供商账户将在步骤 1 中设置。
- PowerShell 模式的 [Azure Cloud Shell](https://learn.microsoft.com/zh-cn/azure/cloud-shell/overview)（推荐），或 PowerShell 7.0+ 和 Azure CLI 2.61+，用于部署集成。
- 一个已注册短信或语音身份验证电话号码的测试用户。

<a id="required-permissions"></a>
## 所需权限

使用具有以下权限的账户：

| **任务** | **所需访问权限** | **用途** |
| --- | --- | --- |
| 创建应用程序 | 在租户中注册应用程序的权限 | 允许设置脚本创建用于安全连接 Microsoft Entra 与集成的应用程序。 |
| 部署 Azure 资源 | 在所需范围内具有订阅所有者权限，或参与者 + 基于角色的访问控制管理员权限 | 允许设置脚本在您的订阅中部署集成。 |
| 在部署期间授予目录访问权限 | 特权角色管理员 | 允许设置脚本授予 Microsoft Entra 将请求路由至集成所需的目录权限。 |
| 读取身份验证方法策略 | 委托的 `Policy.Read.AuthenticationMethod` 权限，以及受支持的角色（例如身份验证策略管理员） | 允许设置脚本读取现有短信或语音身份验证方法配置。 |
| 更新身份验证方法策略 | 身份验证策略管理员，以及委托的 `Policy.ReadWrite.AuthenticationMethod` 权限 | 允许设置脚本配置短信或语音身份验证方法以使用集成。 |

**重要：** 开始之前，请确认 Microsoft Entra 策略允许设置脚本创建所需应用程序和凭据。如果您使用针对凭据、多租户应用或自定义应用程序 ID URI 的应用管理策略，请与 Microsoft Entra 管理员一起检查这些策略。

## 步骤 1：设置电话提供商账户

1. 直接在电话提供商处创建或登录账户，并启用您计划使用的短信或语音服务。
2. 向提供商索取设置命令、GitHub 仓库、经过测试的源代码版本、提供商 ID、支持的运行时，以及 Function 软件包下载 URL。
3. 确认提供商支持预期通道和国家/地区，并取得部署所需的所有账户设置。
4. 继续执行步骤 2，部署集成。

**重要：** 使用提供商已发布的集成软件包及其提供的设置值。您无需构建适配器；提供商应遵循[电话服务提供商指南：自带电话 (BYOT)](Telephony%20provider%20guide-%20Bring%20Your%20Own%20Telephony%20%28BYOT%29%20-%20zh-CN.md)构建和发布集成。

## 步骤 2：部署集成

使用 PowerShell 模式的 Azure Cloud Shell，运行电话提供商 GitHub 仓库中的设置脚本。

### 设置脚本的作用

设置脚本部署提供商集成，以及连接 Microsoft Entra ID 与电话提供商所需的 Azure 资源。脚本会引导您完成一些选择，然后显示完整部署计划。只有在您批准计划后才会开始创建资源。

批准后，脚本创建或使用 Microsoft Entra 应用程序，部署并保护 Azure 资源，然后应用提供商配置。部署通常需要几分钟。

您将在步骤 4 中配置身份验证方法策略。

### 费用

**重要：** 集成运行在您订阅中的 Azure 资源上，费用取决于配置和使用量。部署前，请参阅[估算电话提供商和 Azure 托管费用](COST-CALCULATOR%20-%20zh-CN.md)，以规划预算。

### 运行设置脚本

1. 登录 Azure 门户，选择顶部工具栏中的 Cloud Shell 图标（\>\_）。也可以直接访问 [https://shell.azure.com](https://shell.azure.com)。
2. 选择 PowerShell。如果 Cloud Shell 在 Bash 模式下打开，请在工具栏中选择“切换到 PowerShell”。
3. 首次使用时，选择“不需要存储账户”，选择订阅，然后选择“应用”。
4. 检出完整仓库，检查本地设置脚本和提供商配置。将仓库和源代码版本占位符替换为步骤 1 中提供商给出的值：

    ```powershell
    $repository = '<provider-organization>/<provider-repository>'
    $revision = '<provider-tested-commit-id>'
    git clone "https://github.com/$repository.git" .\provider-integration
    if ($LASTEXITCODE -ne 0) { throw 'Repository checkout failed.' }
    Set-Location .\provider-integration
    git checkout --detach $revision
    if ($LASTEXITCODE -ne 0) { throw 'Source revision checkout failed.' }
    ```

5. 运行脚本。将提供商 ID、运行时和软件包下载 URL 替换为提供商给出的值。使用提供商已发布 Function ZIP 软件包的 HTTPS 下载 URL。

    ```powershell
    .\setup\Setup-Epp.ps1 -SourceRepository $repository `
        -Provider '<provider-id>' -Language '<runtime>' `
        -PackagePath '<package-download-url>'
    ```

6. 按提示选择租户、托管订阅、应用程序、Azure 区域和托管计划。提供供应商要求的其他账户设置，然后批准部署计划。

**提示：** 根据性能需求选择区域和计划。将 Function App 部署在最接近租户 Microsoft Entra 区域的 Azure 区域。为降低延迟，可使用 Flex Consumption 计划并配置一个始终就绪实例，以避免冷启动。

7. 保存部署摘要，包括租户 ID、终结点 URL、应用程序（客户端）ID 和提供商值。完成提供商授权及配置身份验证方法策略时需要这些值。

**重要：** 离开 Cloud Shell 窗口前，请保存这些值的副本，以便完成后续设置步骤。

## 步骤 3：完成电话提供商授权

部署完成后，按照电话提供商的说明为您的账户授权集成。

1. 对于使用 Microsoft Entra OAuth 的提供商，将部署摘要中的租户 ID、应用程序（客户端）ID、预期通道和提供商值发送给提供商。提供商会授权该应用程序并将其关联至您的账户。
2. 对于使用 API 密钥的提供商，在 Azure 门户中打开 **Key Vault > Secrets**，选择提供商指定的每个密钥。选择 **New Version**，输入真实凭据，并确保新版本已启用。将凭据存储在这些 Key Vault 密钥中。
3. 完成提供商的其他要求，例如发件人注册和支持的国家/地区，并确认账户已准备好使用预期通道。

**重要：** 在配置 Microsoft Entra 将身份验证流量发送至提供商之前，先完成提供商授权和凭据设置。

<a id="step-4-update-the-authentication-method-policy"></a>
## 步骤 4：更新身份验证方法策略

使用部署摘要中的终结点 URL 和应用程序客户端 ID 配置各通道。先使用评估模式验证集成，再逐步将投递迁移至电话提供商。

**重要：** BYOT 会更新现有短信或语音身份验证方法策略，因此更改也会影响当前短信和语音用户。更新策略前，请保存“读取当前策略”步骤中返回的完整 JSON。在生产环境中，保留现有 `includeTargets`，并通过评估模式和 `migrationPercentage` 逐步推出。请在测试租户中测试目标范围更改。

### 读取当前策略

使用 [Microsoft Graph Explorer](https://developer.microsoft.com/graph/graph-explorer) 读取和更新策略。确认登录租户的 ID 与部署摘要中的租户 ID 一致。

使用相应通道的请求 URL：

| **通道** | **请求 URL** |
| --- | --- |
| 短信 | <https://graph.microsoft.com/beta/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/Sms> |
| 语音 | <https://graph.microsoft.com/beta/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/Voice> |

1. 将请求方法设置为 GET，输入相应通道的请求 URL。
2. 打开 **Modify permissions**，同意授予 `Policy.Read.AuthenticationMethod`。
3. 选择 **Run query**，保存完整 JSON 响应，作为现有策略的记录。
4. 如果同时配置短信和语音，对另一通道重复以上步骤。

**重要：** 准备更新策略时，使用已保存的响应保留现有 `includeTargets` 及其他需要保留的身份验证方法设置。

### 配置 BYOT 设置

配置以下属性：

| **属性** | **值** |
| --- | --- |
| `telecomProviderSettings.url` | 部署摘要中的终结点 URL。 |
| `telecomProviderSettings.appId` | 集成应用程序客户端 ID。 |
| `telecomProviderSettings.isEvaluationModeEnabled` | `true` 表示评估模式；`false` 表示启用电话提供商投递。 |
| `telecomProviderSettings.migrationPercentage` | 评估期间采样的符合条件的身份验证请求百分比；关闭评估模式后，表示路由至电话提供商的请求百分比。 |
| `includeTargets` | 保留现有生产配置。这些目标与现有短信或语音身份验证方法策略共享。 |

### 从评估模式开始

先使用评估模式验证集成，再迁移身份验证投递。评估模式验证终结点身份验证和请求解密；步骤 5 中的提供商投递测试验证凭据及实际短信或语音投递。

使用 `migrationPercentage` 设置评估采样百分比。

1. 将下方经过测试的短信或语音 JSON 示例填入 **Request body**。
2. 将终结点 URL 和应用程序客户端 ID 替换为您部署的值。
3. 将 `isEvaluationModeEnabled` 设置为 `true`。
4. 对于生产租户，保留已保存策略配置中的现有 `includeTargets`。使用测试租户验证不同目标范围的 BYOT。
5. 打开 **Modify permissions**，同意授予 `Policy.ReadWrite.AuthenticationMethod`，然后向相应通道的 URL 发送 PATCH 请求。
6. 使用 GET 再次读取策略，核对终结点 URL、应用程序客户端 ID、评估模式设置、迁移百分比和现有目标。
7. 完成步骤 5 中的[评估模式测试](#test-in-evaluation)。

**重要：** 以下 JSON 示例包含英文原文中的经过测试的配置值。使用前请替换终结点 URL 和应用程序客户端 ID。

用于评估时，应将示例中的 `isEvaluationModeEnabled` 从 `false` 改为 `true`。在生产租户中，保留现有短信或语音策略中的 `includeTargets`；如果需要验证不同用户或组，请使用测试租户。

短信示例：

```json
{
  "@odata.type": "#microsoft.graph.smsAuthenticationMethodConfiguration",
  "state": "enabled",
  "telecomProviderSettings": {
    "url": "<YOUR-ENDPOINT-URL>",
    "appId": "<YOUR-APPLICATION-CLIENT-ID>",
    "isEvaluationModeEnabled": false,
    "migrationPercentage": 100
  }
}
```

语音示例：

```json
{
  "@odata.type": "#microsoft.graph.voiceAuthenticationMethodConfiguration",
  "state": "enabled",
  "includeTargets": [
    {
      "verificationMode": "voiceOneTimePasscode"
    }
  ],
  "telecomProviderSettings": {
    "url": "<YOUR-ENDPOINT-URL>",
    "appId": "<YOUR-APPLICATION-CLIENT-ID>",
    "isEvaluationModeEnabled": false,
    "migrationPercentage": 100
  }
}
```

### 切换到生产模式

评估成功后：

1. 将 `telecomProviderSettings.isEvaluationModeEnabled` 设置为 `false`。
2. 将 `telecomProviderSettings.migrationPercentage` 设置为初始流量百分比。
3. 保持现有生产 `includeTargets` 不变。
4. 提交策略更新。
5. 再次读取配置，核对终结点 URL、应用程序客户端 ID、评估模式、迁移百分比和目标。
6. 增加流量前，先测试[电话提供商投递](#test-provider-delivery)。

### 逐步增加流量

1. 保持 `isEvaluationModeEnabled` 为 `false`。
2. 分阶段增加 `migrationPercentage`，直至达到 `100`。
3. 更改迁移百分比时，保持终结点 URL、应用程序客户端 ID 和现有 `includeTargets` 不变。
4. 每次更改后，[验证身份验证和电话提供商投递](#test-provider-delivery)。
5. 每个阶段验证成功后，再增加百分比。如果需要调查问题，保持当前百分比，并参阅[监视和排查问题](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-troubleshoot#monitor-and-troubleshoot-your-own-telephony-provider)。

**重要：** 各阶段验证成功后，应及时继续推进至 100%。尽早完成推出有助于确保用户身份验证不中断。相关日期见[默认使用通行密钥以及停用 Microsoft 提供的短信和语音身份验证](https://learn.microsoft.com/zh-cn/entra/identity/authentication/concept-sms-voice-retirement)。

<a id="step-5-test-the-integration"></a>
## 步骤 5：测试集成

使用已注册短信或语音身份验证电话号码的测试用户。

<a id="test-in-evaluation"></a>
### 在评估模式下测试

1. 在 InPrivate 浏览器会话中，以测试用户身份登录，并完成短信或语音身份验证。
2. 在 Azure 门户中转到 **Function App → Functions → SendOtp → Invocations**，打开最新事务。在 **Invocation details** 中，确认评估请求完成且 HTTP 状态为 `200`。
3. 在 Microsoft Entra 管理中心中转到 **Monitoring & health > Audit logs**，按 **Service: Azure MFA** 筛选。打开最新条目，确认 **DeliveryMethod** 为 `TelephonyProviderEvaluation`。

<a id="test-provider-delivery"></a>
### 测试提供商投递

评估成功后，将 `isEvaluationModeEnabled` 设置为 `false`，并配置初始 `migrationPercentage`。

1. 在新的 InPrivate 浏览器会话中，以测试用户身份登录。确认收到短信或语音验证码，并完成身份验证。
2. 在 Azure 门户中转到 **Function App → Functions → SendOtp → Invocations**，打开最新事务。在 **Invocation details** 中，确认请求完成且 HTTP 状态为 `200`。
3. 在 Microsoft Entra 管理中心中转到 **Audit logs**，按 **Service: Azure MFA** 筛选。打开最新条目，确认 **Delivery Method** 为 `TelephonyProvider`。
4. 在提供商门户中确认消息已送达。

当迁移百分比不足 100% 时，只有部分请求会路由至提供商，因此请进行多次尝试。如果发现异常，请参阅[监视和排查自有电话提供商的问题](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-troubleshoot#monitor-and-troubleshoot-your-own-telephony-provider)。

## 故障排除

使用故障排除指南确定问题位于 Microsoft Entra 配置、Azure Function、电话提供商还是身份验证流程。

有关诊断步骤、日志、常见问题及修复建议，请参阅[监视和排查自有电话提供商的问题](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-troubleshoot#monitor-and-troubleshoot-your-own-telephony-provider)。

## 相关内容

- [在 Microsoft Entra 管理中心中使用 CYOT 提供商设置短信和语音服务](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-set-up)（BYOT 的替代方案）。
- [排查自有电话提供商的短信和语音问题](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-troubleshoot#monitor-and-troubleshoot-your-own-telephony-provider)。
- [使用自有电话提供商防范电话欺诈](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-fraud-costs)。
- [规划复原能力和高可用性](https://learn.microsoft.com/zh-cn/entra/identity/authentication/choose-your-own-telephony-reliability)。
- 面向构建集成的电话提供商：[电话服务提供商指南：自带电话 (BYOT)](Telephony%20provider%20guide-%20Bring%20Your%20Own%20Telephony%20%28BYOT%29%20-%20zh-CN.md)。
