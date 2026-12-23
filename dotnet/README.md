# C#：构建、部署和验证阿里云短信终结点

**世纪互联（21V）**：直接跳到[世纪互联直连](#世纪互联直连独立部署入口)。

**全球版 Azure**：准备环境 → 本地构建 → 打包 → 部署 Azure → 配置凭据 → 评估 → 实时短信验证。
命令使用 **PowerShell 7+**。除“本地运行”外，均在仓库根目录执行。

> 当前 [Program.cs](Program.cs) 注册阿里云直连和可选的阿里云转发适配器。本文默认部署直连模式；跨云 Python 转发模式及额外身份授权步骤见 [阿里云短信转发服务](../aliyun-sms-relay/README.md)。本文部署的是 Azure Functions v4、.NET 11 隔离工作进程；全球版使用 Linux x64，世纪互联使用 Windows x64，每个 Function App 使用一个提供商。不要直接选择 Infobip、Soprano 或 Telesign 来部署当前 .NET 包；也不要为此终结点启用语音路由。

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

- 具有所选产品调用权限的 RAM AccessKey ID 和 Secret：短信服务需要 `dysms:SendSms`，号码认证服务需要 `dypns:SendSmsVerifyCode`。
- 与所选产品匹配的签名和模板：短信服务使用已审核签名、只要求 `${code}` 的模板；号码认证服务使用系统赠送签名和匹配的赠送模板，支持 `code`、`min` 参数。两套产品的签名、模板不能混用。
- 可接收测试短信、符合所选阿里云产品要求的手机号；国际及港澳台短信需使用对应的签名和模板。
- 若使用临时凭据，还需 STS SecurityToken 和过期前的外部刷新机制。

该实现按配置的域名选择 `SendSms` 或 `SendSmsVerifyCode`。请求必须携带字符串 `otp`，其前导零会保留并传入模板的 `code`；短信内容由阿里云模板生成，不直接发送 `message`。号码认证服务传入具体验证码，不使用 `##code##`，验证码仍由 Entra 核验，不调用阿里云的 `CheckSmsVerifyCode`。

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

### 世纪互联直连（独立部署入口）

`aliyun-21v` 使用 **Windows Consumption（Y1 / Dynamic）**，不依赖 Flex Consumption。先登录全球版 Azure 执行身份配置脚本，再切换世纪互联登录并执行部署脚本。全球版阶段不部署 Azure 资源；世纪互联阶段自动生成 Windows x64 包，无需手动定义编译符号或配置 Easy Auth。只执行本节，不要用全球版 ZIP 覆盖。Consumption 按使用量计费，可能有冷启动；存储、Key Vault 和监控遥测可能另计费用。

世纪互联脚本通过 Bicep 增量部署资源和角色；密钥、应用设置及代码发布仍由脚本处理。重跑时先校验资源归属，仅创建缺失资源，不覆盖已有资源或自定义设置；关键配置不符时停止，而不是自动修复所有配置漂移。不要同时对同一个资源组运行多个部署。

脚本自动创建 Azure Files 内容共享，其连接字符串作为版本化机密存入 Key Vault，不写入 CLI 参数或明文应用设置。Azure Files 要求存储账号启用共享密钥；函数宿主存储仍使用托管身份。部署账号还需有存储账号 `listKeys` 权限。脚本在创建资源前读取世纪互联目标区域的 Windows 运行时能力，兼容 API 返回的 `11.0` 和 `v11.0` 版本格式；若不支持 .NET 11 隔离进程，会明确停止，不会自动降级运行时。

脚本还会创建基于 Log Analytics 的 Application Insights，默认保留 30 天，通过 Function 的系统分配托管标识和 **Monitoring Metrics Publisher** 角色进行数据引入，并禁用本地身份验证。目标区域必须支持这些资源。

**重复部署**：按第 2～6 步重新执行，保留本机全球版配置文件，沿用原订阅、资源组、区域和 Function App 名称。全球版阶段复用已有应用、证书、角色和授权；私钥自动读取，只需重新输入 AccessKey。部署脚本复用原资源和 URL，重新发布代码，更新配置，仅为变化的密钥创建新版本。旧部署缺少监控资源时会自动补建；如果已有不同的 Application Insights 配置，脚本会停止，避免覆盖。更新期间服务会短暂中断；发布或验证失败后，检查公网访问状态，修复后重新执行。

**1. 准备环境**

- 在仓库根目录打开 PowerShell 7.5+，安装 .NET 11 SDK、最新版 Azure CLI 和 Bicep CLI（`az bicep version`）。
- 全球版：身份配置账号需有创建和管理应用、应用角色授权权限，通常需要激活 Privileged Role Administrator；订阅 Owner 不等于 Entra 管理员。应用、加密证书和私钥由脚本自动创建，无需手动准备。
- 两阶段在同一台 Windows 电脑、同一 Windows 用户下执行。私钥使用 Windows DPAPI 加密保存在仓库外的 `$HOME\.azure-epp\aliyun-21v-global.json`，不会写入日志或明文 PEM 文件。保留此文件以便重试和更新，不要提交到 Git；切换 Azure 登录不会改变其解密权限。
- 首次部署：确认世纪互联订阅已注册 `Microsoft.Web`、`Microsoft.Storage`、`Microsoft.KeyVault`、`Microsoft.Insights` 和 `Microsoft.OperationalInsights`，且有订阅范围部署、创建资源组和资源以及分配角色的权限。使用新资源组和唯一的 Function App 名称。
- 更新部署：确认有资源组范围部署、Function App 发布和配置权限、原 Key Vault 的机密读写权限，以及创建监控资源和分配角色的权限。仅支持本脚本创建的完整 Windows Consumption 部署；原有核心资源缺失或部署标签不匹配时会停止，不会把已有 FC1/Linux 资源原地转换为 Windows。如果之前在 FC1 能力预检处失败且尚未创建资源，可直接重跑世纪互联阶段；全球版应用、证书和本机配置无需重新创建。

**2. 登录全球版 Azure 并执行身份配置**

在同一个 PowerShell 终端依次执行本节命令。首次运行自动创建专用单租户应用和 12 个月 RSA-2048 加密证书、注册公钥，并配置 `Epp.Invoke` 和 Microsoft Phone Provider 的 Graph `Application.Read.All`，最后读取验证。后者允许读取租户内所有应用的配置，请评估并批准。本阶段不部署全球版 Azure 资源或激活短信路由策略。

```powershell
$globalTenant = '<全球版租户 ID>'
$env:AZURE_CONFIG_DIR = Join-Path $HOME '.azure-epp-global'
az cloud set --name AzureCloud
if ($LASTEXITCODE) { throw '切换全球版云环境失败' }
az login --tenant $globalTenant --allow-no-subscriptions --output none
if ($LASTEXITCODE) { throw '全球版登录失败' }
.\setup\Setup-Epp.ps1 -Provider aliyun-21v -ConfigureGlobal `
    -TenantId $globalTenant -ApproveDeployment
```

只有身份配置验证成功后，才继续切换世纪互联。后续运行自动复用配置文件中记录的应用和证书；失败时保留配置文件，修复权限后重跑。若已有同名角色不兼容或注册的加密证书与本机记录不符，脚本会停止，不会覆盖或删除它们。证书到期前 30 天内会停止并要求处理，不会自动轮换生产密钥。

如需使用尚未配置加密证书的已有专用单租户应用，可加 `-ApplicationId '<客户端 ID>'`；已有加密证书但没有对应本机配置文件时，脚本不会猜测或替换私钥。多套部署使用不同的 `-GlobalConfigurationPath`，两个阶段传入同一路径。

**3. 切换世纪互联、登录并选择订阅**

```powershell
$env:AZURE_CONFIG_DIR = Join-Path $HOME '.azure-epp-china'  # 单独保存 CLI 登录配置
az cloud set --name AzureChinaCloud
if ($LASTEXITCODE) { throw '切换云环境失败' }
az login --tenant '<世纪互联租户 ID>' --output none
if ($LASTEXITCODE) { throw '登录失败' }
$subscription = '<世纪互联订阅 ID>'
az account set --subscription $subscription
if ($LASTEXITCODE) { throw '选择订阅失败' }
```

**4. 填写参数**

全球版租户、应用受众、令牌版本、证书 Key ID 和私钥由脚本从已验证的本机配置自动读取，不需填写。阿里云短信服务选 `sms`，号码认证服务选 `verification`。按提示输入 RAM AccessKey，不使用临时 STS 凭据。

```powershell
$china = @{
    SubscriptionId = $subscription
    ResourceGroupName = 'rg-entra-sms'
    Location = 'chinaeast2'  # 仅为示例；区域不支持 Windows Consumption 或 .NET 11 隔离进程时，脚本会在创建资源前停止
    FunctionAppName = '<唯一的 Function App 名称>' # exp: entra-sms-app
    AliyunAccessKeyId = Read-Host 'Aliyun RAM AccessKey ID' -AsSecureString
    AliyunAccessKeySecret = Read-Host 'Aliyun RAM AccessKey Secret' -AsSecureString
    SmsProduct = 'sms'
    SmsSignName = '<短信签名>'
    SmsTemplateCode = '<模板编号>'
}
```

**5. 执行世纪互联部署**

```powershell
try {
    .\setup\Setup-Epp.ps1 -Provider aliyun-21v -ChinaSettings $china -ApproveDeployment
} finally {
    $china.AliyunAccessKeyId.Dispose()
    $china.AliyunAccessKeySecret.Dispose()
}
```

**6. 验证并切换**

- 确认脚本对 `/api/SendOtp` 的匿名 POST 测试返回 `401`。在全球版 BYOT 测试策略中填写脚本输出的 HTTPS 地址，完成评估和受控短信测试后再切换生产策略。保留旧端点以便回退。
- 在 Function App 的 **Monitoring > Application Insights** 打开关联资源；经过授权的测试后，在工作区查询 `AppRequests` 和 `AppTraces`，确认遥测实际到达。日志可能延迟数分钟，详细排查见 [Application Insights](../docs/APPLICATION-INSIGHTS%20-%20zh-CN.md)。
- 检查并移除不再需要的部署者权限。若部署中断，检查公网访问并按需停用 Function；已创建的资源不会自动删除，仍可能产生费用。

## 3. 生成部署 ZIP

回到仓库根目录，使用现有打包脚本：

```powershell
.\package-dotnet.ps1 -OutputPath .\artifacts\dotnet\released-package.zip
```

预期输出 ZIP 的完整路径和大小。该包为框架依赖的 .NET 11 Linux x64 发布包。函数元数据生成在程序集内，`worker.config.json` 中的 `workerIndexing` 为 `true`。不要直接压缩源码目录；若目标 ZIP 已存在，指定另一个输出文件名。

世纪互联使用同一个脚本的 `-China` 模式，生成 Windows x64 包并包含 `aliyun-21v.json` 标记：`.\package-dotnet.ps1 -China`。世纪互联部署会自动调用，无需另行打包。

## 4. 部署到 Azure

在仓库根目录替换占位符后运行；不要添加 `-ApproveDeployment`，先保留人工审批：

```powershell
$tenantId = '<customer-tenant-id>'
$subscriptionId = '<subscription-id>'

az login --tenant $tenantId
if ($LASTEXITCODE -ne 0) { throw 'Azure login failed.' }
az account set --subscription $subscriptionId
if ($LASTEXITCODE -ne 0) { throw 'Subscription selection failed.' }

.\setup\Setup-Epp.ps1 `
    -TenantId $tenantId `
    -SubscriptionId $subscriptionId `
    -Provider aliyun `
    -Location eastasia `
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
    - 复用时自动查询当前订阅、应用和资源前缀对应的 Key Vault，查找与所选已注册证书匹配的唯一启用版本，包括非最新版本，并继续验证公钥、有效期和私钥引用元数据。
    - 未找到唯一匹配或查询失败时，交互模式才要求输入带版本的证书 URL；非交互模式报错，不会自动创建新证书。使用其他 Vault 或更改资源前缀时，可显式传入 `-KeyVaultCertificateId`；自动查询需要证书列表读取权限。
5. 等待部署和 Function 注册验证完成，不要以 ZIP 上传完成作为成功标准。

部署完成后，确认并保存以下内容：

- **资源与访问配置**：资源组、Function App、计划、存储、Key Vault 和监视资源，以及入站 Easy Auth、Microsoft 调用方授权、加密证书和解密密钥引用。API-key 模式使用单租户应用。
- **运行时**：使用 FC1 或 EP1；FC1 运行时版本为 `11.0`，EP1 Linux 堆栈为 `DOTNET-ISOLATED|11.0`。
- **部署包**：`-PackagePath` 使用本地 ZIP，校验包结构并记录哈希，不下载发布包或比对发布校验和。
- **交接资料**：保存 `artifacts\epp-output` 中的部署摘要和公共 `.cer`，记录 `endpointUrl`、`applicationId`、`encryptionKeyId`、`certificateExpiresUtc`、资源名称及包哈希，不包含私钥或凭据。

部署失败时，使用相同的 `-ApplicationId` 和资源前缀重跑，不重新创建应用或删除资源组。应用客户端 ID 可从 `application-<client-id>.json` 找回。

<a id="aliyun-sms-net-only"></a>
## 5. 配置阿里云凭据和应用设置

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
    | `EPP_PROVIDER_SMS_ENDPOINT` | 短信服务：`https://dysmsapi.aliyuncs.com/`；号码认证服务：`https://dypnsapi.aliyuncs.com/`。仅支持这两个域名，使用 HTTPS 根地址，不含查询参数 |
    | `ALIBABA_CLOUD_ACCESS_KEY_ID` | `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/aliyun-access-key-id/<version>)` |
    | `ALIBABA_CLOUD_ACCESS_KEY_SECRET` | `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/aliyun-access-key-secret/<version>)` |
    | `ALIYUN_SMS_SIGN_NAME` | 所选产品的签名：短信服务已审核签名，或号码认证服务赠送签名 |
    | `ALIYUN_SMS_TEMPLATE_CODE` | 所选产品匹配的模板代码 |
    | `ALIBABA_CLOUD_SECURITY_TOKEN` | 仅临时凭据需要，使用对应的 Key Vault SecretUri 引用 |
    | `EPP_PROVIDER_TIMEOUT_MS` | 可选，默认 `1500`；最大 `2500` 毫秒 |
    | `EvaluationUsers` | 可选，评估模式真实发送的手机号白名单，多个用英文逗号分隔，例如 `13800138000,+8613900139000`。不是 UPN；忽略名单项两端空格。完整号码精确匹配；11 位纯数字也可匹配解析国际号码后去掉国家区号的本地号码。未配置或未命中时不调用提供商 |

    保留脚本生成的 `AzureWebJobsStorage`、运行时和部署存储设置、`EPP_DECRYPTION_KEY_PEM`、`EPP_ENCRYPTION_KEY_ID` 及监视设置。不要把本地测试密钥复制到 Azure。

    号码认证分支发送 `PhoneNumber`、`CountryCode=86`、`TemplateParam={"code":"<Entra otp>","min":"5"}` 和 `ValidTime=300`；这里的五分钟为阿里云参数，不改变 Entra 的验证码有效期。设置 `ReturnVerifyCode=false`、`AutoRetry=0`，不要求返回验证码、不自动更换签名重试；两个分支均不自动重发，也不在失败时切换另一套 API。号码认证响应需 HTTP 成功、`Code=OK` 且 `Success=true` 才视为接受发送，并读取 `Model.BizId`。

4. 保存并重启 Function App，确认 Key Vault 引用解析成功。若解析失败，检查版本是否启用、Function 系统分配标识是否具有 **Key Vault Secrets User**，以及 Key Vault 网络访问是否允许该应用。
5. 临时凭据更新时同步更新 ID、Secret 和 SecurityToken 引用；带版本引用不会自动切换到新版本。更新解密证书时也需协调应用注册中的公共证书，再重复评估与投递验证。

## 6. 检查部署和入站身份验证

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

## 7. 配置短信评估并验证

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
```
URL: https://<function-host>/api/SendOtp
```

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

### 恢复原提供商设置

仅将备份中的 `telecomProviderSettings` 和短信 `@odata.type` 组成 PATCH，不要提交整个 GET 响应，也不要修改原有状态或用户范围。若备份值为 `null`，可尝试向本节的短信 URL 提交：

```json
{
  "@odata.type": "#microsoft.graph.smsAuthenticationMethodConfiguration",
  "telecomProviderSettings": null
}
```

[更新接口文档](https://learn.microsoft.com/graph/api/smsauthenticationmethodconfiguration-update?view=graph-rest-beta)未明确保证此字段接受 `null` 清除，以实际响应及 GET 核对为准。若拒绝清除，先在完整提供商设置中将 `migrationPercentage` 改为 `0`，暂停外部路由；这不等于删除配置。策略生效可能需要约一小时，确认原短信路径恢复前保留 Function。

## 8. 实时验证、灰度和回滚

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

## 9. BYOT 配置与证书维护补充

### 请求加密和管理员权限

BYOT 使用 HTTPS 传输，`encryptedDeliveryContext` 中的号码、OTP 等信息另以 JWE 加密：Entra 使用应用公钥，Function 使用对应私钥。Bearer Token 和 Easy Auth 验证调用方，解密与身份验证是两项独立检查。

| 操作 | 权限或配置 |
| --- | --- |
| 部署证书 | 应用管理和 Key Vault 权限；公钥写入 `keyCredentials`，私钥存于 Key Vault |
| 授权 Microsoft 读取公钥 | 授予其服务主体 Graph `Application.Read.All`，通常需要 Privileged Role Administrator |
| PATCH 短信路由策略 | Authentication Policy Administrator 和委托权限 `Policy.ReadWrite.AuthenticationMethod`，不是证书上传权限 |

### 证书数量与轮换（重要）

默认维护 **一张 BYOT 加密证书**：应用注册保存公钥，Key Vault 保存证书及私钥，Function 引用私钥 Secret 并记录 `EPP_ENCRYPTION_KEY_ID`。HTTPS 和 Microsoft 令牌签名证书不在轮换范围，其他已有凭据另行检查。

执行 [Setup-Epp.ps1](../setup/Setup-Epp.ps1)，选择 **Replace** 并批准计划，成功后会：

1. 创建新证书，更新 `EPP_DECRYPTION_KEY_PEM` 和 `EPP_ENCRYPTION_KEY_ID`。
2. 刷新并验证 Function 的 Key Vault 引用，再更新应用注册中的公钥。
3. 只保留一个获批的加密凭据，不删除非加密凭据及 Key Vault 历史对象。

脚本还会执行部署流程，不是定期或无中断轮换工具。旧公钥可能仍被缓存或用于在途请求，须安排维护窗口、协调共享终结点，并重做评估和受控实时验证。详见[证书维护说明](../setup/docs/README.md#encryption-certificate-selection)。

无版本 Secret 引用可自动获取最新版本，但[缓存可能延迟至 24 小时](https://learn.microsoft.com/azure/app-service/app-service-key-vault-references#understand-rotation)，公钥和 Key ID 仍须同步更新。本项目使用**带版本引用**，由脚本统一更新以确保密钥匹配，不依赖“最新版本”轮换。

### 跨租户托管边界

默认全球版部署流程将订阅、应用注册和 Easy Auth 的客户租户配置绑定在一起，不支持直接部署在租户 A 后，仅在租户 B 的策略中填写 A 的 URL 和 App ID。改成多租户应用也不会自动完成调用授权和证书配置。`aliyun-21v` 是独立的跨云部署路径，不使用默认流程。

- 推荐在 B 的订阅中部署，并使用 B 的应用注册，符合[官方 BYOT 流程](https://learn.microsoft.com/entra/identity/authentication/bring-your-own-telephony-set-up)。
- 若 Function 必须托管在 A，需要定制部署并确认支持边界，确保 B 侧用于加密的公钥与 Function 私钥匹配，同时正确验证令牌颁发者、受众和 Microsoft 调用方；当前脚本不提供此流程。
- 集中短信服务可采用 B 的 BYOT Function 调用 A 的短信后端。实际 BYOT 请求由 Microsoft Entra 服务发起，不是由用户直接调用 Function。
