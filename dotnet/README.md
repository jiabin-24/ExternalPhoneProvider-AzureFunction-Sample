# C# 实现

[文档](../docs/README.md) | [HTTP 契约](../docs/CONTRACT%20-%20zh-CN.md) | [配置](#environment-configuration)

基于 Azure Functions v4 的 **.NET 10 隔离工作进程**实现。
引导式部署在 Linux Flex Consumption 或 Premium 计划上运行，每个 Function App 使用一个提供商。

## 部署示例

按照[部署指南](../docs/GETTING-STARTED%20-%20zh-CN.md)操作，并指定 `-Language csharp`，
然后完成[提供商授权与终结点验证](../docs/ONBOARDING%20-%20zh-CN.md)。

## 本地开发

安装 .NET 10 SDK，在 `dotnet` 目录中运行：

```powershell
dotnet build
dotnet test tests
```

测试使用本地测试数据和模拟依赖。要在本地运行 Function，请安装
[Azure Functions Core Tools v4](https://learn.microsoft.com/zh-cn/azure/azure-functions/functions-run-local)
和 Azurite，并创建下述本地配置。
本地主机应仅允许本机访问；Easy Auth 在 Azure 中运行。

部署时，请[构建 C# 软件包](../TECHNICAL.md#build-zips-locally)，配置
[Easy Auth](../docs/ONBOARDING%20-%20zh-CN.md)，并重新执行部署后的检查。

<a id="environment-configuration"></a>
## 环境配置

在 [host.json](host.json) 同级目录创建不纳入版本控制的 `local.settings.json`。
本地评估时，启动 Azurite 并替换测试密钥占位符：

```json
{
  "IsEncrypted": false,
  "Values": {
    "AzureWebJobsStorage": "UseDevelopmentStorage=true",
    "FUNCTIONS_WORKER_RUNTIME": "dotnet-isolated",
    "EPP_DECRYPTION_KEY_PEM": "<base64 of your local test private PEM>"
  }
}
```

Core Tools 会将 `Values` 加载到环境变量中；直接运行工作进程和测试时不会自动加载。
修改配置后请重启主机。项目会从发布输出中排除本地配置文件。

Azure 部署配置见[共享配置参考](../TECHNICAL.md#configure-environment-variables)
和[示例配置](../docs/local.settings.sample.json)。
当前 .NET 应用仅注册阿里云提供商；其他提供商的源码保留，但不参与运行时选择。
请按下节配置阿里云凭据与短信 HTTPS 终结点。
Azure 中的解密密钥使用带版本的 Key Vault 引用；本地评估使用本地测试密钥。

<a id="aliyun-sms-net-only"></a>
### 阿里云短信（仅 .NET）

[AliyunProvider](Src/Providers/AliyunProvider.cs) 使用 ACS3-HMAC-SHA256 签名调用短信服务的
`SendSms` API，而不是号码认证服务的 `SendSmsVerifyCode`。
它将 Entra 提供的 `otp` 原样传入模板的 `code` 参数；缺少 OTP 时会报错，不发送短信。
已审核的短信模板必须使用 `${code}`，且不得要求其他参数。
阿里云根据已审核模板生成短信内容，因此不会发送请求中的 `message`。
仅支持中国大陆手机号（11 位数字，可带 `+86` 前缀）；语音请求会报错，不调用提供商。

部署 .NET 软件包后，手动配置 Function App 应用设置：

| 设置 | 值 |
| --- | --- |
| `EPP_PROVIDER_NAME` | `aliyun` |
| `EPP_PROVIDER_AUTH_MODE` | `apiKey` |
| `EPP_PROVIDER_SMS_ENDPOINT` | `https://dysmsapi.aliyuncs.com/` |
| `ALIBABA_CLOUD_ACCESS_KEY_ID` | 具有 `SendSms` 调用权限的阿里云 RAM AccessKey ID |
| `ALIBABA_CLOUD_ACCESS_KEY_SECRET` | AccessKey 密钥 |
| `ALIBABA_CLOUD_SECURITY_TOKEN` | 可选 STS 令牌；使用临时凭据时必填 |
| `ALIYUN_SMS_SIGN_NAME` | 已审核的短信签名 |
| `ALIYUN_SMS_TEMPLATE_CODE` | 已审核的短信模板代码 |

Azure 中的凭据应使用 Key Vault 应用设置引用；不要将含凭据的本地配置或源代码提交到仓库。
临时凭据必须由外部机制在过期前刷新。终结点必须是无查询参数的 HTTPS 根地址。
共享部署脚本和其他语言实现尚不包含阿里云接入流程。评估模式仍无需提供商配置。
HTTP 状态成功且 `Code=OK` 仅表示提供商已接受请求，不表示收件人已收到短信。
超时和失败不会自动重试；手动重试前请先确认投递情况。

## 请求行为

`POST /api/SendOtp` 遵循 [HTTP 契约](../docs/CONTRACT%20-%20zh-CN.md)。
Easy Auth 在 Azure 中验证调用方。Functions 主机会在处理程序执行前绑定 `EntraSendOtpPayload`，
因此格式错误的 JSON 或无效枚举值可能在应用日志记录前就触发主机生成的错误。

**评估模式（Evaluation）**在调用提供商前返回 nonce。
**实时模式（Live）**获取提供商凭据，并通过选定适配器发送请求。
实时模式成功仅表示提供商已接受请求；请另外确认实际投递结果，并在重试前排查超时原因。

另见[内置提供商行为](../TECHNICAL.md#built-in-providers)和
[凭据获取](../TECHNICAL.md#provider-settings-and-credential-acquisition)。

## 源码

| 源码 | 用途 |
| --- | --- |
| [Program.cs](Program.cs) | 注册主机、提供商、凭据服务和 HTTP 客户端 |
| [SendOtp.cs](Functions/SendOtp.cs) | 请求处理与投递编排 |
| [AppConfig.cs](Src/AppConfig.cs) | 部署配置 |
| [EntraSendOtpPayload.cs](Src/EntraSendOtpPayload.cs) | 请求信封绑定与验证 |
| [JweDeliveryContext.cs](Src/JweDeliveryContext.cs) | JWE 解密与投递上下文 |
| [CredentialTokenService.cs](Src/CredentialTokenService.cs) | 有超时限制的提供商凭据获取 |
| [OAuthCredentialSource.cs](Src/OAuthCredentialSource.cs) | 托管身份断言交换与可复用 SDK 客户端 |
| [AliyunAcs3Signer.cs](Src/AliyunAcs3Signer.cs) | 阿里云 ACS3 请求签名 |
| [OtpLog.cs](Src/OtpLog.cs) | 类型化结构化日志 |
| [PhoneProviderBase.cs](Src/PhoneProviderBase.cs) | 提供商接口与共享 JSON/HTTP 传输 |
| [Providers](Src/Providers/) | 提供商请求与响应映射 |
| [Models.cs](Src/Models.cs) | 结果类型与共享记录 |
| [tests](tests/) | 离线测试 |

扩展示例时，请参考[电话服务提供商指南（BYOT）](../docs/Telephony%20provider%20guide-%20Bring%20Your%20Own%20Telephony%20%28BYOT%29%20-%20zh-CN.md)。
诊断问题时，请检查部署后的[运行时日志格式](../docs/MONITORING%20-%20zh-CN.md)
和[采集配置](../docs/APPLICATION-INSIGHTS%20-%20zh-CN.md)。
