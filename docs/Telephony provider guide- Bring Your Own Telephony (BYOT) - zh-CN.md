# 电话服务提供商指南：自带电话 (BYOT)

**适用对象：** 希望 Microsoft Entra ID 客户通过自有服务发送短信和语音登录验证码的电话服务提供商。您负责维护适配器、提供商配置、测试、软件包以及客户说明；本仓库提供共享的设置、安全性和运行时框架供您复用。

> **本指南仅适用于 BYOT。** 使用自带电话 (Bring Your Own Telephony，BYOT) 时，您发布自己的集成，客户在其各自的 Azure 订阅中部署集成。本指南不适用于自选电话 (Choose Your Own Telephony，CYOT)。在 CYOT 模式下，客户可在 Microsoft Entra 管理中心选择已集成的提供商；CYOT 提供商需遵循单独的 Microsoft 入门流程。

> **您不是提供商？** 如果您是准备部署提供商已发布集成的客户，请改用[使用 API 设置自己的电话提供商的短信和语音服务（BYOT）](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md)。

## 工作原理

1. Microsoft Entra ID 向**客户** Azure 订阅中的 Azure Function 发送经过身份验证和加密的一次性密码 (OTP) 请求。
2. 共享框架验证调用方身份、解密请求，然后将与提供商无关的消息传递给**您的适配器**。
3. 您的适配器调用**您的短信或语音 API**，并告知框架该 API 是否接受该消息。
4. Function 将结果返回给 Microsoft Entra ID。成功响应表示您的 API **接受了该消息**，不表示消息已送达收件人。

您只需构建第 3 步；其余部分均已为您提供。

## 您需要交付的内容

完成本指南后，您应具备：

- 一个包含适配器、提供商配置和测试且客户可访问的仓库。
- 针对您实现的每种运行时发布的 Function 软件包 (ZIP 文件)。
- 客户说明，其中包含您的仓库、固定的源代码版本、提供商 ID、运行时、软件包下载 URL，以及与您的服务进行授权的方法。

## 开始之前

- 选择一种或多种运行时：JavaScript、C# 或 Python。无需实现全部三种。
- 收集 API 详细信息：身份验证方法、短信和语音请求格式、终结点 URL，以及表示“已接受”“已阻止”和“失败”的响应状态。
- 准备用于测试且您有权使用的提供商测试账户，以及用于脱机测试的示例响应。
- 阅读[发送 OTP API 协定](CONTRACT%20-%20zh-CN.md)，了解 Microsoft Entra ID 的请求和响应要求，以及[日志记录要求](LOGGING%20-%20zh-CN.md)。

## 1. 创建您的仓库

1. 基于 [ExternalPhoneProvider-AzureFunction-Sample](https://github.com/Azure-Samples/ExternalPhoneProvider-AzureFunction-Sample) 最新 `main` 创建您的仓库，保留实现和面向客户的发布版本，无需合并回原始仓库。客户有检出权限即可，仓库无需公开；私有软件包可分发受信任的本地 ZIP，通过 `-PackagePath` 部署。
2. 在您的分支中启用 GitHub Actions。
3. 根据贵组织的策略，允许软件包工作流使用 `contents: write` 权限。该工作流需要此权限发布版本。
4. 使用 `main` 分支进行自动构建和发布。如果您从其他分支发布，请更新分支中工作流的推送筛选条件和发布条件。

请勿更改共享终结点安全设置或现有提供商。您无需创建提供商专用的安装脚本。

## 2. 选择 Function 对您的 API 的身份验证方式

**推荐：使用 Microsoft Entra OAuth 和托管身份联合。** 不存储任何密钥；所有内置提供商都使用此方法。

工作原理：

1. 客户的 Function 使用其托管身份充当**客户应用程序**，无需提供密钥。
2. 该应用程序从**您的 Microsoft Entra 租户**请求令牌，并指定**您的 API 的作用域**。
3. 适配器将令牌作为持有者令牌发送给您的 API。

您只需设置一次：

- 在您的租户中创建公开 API 的应用注册。记下其**应用程序（客户端）ID**，该值用于 `appId`，以及其**作用域**，例如 `api://<your-api-app-id>/.default`。
- API 应验证传入令牌：令牌由您的租户颁发、受众为您的 API，并且调用应用程序已获准访问该客户的账户。

您需要为每位客户执行：

- 客户向您发送其租户 ID、应用程序（客户端）ID、所需通道（短信、语音或两者）以及设置摘要中的提供商值。
- 您的管理员在您的租户中授权该客户应用程序，并将其关联到客户账户。

如果您的 API 不支持 Microsoft Entra 令牌，请使用 [API 密钥身份验证](#appendix-a-alternative-api-key-authentication)。

## 3. 添加您的提供商配置

提供商配置是一个 JSON 文件，设置脚本会读取该文件来部署和配置您的集成。

1. 选择固定的全小写提供商 ID，例如 `sample`。客户将在设置过程中输入此 ID。
2. 创建 `setup/providers/sample.json`，并将以下所有示例值替换为您自己的值：

```json
{
  "deployment": {
    "enabled": true,
    "providerName": "Sample",
    "tenantId": "11111111-1111-1111-1111-111111111111",
    "languages": ["javascript"],
    "supportedEndpointRegions": ["global"],
    "authentication": {
      "mode": "oauth"
    },
    "routes": {
      "global": {
        "smsEndpoint": "https://api.example.com/sms",
        "voiceEndpoint": "https://api.example.com/voice",
        "appId": "22222222-2222-2222-2222-222222222222",
        "scope": "api://22222222-2222-2222-2222-222222222222/.default",
        "timeoutMilliseconds": 1500,
        "retryIntervalSeconds": 30
      }
    }
  }
}
```

3. 将 `{"id":"sample","displayName":"Sample","file":"sample.json"}` 追加到 `setup/providers/catalog.json` 的 `providers` 数组中。

| 字段 | 填写说明 |
| --- | --- |
| `providerName` | 客户看到的显示名称。 |
| `tenantId` | **您的** Microsoft Entra 租户 ID，即颁发您的 API 令牌的租户。如果令牌来自其他租户，请添加带该租户 ID 的 `AccessTokenScopeTenant`。设置脚本将改用此租户。 |
| `languages` | 仅列出您实现的运行时：`javascript`、`python` 和/或 `dotnet`。设置脚本不会向客户提供未实现的运行时。 |
| `supportedEndpointRegions` | 可为 `["global"]`、`["eu"]` 或两者。为每个区域在 `routes` 下添加对应条目。设置脚本会根据每位客户的租户检测路由；如果您不支持该路由，设置脚本会**拒绝客户**，而不会将其重定向到其他路由。 |
| `smsEndpoint`、`voiceEndpoint` | 每个通道的完整 HTTPS URL。URL 中不能包含凭据或片段标识符，并且不会跟随重定向。 |
| `appId`、`scope` | 来自第 2 步的 API 应用程序 ID 和作用域。作用域必须与 API 的公开受众匹配，并以 `/.default` 结尾。 |
| `timeoutMilliseconds` | Function 等待您的 API 的最长时间。默认值为 1500，最大值为 2500。Microsoft Entra ID 只会等待很短的时间，因此应确保您的 API 响应快速。 |
| `retryIntervalSeconds` | 设置脚本记录用于交接的重试建议。运行时对每个请求最多只发送一次。 |

## 4. 构建并注册您的适配器

| 运行时 | 添加实现 | 注册方式 |
| --- | --- | --- |
| JavaScript | `javascript/src/functions/providers/sample.js`：实现 `name`、`authenticationMode`、`credentialSpec`、`createRequest` 和 `interpretResponse` | 导入或导出实现，并在 `providers/index.js` 的 `selectProvider` 中添加 `sample`。 |
| Python | `python/src/providers/sample.py`：继承 `PhoneProviderBase`，实现 `name`、`authentication_mode`、`credential_spec`、`build_request` 和 `map_response` | 在 `python/function_app.py` 的 `_providers` 中添加实例。 |
| C# | `dotnet/Src/Providers/SampleProvider.cs`：继承 `PhoneProviderBase`，实现 `Name`、`AuthenticationMode`、`FetchCredentialsAsync` 和 `SendOtpAsync`（使用 `SendJsonAsync` 执行共享 JSON传输） | 在 `dotnet/Program.cs` 中将其注册为单例 `PhoneProviderBase`。 |

请从 API 最接近的内置适配器（Infobip、Soprano 或 Telesign）开始。

**您的适配器必须：**

- 使用与配置匹配的身份验证模式。
- 使用现有的凭据、超时、传输和结果帮助方法。
- 将短信和语音请求映射到您的 API。
- 传递收到的**原始 Microsoft Entra OTP**，保留前导零。不得生成替代验证码，也不得自行验证验证码。
- 仅在您的 API 返回您已识别为“已接受”的状态时报告接受。未知或格式错误的响应应视为失败。
- 将您的 API 记录的风险或策略阻止报告为**阻止**，并与失败分别处理。

**您的适配器不得：**

- 更改调用方身份验证、解密、评估或公共响应；共享处理程序负责这些内容。
- 记录或返回电话号码、OTP、nonce、令牌、凭据、私钥或提供商的原始响应。

**结果如何返回 Microsoft Entra ID：**

| 您的 API 结果 | Function 响应 |
| --- | --- |
| 已识别为已接受 | 200 |
| 明确的风险或策略阻止 | 422 |
| 限流 (HTTP 429) | 429 |
| 其他 4xx（包括 401 和 403） | 400 |
| 凭据、网络、无法识别或格式错误的响应 | 502 |
| 超时 | 504 |

## 5. 测试

为您实现的每种运行时，在现有测试目录中添加测试：`javascript/test`、`python/tests` 或 `dotnet/tests`。测试应覆盖：

- 提供商选择、必需设置，以及短信和语音请求映射。
- 原样交付 OTP，包括前导零。
- 已接受、已阻止、被拒绝、未知和格式错误的响应。
- 凭据缺失、身份验证失败、网络失败和超时。
- 评估请求应在**不读取凭据或调用您的 API** 的情况下返回。
- 日志和响应不得包含第 4 步中列出的任何敏感数据。

同时更新任何假设固定提供商目录的设置测试夹具。请遵循各运行时的 README，并在合并前运行现有测试。

## 6. 发布软件包

1. 推送到分支的 `main` 分支。
2. **Function ZIPs** 工作流会运行脱机测试、构建全部三种运行时，并在您的仓库中为每种运行时发布一个版本，名称为 `epp-packages-<run>-<attempt>-<language>`。每个版本包含 `released-package.zip` 和 `SHA256SUMS.txt`。
3. 拉取请求不会发布版本。

**注意：** 请在向客户共享设置命令之前发布第一个版本。不要将客户指向原始仓库中的软件包，因为这些软件包不包含您的适配器。仅宣传您已实现的运行时。

## 7. 向客户提供设置说明

请将客户引导至[使用 API 设置自己的电话提供商的短信和语音服务（BYOT）](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md)，了解部署、提供商授权、身份验证方法策略配置和测试。请提供该指南要求的提供商专用值。

客户需要：

- 客户指南的[先决条件](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md#prerequisites)中列出的环境和工具。
- 客户指南的[所需权限](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md#required-permissions)中列出的 Azure 和 Microsoft Entra 权限。

可参考以下命令。请将每个占位符替换为您发布的值：

```powershell
$repository = '<provider-organization>/<provider-repository>'
$revision   = '<commit-id>'   # 您测试的准确源代码版本（40 个字符的 Git 提交 ID）

git clone "https://github.com/$repository.git" .\provider-integration
if ($LASTEXITCODE -ne 0) { throw 'Repository checkout failed.' }
Set-Location .\provider-integration
git checkout --detach $revision
if ($LASTEXITCODE -ne 0) { throw 'Source revision checkout failed.' }

# 运行前请检查本地脚本和提供商配置。
.\setup\Setup-Epp.ps1 -SourceRepository $repository `
    -Provider sample -Language javascript `
    -PackagePath 'https://github.com/<provider-organization>/<provider-repository>/releases/download/<release-tag>/released-package.zip'
```

各值含义：

- **`$revision`** 检出您测试过的完整仓库版本。设置脚本直接读取本地配置，流水线 Agent 也适用；客户有访问权限即可，无需公开仓库。
- **`-PackagePath`** 是要部署的软件包。它可以是版本下载 URL，也可以是本地文件（例如 `.\provider-package.zip`）。软件包必须包含已构建的部署文件和依赖项，而不是源代码归档。
  - URL 必须使用 HTTPS，并且不能包含凭据、查询字符串或片段标识符。
  - 设置脚本会验证归档并记录其哈希值，但不会为直接提供的软件包比较校验和。请仅分发受信任的构建。
- **`-PackageReleaseTag`** 是 `-PackagePath` 的替代项。它可按标记选择仓库中的版本。如果两个选项都未提供，设置脚本会使用最新匹配的稳定版本。请勿同时使用这两个选项。

设置脚本会要求客户选择租户、订阅、应用程序、Azure 区域和托管计划。

### 客户完成设置后应执行的操作

请将以下步骤包含在客户说明中：

1. **检查并批准**部署计划，然后保存部署摘要。
2. **向您授权。** 将客户租户 ID、应用程序（客户端）ID、预期通道以及摘要中的提供商值发送给您的入门团队。对于 API 密钥提供商，请按照[附录 A](#appendix-a-alternative-api-key-authentication)中的说明上传凭据。
3. **验证。**评估请求可确认终结点接受并解密来自 Microsoft Entra ID 的经身份验证的请求。它不会联系您的 API，也不会测试凭据或消息传递。
4. 对授权的测试号码执行实时短信和语音**传递测试**。同时确认您的 API 接受了请求，并且实际已送达收件人。
5. **满足您的服务的生产要求**，例如发件人注册和支持的国家/地区。
6. 在 Microsoft Entra ID 中**手动激活**各预期通道的策略。

设置脚本不会发送实时消息，也不会激活策略。请将客户引导至客户指南中的[步骤 4：更新身份验证方法策略](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md#step-4-update-the-authentication-method-policy)和[步骤 5：测试集成](Set%20up%20SMS%20and%20voice%20with%20your%20own%20telephony%20provider%20by%20using%20APIs%20-%20BYOT%20-%20zh-CN.md#step-5-test-the-integration)。

<a id="appendix-a-alternative-api-key-authentication"></a>
## 附录 A. 替代方案：API 密钥身份验证

仅当您的 API 无法接受 Microsoft Entra 令牌时使用此选项。

**在您的提供商配置中**，将 `deployment.authentication` 替换为：

```json
{
  "mode": "apiKey",
  "identityKeyVaultSecretName": "sample-api-key-id",
  "keyVaultSecretName": "sample-api-key-secret"
}
```

- 将适配器的身份验证模式设置为 `apiKey`，并在凭据查找中使用这些确切的密钥名称。
- 移除仅适用于 OAuth 的字段：`tenantId`、`AccessTokenScopeTenant`以及路由中的 `appId` 和 `scope`。
- 如果您的 API 使用单个密钥，请省略 `identityKeyVaultSecretName`。
- 请勿在 JSON、应用设置、设置参数或终端提示中放置凭据值。

**设置脚本的行为：**

- 将缺少的密钥创建为**已禁用的占位符**。
- 保留现有密钥，不读取其值。
- 如果发现同名的软删除密钥或缺少 Key Vault 权限，设置脚本会停止且不会覆盖任何内容。
- 跳过出站 OAuth 身份和联合，并保持终结点应用程序为单租户。

Microsoft Entra ID 对终结点的身份验证方式不变。

**客户完成设置后应执行的操作：**

1. 在 Azure 门户中转到 **Key Vault** > **Secrets**，然后选择指定的密钥。
2. 选择 **New Version**，粘贴真实凭据，并确保该版本已**启用**。
3. 对每个密钥重复此操作。切勿启用占位符版本。
4. 重新运行设置时，请使用相同的应用程序和资源前缀。设置运行期间请勿编辑凭据。

## 附录 B. 其他非机密设置

如果您的适配器需要额外的 Function 应用设置，例如服务 ID，请在 `deployment.environmentVariables` 下添加：

```json
{
  "SAMPLE_SERVICE_ID": {
    "displayName": "Provider service ID",
    "source": "input",
    "required": true,
    "validation": { "type": "pattern", "pattern": "^svc-[0-9]{4}$" }
  },
  "SAMPLE_REGION": {
    "displayName": "Provider region",
    "source": "fixed",
    "required": true,
    "value": "global"
  }
}
```

**规则：**

- **名称**以全大写的提供商 ID 加 `_` 开头，例如 `SAMPLE_`。名称长度为 3 到 64 个字符，只能包含大写字母、数字或下划线。不得使用保留的运行时或平台前缀。
- **每个条目**都需要 `displayName`、`source`（`input` 表示由客户提供的值，`fixed` 表示由您设置的值）以及 `required`（true 或 false）。只有 `fixed` 条目包含 `value`。
- **验证**为可选项。电话号码使用 `e164`，其他值可使用以 `^…$` 定界且最长 200 个字符的正则表达式。
- **值**必须是最长 2,048 个字符的字符串，不能包含控制字符或尖括号（`<`、`>`）。
- `input` 条目可以包含经过验证的默认值；客户按 Enter 或在无人值守模式运行设置时会使用该默认值。

**客户如何提供值：**

- 客户可以在设置命令中添加 `-ProviderEnvironment @{ SAMPLE_SERVICE_ID = 'svc-1234' }`。否则，设置脚本会提示输入必需值；在无人值守运行时则会失败。
- 设置脚本会在批准前于计划中显示值，并将其保存为应用设置。
- 重新运行时，设置脚本会复用现有值，除非客户替换。空字符串会清除可选值。
- 未知名称、覆盖固定值以及无效值会产生明确的错误。

**注意：**这些值会出现在部署计划和摘要中。**切勿使用这些值存储密钥。**
