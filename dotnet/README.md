# C#：构建、部署和验证阿里云短信终结点

按顺序完成：准备环境 → 本地构建 → 打包 → 部署 Azure → 配置凭据 → 评估 → 实时短信验证。
命令使用 **PowerShell 7+**。除“本地运行”外，均在仓库根目录执行。

> 当前 [Program.cs](Program.cs) 只注册阿里云适配器。本文部署的是 Azure Functions v4、.NET 11 隔离工作进程、Linux x64，每个 Function App 使用一个提供商。不要直接选择 Infobip、Soprano 或 Telesign 来部署当前 .NET 包；也不要为此终结点启用语音路由。

## 1. 准备环境和权限

准备以下工具，并确认命令可用：

| 工具 | 用途 |
| --- | --- |
| .NET 11 SDK | 构建、测试和发布 |
| PowerShell 7+ | 打包和运行部署脚本 |
| Azure CLI 2.60.0+ | 登录、部署 FC1；本文也可选 EP1 |
| Git | 固定部署脚本版本 |
| 支持 .NET 11 的最新 Azure Functions Core Tools v4、Azurite | 仅本地运行需要 |

```powershell
$PSVersionTable.PSVersion
dotnet --list-sdks
az version
git --version
az bicep install
```

部署前安排好以下权限；使用 PIM 时先激活角色：

| 范围 | 所需权限 |
| --- | --- |
| Azure 订阅 | Owner，或 Contributor 加 Role Based Access Control Administrator，允许创建所需角色分配 |
| Entra 租户 | 管理应用注册和企业应用；为 Microsoft 第一方服务主体授予 Graph `Application.Read.All` 需要 Privileged Role Administrator |
| 新建应用 | 允许注册应用；若被限制，安排 Application Developer 等相应角色 |
| 后续短信策略配置 | Authentication Policy Administrator |

准备客户租户 ID、订阅 ID、可用 Azure 区域和独立测试环境。确认租户已开放外部电话提供商功能，并安排获授权的 Microsoft 调用方测试流程；仅部署 Function 并不能开通该功能。

在阿里云侧准备：

- 具有短信 `SendSms` 调用权限的 RAM AccessKey ID 和 Secret。
- 已审核短信签名、模板代码；模板只要求 `${code}`，不能要求其他模板参数。
- 可接收测试短信的中国大陆手机号：11 位数字，可带 `+86` 前缀。
- 若使用临时凭据，还需 STS SecurityToken 和过期前的外部刷新机制。

该实现调用短信服务 `SendSms`，不是 `SendSmsVerifyCode`。请求必须携带字符串 `otp`，其前导零会保留并传入模板的 `code`；短信内容由阿里云模板生成，不直接发送 `message`。

## 2. 构建和测试

```powershell
dotnet build .\dotnet\dotnet.csproj --configuration Release
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
dotnet test .\dotnet\tests\Epp.Otp.Tests.csproj --configuration Release
if ($LASTEXITCODE -ne 0) { throw 'Tests failed.' }
```

预期：构建成功、测试全部通过，不发送真实短信。直接构建或还原 Function 项目，不单独构建 `obj` 中的生成项目。

<a id="environment-configuration"></a>
### 可选：本地运行

在 [host.json](host.json) 同级目录创建 `local.settings.json`。下面的命令生成一次性测试私钥；不要用于 Azure，也不要覆盖已有的本地配置：

```powershell
Set-Location .\dotnet
if (Test-Path .\local.settings.json) { throw 'local.settings.json already exists.' }
$rsa = [System.Security.Cryptography.RSA]::Create(2048)
try {
    $pem = $rsa.ExportPkcs8PrivateKeyPem()
    @{
        IsEncrypted = $false
        Values = @{
            AzureWebJobsStorage = 'UseDevelopmentStorage=true'
            FUNCTIONS_WORKER_RUNTIME = 'dotnet-isolated'
            EPP_DECRYPTION_KEY_PEM = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pem))
        }
    } | ConvertTo-Json -Depth 3 | Set-Content .\local.settings.json -Encoding utf8
} finally {
    $rsa.Dispose()
}
```

在两个终端分别运行 `azurite --location .\artifacts\azurite`（仓库根目录）和 `func start --port 7071`（`dotnet` 目录）。预期列出 `SendOtp`，地址为 `http://localhost:7071/api/SendOtp`。仅允许本机访问，不要建立公网隧道。

## 3. 生成部署 ZIP

回到仓库根目录，使用现有打包脚本：

```powershell
.\package-dotnet.ps1 -OutputPath .\artifacts\dotnet\released-package.zip
```

预期输出 ZIP 的完整路径和大小。该包为框架依赖的 .NET 11 Linux x64 发布包，根目录包含 `host.json`、`dotnet.dll`、`dotnet.runtimeconfig.json`、`worker.config.json`、`extensions.json` 和 `.azurefunctions`。函数元数据生成在程序集内，`worker.config.json` 中的 `workerIndexing` 为 `true`。不要直接压缩源码目录；若目标 ZIP 已存在，指定另一个输出文件名。

## 4. 为部署脚本补齐阿里云配置

当前 [提供商目录](../setup/providers/catalog.json) 没有阿里云条目。[Setup-Epp.ps1](../setup/Setup-Epp.ps1) 会从指定的**公开 GitHub 仓库和提交**下载配置，不会读取工作区中未提交的提供商文件。因此首次部署前，需要在你控制的公开仓库中完成以下配置并推送。只提交非敏感配置，不要提交 AccessKey、私钥或本地设置。

1. 在 `setup\providers\catalog.json` 的 `providers` 数组中追加下面的对象，保留现有条目：

   ```json
   {
     "id": "aliyun",
     "displayName": "Aliyun",
     "file": "aliyun.json"
   }
   ```

2. 新建 `setup\providers\aliyun.json`，内容如下：

   ```json
   {
     "deployment": {
       "enabled": true,
       "providerName": "aliyun",
       "languages": ["dotnet"],
       "authentication": {
         "mode": "apiKey",
         "keyVaultSecretName": "aliyun-access-key-secret",
         "identityKeyVaultSecretName": "aliyun-access-key-id"
       },
       "routes": {
         "global": {
           "smsEndpoint": "https://dysmsapi.aliyuncs.com/",
           "voiceEndpoint": "https://dysmsapi.aliyuncs.com/",
           "timeoutMilliseconds": 1500,
           "retryIntervalSeconds": 0
         },
         "eu": {
           "smsEndpoint": "https://dysmsapi.aliyuncs.com/",
           "voiceEndpoint": "https://dysmsapi.aliyuncs.com/",
           "timeoutMilliseconds": 1500,
           "retryIntervalSeconds": 0
         }
       }
     }
   }
   ```

   `voiceEndpoint` 仅满足共享部署脚本的配置校验，不代表支持语音。两条路由都指向阿里云中国大陆短信服务；EU 租户不要将此视为 EU 数据驻留保障，部署前确认合规要求。

3. 将这两个配置文件以及匹配的代码、部署脚本提交并推送到公开仓库。保存完整提交 SHA。后续必须使用这个仓库和 SHA，不能继续使用默认上游配置。

## 5. 部署到 Azure

在仓库根目录替换占位符后运行；不要添加 `-ApproveDeployment`，先保留人工审批：

```powershell
$sourceRepository = '<owner>/<public-repository>'
$sourceRevision = '<40-character-pushed-commit-sha>'
$tenantId = '<customer-tenant-id>'
$subscriptionId = '<subscription-id>'

az login --tenant $tenantId
if ($LASTEXITCODE -ne 0) { throw 'Azure login failed.' }
az account set --subscription $subscriptionId
if ($LASTEXITCODE -ne 0) { throw 'Subscription selection failed.' }

.\setup\Setup-Epp.ps1 `
    -SourceRepository $sourceRepository `
    -SourceRef $sourceRevision `
    -TenantId $tenantId `
    -SubscriptionId $subscriptionId `
    -Provider aliyun `
    -Language csharp `
    -ServicePlan FC1 `
    -ResourcePrefix epp `
    -PackagePath .\artifacts\dotnet\released-package.zip `
    -OutputDirectory .\artifacts\epp-output
```

按提示操作：

1. 首次选择 **Create a new application**，使用专用应用注册；已有部署选择原应用客户端 ID。
2. 选择有配额的 Linux 区域。`FC1` 可缩减到零；需要付费预热容量时将参数改为 `EP1`。
3. 检查租户、订阅、区域、资源名称、阿里云地址、包路径、权限和证书操作，再输入 `Yes`。
    - 资源前缀为 2–8 位小写字母或数字，以字母开头。
4. 若已有加密证书，要保留时明确选择 **Reuse**。默认 **Replace** 会影响共享该应用的其他终结点。
5. 等待部署和 Function 注册验证完成，不要以 ZIP 上传完成作为成功标准。

部署完成后，确认并保存以下内容：

- **资源与访问配置**：资源组、Function App、计划、存储、Key Vault 和监视资源，以及入站 Easy Auth、Microsoft 调用方授权、加密证书和解密密钥引用。API-key 模式使用单租户应用。
- **运行时**：使用 FC1 或 EP1；FC1 运行时版本为 `11.0`，EP1 Linux 堆栈为 `DOTNET-ISOLATED|11.0`。
- **部署包**：`-PackagePath` 使用本地 ZIP，校验包结构并记录哈希，不下载发布包或比对发布校验和。
- **交接资料**：保存 `artifacts\epp-output` 中的部署摘要和公共 `.cer`，记录 `endpointUrl`、`applicationId`、`encryptionKeyId`、`certificateExpiresUtc`、资源名称及包哈希，不包含私钥或凭据。

部署失败时，使用相同的 `-ApplicationId` 和资源前缀重跑，不重新创建应用或删除资源组。应用客户端 ID 可从 `application-<client-id>.json` 找回。

<a id="aliyun-sms-net-only"></a>
## 6. 配置阿里云凭据和应用设置

部署完成后，还需要手动保存阿里云 AccessKey，并让 Function App 引用它。脚本创建的两个 Secret 值为 `CUSTOMER-ACTION-REQUIRED`，处于禁用状态，不能用于发送短信。

1. Azure 门户 → 部署创建的 **Key Vault** → **Secrets**，依次打开以下 Secret，选择 **New Version**，填入对应值并将 **Enabled** 设为 **Yes**：
   - `aliyun-access-key-id`：阿里云 AccessKey ID。
   - `aliyun-access-key-secret`：阿里云 AccessKey Secret。
2. 打开刚创建的版本，分别复制 **Secret Identifier**。这是包含版本号的 Secret 地址，不是凭据值，例如 `https://<vault>.vault.azure.net/secrets/aliyun-access-key-id/<version>`。
3. Function App → **Settings → Environment variables → App settings**，按下表添加或核对设置。将两个 Secret 地址分别填入对应的 `SecretUri`，不要直接填入 AccessKey 值。完成配置后再进行实时测试。

    | 设置 | 值 |
    | --- | --- |
    | `EPP_PROVIDER_NAME` | `aliyun` |
    | `EPP_PROVIDER_AUTH_MODE` | `apiKey`，大小写保持一致 |
    | `EPP_PROVIDER_SMS_ENDPOINT` | `https://dysmsapi.aliyuncs.com/`；HTTPS 根地址，不含查询参数 |
    | `ALIBABA_CLOUD_ACCESS_KEY_ID` | `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/aliyun-access-key-id/<version>)` |
    | `ALIBABA_CLOUD_ACCESS_KEY_SECRET` | `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/aliyun-access-key-secret/<version>)` |
    | `ALIYUN_SMS_SIGN_NAME` | 已审核短信签名 |
    | `ALIYUN_SMS_TEMPLATE_CODE` | 已审核模板代码 |
    | `ALIBABA_CLOUD_SECURITY_TOKEN` | 仅临时凭据需要，使用对应的 Key Vault SecretUri 引用 |
    | `EPP_PROVIDER_TIMEOUT_MS` | 可选，默认 `1500`；最大 `2500` 毫秒 |

    保留脚本生成的 `AzureWebJobsStorage`、运行时和部署存储设置、`EPP_DECRYPTION_KEY_PEM`、`EPP_ENCRYPTION_KEY_ID` 及监视设置。不要把本地测试密钥复制到 Azure。

4. 保存并重启 Function App，确认 Key Vault 引用解析成功。若解析失败，检查版本是否启用、Function 系统分配标识是否具有 **Key Vault Secrets User**，以及 Key Vault 网络访问是否允许该应用。
5. 临时凭据更新时同步更新 ID、Secret 和 SecurityToken 引用；带版本引用不会自动切换到新版本。更新解密证书时也需协调应用注册中的公共证书，再重复评估与投递验证。

## 7. 检查部署和入站身份验证

1. Function App → **Functions**，确认存在 `SendOtp`。
2. Function App → **Authentication**，确认下列设置，不要关闭 Easy Auth 来绕过测试失败：

   | 项目 | 预期 |
   | --- | --- |
   | 身份验证 | 启用，所有请求必须经过身份验证 |
   | 未经身份验证的请求 | `HTTP 401`，不是登录重定向 |
   | HTTPS | 必需 |
   | Entra 身份提供程序 | 启用；客户端 ID 为部署摘要中的应用客户端 ID |
   | 颁发者与受众 | 客户租户特定颁发者、该终结点的精确受众 |
   | 允许的应用程序 | 部署配置的获批 Microsoft 调用方，不是任意应用 |
   | 排除身份验证的路径 | 空，`/api/SendOtp` 必须受保护 |

3. 不带令牌发送一次检查请求，该检查不会发送短信：

   ```powershell
   $endpoint = 'https://<function-host>/api/SendOtp'
   $response = Invoke-WebRequest -Uri $endpoint -Method Post -ContentType 'application/json' `
       -Body '{}' -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 30
   if ($response.StatusCode -ne 401) { throw "Expected 401; got $($response.StatusCode)." }
   ```

4. 由测试人员使用未经授权的调用方凭据验证拒绝行为，预期 `401` 或 `403`。普通 `az account get-access-token` 令牌不是获授权的 Microsoft 调用方，不能用来证明完整评估成功。

## 8. 配置短信评估并验证

使用 **Graph Explorer**（`https://developer.microsoft.com/graph/graph-explorer`），登录客户租户。该入口是操作工具，不需要另行阅读外部指南。以下使用 Microsoft Graph **beta**；beta API 可能变化且不受生产应用支持保障，生产变更前确认租户支持的管理流程。

1. 激活 **Authentication Policy Administrator**，授权委托权限 `Policy.ReadWrite.AuthenticationMethod`。
    - 在 **Microsoft Entra 管理中心**切换到客户租户，进入 **Identity governance → Privileged Identity Management → My roles → Microsoft Entra roles**。
    - 在 **Eligible assignments** 中找到 **Authentication Policy Administrator（身份验证策略管理员）**，点击 **Activate**，填写原因和时长，完成 MFA 及所需审批；确认角色出现在 **Active assignments** 中。
    - 已有有效分配则无需激活；没有角色分配时，请租户管理员分配，不能自行激活。
    - 使用同一租户和账号登录 **Graph Explorer**，输入下方请求 URL，在 **Modify permissions** 中找到 `Policy.ReadWrite.AuthenticationMethod` 并点击 **Consent**。若提示需要管理员批准，请联系有权限的租户管理员。
    - 完成后重新登录 Graph Explorer。角色激活和 Graph 权限同意是两项独立操作，均需完成。

2. 选择 **GET**，请求下列 URL，保存返回的原策略到受限存储，记录 UTC 时间和操作人：

   ```http
   GET https://graph.microsoft.com/beta/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/sms
   ```

3. 确认短信方法已对测试用户启用、测试用户已注册可接收短信的号码。不要在本次操作中擅自改变原有方法状态、用户范围或其他策略属性。与策略管理员商定试点范围、观察时间和回滚条件。
4. 改为 **PATCH**，使用同一 URL，`Content-Type: application/json`，填写：

    ```json
    {
      "@odata.type": "#microsoft.graph.smsAuthenticationMethodConfiguration",
      "telecomProviderSettings": {
        "url": "https://<function-host>/api/SendOtp",
        "appId": "<application-client-id-from-summary>",
        "isEvaluationModeEnabled": true,
        "migrationPercentage": 1
      }
    }
    ```

    `1` 是示例评估比例，不保证一次测试就路由到此终结点；采用管理员批准的 `0–100` 整数比例。更新时始终包含这四个提供商设置。若策略自备份后已被他人修改，先停止并重新确认。
5. 预期 PATCH 返回 `204 No Content`；再 GET，核对 URL、**应用客户端 ID**、评估标志和比例。
6. 通过租户提供的测试流程，让试点用户触发短信验证，并确认请求实际路由至当前 Function。获授权的测试操作人员也可使用租户支持的测试入口发送加密评估请求。

用于核对测试请求的格式如下；不要把占位 JWE 当成有效请求直接发送：

```json
{
  "type": "microsoft.mfa.otpDeliver.v1",
  "channel": 1,
  "mode": 2,
  "encryptedDeliveryContext": "<compact JWE encrypted with registered public certificate>",
  "tenantId": "<customer-tenant-id>",
  "correlationId": "<safe-test-correlation-id>",
  "ttlSeconds": 30
}
```

解密后的内容必须包含非空 `nonce`、`phoneNumber`、`message`；阿里云实时发送还必须有字符串 `otp`。
- `channel: 1` 表示短信，`mode: 2` 表示评估，`mode: 1` 表示实时。

评估预期：`200`，响应中的 `nonce` 与解密后的值完全一致，`correlationId` 对应测试请求，`providerStatus` 为 `accepted`；Function 日志出现 `Evaluation request completed`，不调用阿里云。评估成功不证明 AccessKey、模板或短信投递可用。

## 9. 实时验证、灰度和回滚

1. 评估通过后，提交完整 `telecomProviderSettings`，将 `isEvaluationModeEnabled` 设为 `false`，保持批准的小比例；PATCH 后 GET 核对。
2. 使用受控手机号触发短信，确认 Function 收到字符串 OTP，并检查：

   | 检查 | 通过标准 |
   | --- | --- |
   | Function 响应 | `200`、匹配的 nonce，`providerStatus: accepted` |
   | 阿里云接受 | HTTP 成功、业务 `Code=OK`，短信控制台有对应发送记录 |
   | 实际送达 | 手机收到短信，验证码匹配并完成验证 |

3. 在 **Application Insights** 或 **Log stream** 中按时间和关联标识核对提供商响应及请求完成日志。仅保存脱敏时间、状态、耗时和关联标识，不记录手机号、OTP、nonce、令牌或正文。
4. 三项通过且无回滚触发条件后，按批准的观察窗口逐步提高 `migrationPercentage`，每次 GET 核对。此配置仅用于短信。
5. 失败时停止放量，恢复第 8 节备份的提供商设置并 GET 核对；此前无配置则由策略管理员清除新增配置。仅将评估标志改为 `true` 不算回滚，确认流量恢复前保留原终结点。

### 常见失败的处理顺序

| 现象 | 优先检查 |
| --- | --- |
| 构建或打包失败 | .NET 11 SDK、还原错误、ZIP 输出路径是否已存在 |
| 找不到 `aliyun` | 指定仓库的已推送提交是否包含目录条目和 `aliyun.json` |
| Azure 中找不到 `SendOtp` | 发布包结构、运行时是否为 .NET 11 隔离模式、启动日志；不要继续策略激活 |
| 无令牌请求不是 `401` | Easy Auth、HTTPS、允许的路径和平台访问限制 |
| 授权测试仍为 `401/403` | 调用方、客户租户、受众、应用角色分配与 Easy Auth 允许列表 |
| `400` / `decryption_failed` | JWE 是否完整、算法、公共证书与私钥版本是否匹配；不要在日志中输出正文 |
| `400` / 提供商选择失败 | `EPP_PROVIDER_NAME=aliyun`，当前运行包是否匹配 |
| `502` / 凭据或配置失败 | Key Vault 引用、AccessKey、`apiKey` 大小写、HTTPS 根地址、签名和模板设置 |
| 提供商拒绝或 `429` | 阿里云业务错误、RAM 权限、模板审核、号码格式、限流及账户状态 |
| `504` 或客户端超时 | 先查阿里云发送记录和受控手机，再决定是否重试，避免重复短信 |
| `200` 但手机未收到 | 短信控制台的送达记录、号码和运营商结果；`200` 只表示接受 |

- 超时和失败不自动重试。更换部署包、凭据、证书或身份验证配置后，重做第 7–9 节验证。
- 交接保存部署摘要、包版本与哈希、策略备份和脱敏验证结果，明确凭据、证书、告警及回滚负责人。
