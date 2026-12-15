<a id="send-otp-api"></a>
# 发送 OTP API

[文档](README.md) | [技术参考](../TECHNICAL.md) | [应用程序日志](LOGGING%20-%20zh-CN.md)

接收来自 Microsoft Entra ID 的加密短信或语音请求。

| 属性 | 值 |
| --- | --- |
| 方法 | `POST` |
| 路径 | `/api/SendOtp` |
| 身份验证 | Microsoft Entra ID 持有者令牌，由 Easy Auth 验证 |
| 内容类型 | `application/json` |

> [!IMPORTANT]
> Easy Auth 必须在 Function 运行前验证获准的 Microsoft 调用方。
> 加密保护请求数据；它不对调用方进行身份验证。

<a id="authentication"></a>
## 身份验证

配置 HTTPS、受信任的租户颁发者、终结点应用程序受众，以及获准的 Microsoft 调用方允许列表。
未经身份验证的请求返回 `401`。
请参阅 [Easy Auth 检查清单](ONBOARDING%20-%20zh-CN.md#manual-deployment-trust-checklist)。

<a id="1-http-api"></a>
<a id="http-request"></a>
## HTTP 请求

```http
POST https://<function-host>/api/SendOtp
Content-Type: application/json
Authorization: Bearer <access-token>
```

<a id="request-headers"></a>
### 请求标头

| 标头 | 值 |
| --- | --- |
| `Authorization` | 由 Easy Auth 使用的持有者令牌 |
| `Content-Type` | `application/json` |
| `x-ms-correlation-id` | 可选的关联值 |
| `x-ms-client-request-id` | 可选的请求标识符 |

提供商请求使用独立的 OAuth 令牌。

<a id="request-body"></a>
### 请求正文

```json
{
  "type": "microsoft.mfa.otpDeliver.v1",
  "channel": 1,
  "mode": 1,
  "encryptedDeliveryContext": "<compact JWE>",
  "tenantId": "<tenant ID>",
  "correlationId": "<correlation ID>",
  "ttlSeconds": 30
}
```

| 字段 | 必需 | 描述 |
| --- | --- | --- |
| `type` | 是 | `microsoft.mfa.otpDeliver.v1` |
| `channel` | 是 | 短信使用 `1` 或 `"sms"`；语音使用 `2` 或 `"voice"` |
| `mode` | 是 | 发送使用 `1` 或 `"live"`；不发送的验证使用 `2` 或 `"evaluation"` |
| `encryptedDeliveryContext` | 是 | 包含传送数据的紧凑 JWE |
| `tenantId` | 否 | 租户元数据；提供商选择来自部署配置 |
| `correlationId` | 否 | 关联值，存在时优先于标头 |
| `ttlSeconds` | 否 | 最大为 `2147483647` 的正整数；作为请求元数据进行验证，不作为传送截止时间强制执行 |

数值请使用 JSON 整数。请参阅[运行时验证详细信息](../TECHNICAL.md#request-validation-and-runtime-differences)。

<a id="encrypted-delivery-context"></a>
### 加密的传送上下文

JWE 使用 `RSA-OAEP-256` 和 `A256GCM`。解密后：

```json
{
  "nonce": "<nonce>",
  "phoneNumber": "+15551234567",
  "message": "Your verification code is 012345.",
  "otp": "012345",
  "locale": "en-US",
  "riskContext": {
    "scenario": "sign-in",
    "ipAddress": "203.0.113.10"
  }
}
```

以上值仅用于说明。

| 字段 | 必需 | 描述 |
| --- | --- | --- |
| `nonce` | 是 | 非空白字符串，评估或提供商接受后原样返回 |
| `phoneNumber` | 是 | 非空白接收方号码；提供商传送时使用 E.164 格式 |
| `message` | 是 | 包含验证码的非空白本地化消息 |
| `otp` | 否 | 独立的验证码字符串；保留前导零 |
| `locale` | 否 | 适配器使用的消息或语音区域设置 |
| `riskContext` | 否 | 风险信号对象或 `null` |

`otp` 可以省略或为 `null`。`riskContext.scenario` 和 `riskContext.ipAddress` 为可选的字符串或 `null`。
Telesign 将这两个字段原样转发到其 API；请使用提供商接受的值。
请参阅[提供商映射](../TECHNICAL.md#built-in-providers)。

不要将解密字段和加密有效负载写入日志。
有关密钥处理和限制，请参阅 [JWE 验证](../TECHNICAL.md#jwe-validation-and-key-handling)。

<a id="evaluation-no-provider-send"></a>
<a id="modes"></a>
## 模式

- **评估：**验证信封和解密，然后在执行提供商操作前返回 nonce。
- **实时：**通过配置的提供商发送，并在确认接受后返回成功。

Easy Auth 在任一模式运行前验证调用方。评估测试终结点路径；受控实时测试验证提供商授权和传送。

<a id="success-response"></a>
## 成功响应

```http
HTTP/1.1 200 OK
Content-Type: application/json
```

```json
{
  "nonce": "<decrypted nonce>",
  "correlationId": "<correlation value>",
  "providerStatus": "accepted"
}
```

| 字段 | 描述 |
| --- | --- |
| `nonce` | 原始的已解密 nonce |
| `correlationId` | 选定的请求关联值或生成的请求 ID |
| `providerStatus` | 评估或实时接受时为 `"accepted"` |

实时接受并不确认接收方已经收到消息。

<a id="http-status-codes"></a>
## HTTP 状态代码

| 状态 | 含义 |
| --- | --- |
| `200 OK` | 评估已完成或提供商已接受请求 |
| `400 Bad Request` | 请求或加密内容无效、提供商选择缺失/无法识别，或除限流外的提供商 `4xx` |
| `401 Unauthorized` | 入站调用方身份验证失败 |
| `403 Forbidden` | 入站调用方授权或平台访问被拒绝 |
| `422 Unprocessable Entity` | 明确的提供商风险或策略阻止 |
| `429 Too Many Requests` | 提供商限流 |
| `500 Internal Server Error` | 意外的处理程序失败 |
| `502 Bad Gateway` | 提供商配置、凭据获取、网络或响应处理失败 |
| `504 Gateway Timeout` | 提供商请求超时 |

提供商 HTTP `401` 和 `403` 映射为终结点 `400`；请调查出站提供商授权，而非入站调用方策略。
重试前请检查已超时的实时请求，因为提供商可能已经接受它。

<a id="provider-blocks"></a>
### 提供商阻止

已识别的提供商阻止（如 Telesign `3072` 或 Soprano `BLOCKED`）映射为终结点 `422`，
并包含 `error: "provider_blocked"`。失败和被阻止的响应省略 `nonce` 和 `providerStatus`。

此响应描述本示例的尝试。Microsoft Entra ID 的路由和回退行为由租户的身份验证配置控制。

<a id="error-response"></a>
## 错误响应

```json
{
  "error": "provider_delivery_failed",
  "requestId": "<request ID>",
  "correlationId": "<correlation ID>"
}
```

| 错误 | 含义 |
| --- | --- |
| `bad_request` | 请求数据无效或解密上下文不完整 |
| `decryption_failed` | 加密内容无法解密或解析 |
| `provider_delivery_failed` | 提供商选择、配置、凭据、传输或响应失败 |
| `provider_blocked` | 明确的提供商风险或策略阻止 |
| `delivery_failed` | 意外的处理程序失败 |

错误包含生成的 `requestId`。可用时还包含 `correlationId` 和安全的验证 `reason`。
Easy Auth 和 C# 输入绑定失败发生在处理程序之前，可能具有不同的响应格式。

对于凭据获取失败，请使用关联的应用程序事件：
`request_failed`、阶段 `provider_credentials`、原因 `credential_unavailable` 和状态 `502`。
请参阅[凭据诊断](LOGGING%20-%20zh-CN.md#credential-diagnostics)
和[故障排除](../setup/docs/Troubleshooting.md#provider-credential-acquisition-fails)。
