<a id="configure-and-validate-the-deployment"></a>
# 配置并验证部署

[文档](README.md) | [部署指南](GETTING-STARTED%20-%20zh-CN.md) | [故障排除](../setup/docs/Troubleshooting.md)

使用此参考收集设置值、授权提供商并验证终结点。

<a id="before-purchasing-or-deploying"></a>
<a id="before-deployment"></a>
## 部署前

查看 [Microsoft 的电话提供商指南](https://learn.microsoft.com/entra/identity/authentication/concept-phone-providers)，
了解可用性以及 [Microsoft Security Store](https://securitystore.microsoft.com/) 中的提供商产品。
确认帐户访问权限、发送方注册、支持的国家/地区和通道、定价及支持。

指定接入负责人，并为租户安排 Microsoft Entra ID 测试和激活流程。
从独立测试环境开始。在正式使用之前，
请参阅[生产就绪](../TECHNICAL.md#production-readiness)。

<a id="values-and-ownership"></a>
## 值和责任归属

<a id="inputs-you-supply-to-setup"></a>
<a id="values-you-provide"></a>
### 你提供的值

| 输入 | 来源 | 设置选项 |
| --- | --- | --- |
| 客户租户 ID | Microsoft Entra 管理中心 > 概述 | `-TenantId` |
| Azure 订阅 ID | Azure 门户 > 订阅 | `-SubscriptionId` |
| 应用程序客户端 ID | 专用应用注册，或以交互方式创建应用 | `-ApplicationId` |
| Azure 区域 | 满足配额和组织要求的可用区域 | `-Location` |
| 提供商 | 所选集成 | `-Provider infobip`、`-Provider soprano` 或 `-Provider telesign` |
| 运行时 | JavaScript、C# 或 Python | `-Language javascript`（默认）、`-Language csharp` 或 `-Language python` |
| 托管计划 | Flex Consumption 或 Premium | `-ServicePlan FC1` 或 `-ServicePlan EP1` |
| 资源前缀 | 2-8 个小写字母或数字，以字母开头 | `-ResourcePrefix`；交互式默认值为 `epp` |
| 现有加密证书 | 已注册的密钥 ID 和带版本的 Key Vault 证书 URL | [证书选项](../setup/docs/README.md#encryption-certificate-selection) |

使用应用程序**客户端 ID**，而不是对象 ID。设置会根据租户的复制范围
检测 EU 或 Global 提供商路由。该路由独立于 Azure 部署区域。

引导式设置配置一个提供商，并支持短信和语音两个通道。重新运行该部署时，
重用相同的租户、订阅、应用程序和前缀。对于独立终结点，
使用专用应用程序和不同前缀。

<a id="values-setup-configures"></a>
### 设置配置的值

保存部署摘要，并将其与获批计划进行比较。

| 值 | 用途 |
| --- | --- |
| `endpointUrl`, `applicationId` | 用于测试和激活的 SendOtp URL 和应用程序客户端 ID |
| `EPP_PROVIDER_NAME` | 已注册的提供商适配器 |
| `EPP_PROVIDER_SMS_ENDPOINT`, `EPP_PROVIDER_VOICE_ENDPOINT` | 每个通道完整的提供商 URL |
| `EPP_PROVIDER_AUTH_MODE` | `oauth` |
| `EPP_PROVIDER_TENANT_ID`, `EPP_PROVIDER_SCOPE` | 提供商令牌租户和 API 范围 |
| `EPP_OUTBOUND_CLIENT_ID`, `EPP_OUTBOUND_MI_CLIENT_ID` | 用于 OAuth 的客户应用程序和出站托管标识 |
| `EPP_DECRYPTION_KEY_PEM`, `EPP_ENCRYPTION_KEY_ID` | 带版本的 Key Vault 引用和已注册的加密密钥 ID |
| Easy Auth 颁发者、受众和调用方允许列表 | 入站 Microsoft 调用方验证 |

提供商配置文件提供 OAuth 值。如果存在 `deployment.AccessTokenScopeTenant`，
它标识令牌颁发租户；否则设置使用 `deployment.tenantId`。
摘要分别将它们记录为 `accessTokenScopeTenant` 和 `providerTenantId`。

[技术参考](../TECHNICAL.md#configure-environment-variables)列出了运行时设置。
[部署摘要参考](../setup/docs/README.md#read-the-deployment-summary)
说明了保存的字段。

<a id="complete-provider-authentication"></a>
<a id="provider-credential-names"></a>
<a id="provider-authentication"></a>
## 提供商身份验证

三个随附提供商都使用**通过托管标识联合身份实现的 OAuth 客户端断言**。
设置配置客户侧联合身份。提供商管理员必须授权
客户应用程序和提供商帐户。

| 提供商 | 设置使用的配置文件 | 与提供商确认 |
| --- | --- | --- |
| Infobip | [infobip.json](../setup/providers/infobip.json) | 帐户对短信、语音、所选区域主机以及提供商批准的发送方/呼叫方 ID 的访问权限 |
| Soprano | [soprano.json](../setup/providers/soprano.json) | 客户应用程序授权、帐户访问权限和已启用通道 |
| Telesign | [telesign.json](../setup/providers/telesign.json) | 客户应用程序授权、帐户访问权限和已启用通道 |

配置文件包含设置所使用的令牌租户、API 应用程序 ID、范围和通道 URL。

<a id="oauth-provider-administrator-handoff"></a>
<a id="complete-provider-oauth-authorization"></a>
### 完成提供商 OAuth 授权

1. 通过提供商的接入渠道发送以下标识符：
   客户租户 ID、终结点应用程序客户端 ID、预期通道、提供商 URL、
   `EPP_PROVIDER_TENANT_ID`、`EPP_PROVIDER_APP_ID` 和 `EPP_PROVIDER_SCOPE`。
2. 请提供商管理员确认所需的同意或应用角色以及帐户访问权限。
3. 在**应用注册** > **证书和机密** > **联合凭据**中，验证
   客户侧信任：

   | 字段 | 预期值 |
   | --- | --- |
   | 颁发者 | 客户租户特定的 v2 颁发者 |
   | 主体 | 出站托管标识的**主体 ID（Principal ID）** |
   | 受众 | `api://AzureADTokenExchange` |

4. 使用下方的受控实时检查验证集成。

托管标识的客户端 ID 和主体 ID 用途不同。不要在支持消息和日志中包含
断言、访问令牌和私钥。

<a id="validate-the-deployed-endpoint"></a>
<a id="4-package-deploy-and-verify"></a>
<a id="validate-the-endpoint"></a>
## 验证终结点

使用获授权的 Microsoft 调用方以及租户提供的测试流程。
普通 Azure CLI 令牌代表不同的调用方。

向测试操作人员提供终结点 URL、客户租户 ID、应用程序客户端 ID、
标识符 URI、加密密钥 ID，以及公共证书或指纹。商定测试时间范围
和受控收件人。

| 检查 | 预期结果 |
| --- | --- |
| 回读 HTTPS 和 Easy Auth 设置 | 与[信任清单](#manual-deployment-trust-checklist)匹配 |
| 发送不带令牌的请求 | 默认 Easy Auth 配置下返回 `401` |
| 使用无效或未经授权的调用方凭据 | 请求被拒绝 |
| 发送有效的加密评估请求 | `200` 和匹配的 nonce，不向提供商发送 |
| 为每个预期通道发送受控实时请求 | 提供商接受，并单独确认收件人送达 |
| 检查监视 | 关联的请求和应用程序事件；已测试的警报通知 |

此缺失令牌检查不会发送 OTP：

```powershell
$endpoint = 'https://<function-host>/api/SendOtp'
$response = Invoke-WebRequest -Uri $endpoint -Method Post -ContentType 'application/json' `
    -Body '{}' -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 30
$response.StatusCode
```

预期为 `401`。使用[故障排除](../setup/docs/Troubleshooting.md)调查其他结果。
此检查仅覆盖未经身份验证的拒绝行为。

评估验证经过身份验证的加密请求路径。通过受控实时请求测试提供商授权和
传送。对于实时请求，`200` 确认提供商接受。
超时重试前先检查提供商的结果。

保留 UTC 时间、状态代码、延迟、安全关联 ID 和传送结果。证据中不要包含电话
号码、OTP、nonce、令牌、私钥以及原始请求或提供商正文。
包、身份验证、提供商或证书发生更改后，重复验证。

<a id="activate-operate-and-retire"></a>
<a id="operations"></a>
## 运营

验证后，按照[激活和推出](../setup/docs/README.md#activate-the-endpoint)操作。
保存之前的策略，并回读每项更改。

为请求失败、提供商访问、证书续订、警报、保留期限、
费用和回滚指定负责人。在设置后配置[警报规则和通知路由](MONITORING%20-%20zh-CN.md#alerts)，
并将部署摘要和策略快照保存在受限存储中。

<a id="optional-local-development-and-manual-deployment"></a>
<a id="custom-deployment"></a>
## 自定义部署

对于代码更改，请按照 [JavaScript](../javascript/README.md)、[C#](../dotnet/README.md) 或
[Python](../python/README.md) 指南操作。使用本地测试密钥和离线测试。让本地 Functions
主机仅能从本机访问；Easy Auth 在 Azure 中运行。

对于手动部署：

1. [构建或下载匹配的包](../TECHNICAL.md#download-a-function-zip)。
2. 配置运行时、设置、存储、托管标识和 Key Vault 引用。
3. 在开放终结点之前应用下方的 Easy Auth 配置。
4. 运行上方的已部署终结点检查。

不要将本地设置、私钥、凭据、测试和诊断内容放入部署包。

<a id="manual-deployment-trust-checklist"></a>
<a id="easy-auth-checklist"></a>
### Easy Auth 清单

| 设置 | 必需值 |
| --- | --- |
| `platform.enabled` | `true` |
| `globalValidation.requireAuthentication` | `true` |
| `globalValidation.unauthenticatedClientAction` | `Return401` |
| `httpSettings.requireHttps` | `true` |
| `identityProviders.azureActiveDirectory.enabled` | `true` |
| `identityProviders.azureActiveDirectory.registration.clientId` | 终结点应用程序客户端 ID |
| `identityProviders.azureActiveDirectory.registration.openIdIssuer` | 可信的租户特定颁发者 |
| `identityProviders.azureActiveDirectory.validation.allowedAudiences` | 精确的终结点受众 |
| `identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedApplications` | 获批的 Microsoft 调用方应用 ID 允许列表 |
| `globalValidation.excludedPaths` | 空 |

保持 `SendOtp` 受保护。Function 依赖 Easy Auth 进行持有者令牌验证。
保持应用注册的 `tokenEncryptionKeyId` 为 null：JWE 传送有效负载使用自己的
加密证书。
