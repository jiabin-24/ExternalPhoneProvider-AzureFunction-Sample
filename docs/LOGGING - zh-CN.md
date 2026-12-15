<a id="application-log-reference"></a>
# 应用程序日志参考

[文档](README.md) | [查找已部署的日志](MONITORING%20-%20zh-CN.md#runtime-specific-log-discovery) | [HTTP 契约](CONTRACT%20-%20zh-CN.md)

本参考定义安全的事件字段、请求流程和运行时差异。

| 需求 | 章节 |
| --- | --- |
| 比较运行时输出 | [运行时格式](#runtime-formats) |
| 跟踪一个请求 | [事件顺序](#event-sequence) |
| 解释 ID 和字段 | [安全字段和标识符](#safe-fields-and-identifiers) |
| 区分凭据失败 | [凭据诊断](#credential-diagnostics) |
| 配置收集 | [级别和收集](#levels-and-collection) |

**排除请求正文、解密字段、凭据、nonce、原始异常和提供商响应。**保持正文跟踪关闭。

<a id="runtime-formats"></a>
## 运行时格式

| 运行时 | 输出和上下文 |
| --- | --- |
| JavaScript | JSON 服务记录，包含不可变的请求上下文以及现有的 camelCase/`x-ms-*` 字段。 |
| Python | 标准 `logging`。`otp_log.py` 定义固定的事件 ID、名称、级别和字段。不可变的 `LoggerAdapter` 提供 Function 和 Microsoft 跟踪标识符。 |
| .NET | 标准 `ILogger`。`OtpLog` 定义源生成的 ID/名称。`ILogger.BeginScope` 提供 `FunctionName`、`FunctionRequestId`、`FunctionInvocationId`、`MsClientRequestId`、`MsCorrelationId` 和 `MsCorrelationIdSource`。 |

到达处理程序的请求在完成时发出 `request_completed`。
Easy Auth 和 C# 输入绑定错误可能发生在处理程序之前。
导出器控制格式和属性保留。字段名称因运行时而异，因此请验证
[已部署的架构](MONITORING%20-%20zh-CN.md#runtime-specific-log-discovery)。

<a id="event-sequence"></a>
## 事件顺序

成功的实时请求按顺序发出以下事件：

| 服务事件 | 记录的安全信息 |
| --- | --- |
| `request_received` | Function 调用和允许列表中的 Microsoft 跟踪 ID。排除原始正文和任意标头。 |
| `envelope_validated` / `payload_validated` | 允许列表中的正文元数据：已验证的有效负载类型、规范化的 `channel`、`evaluation` 和可选的 `ttlSeconds`。 |
| `delivery_context_decrypted` | 解密已完成。排除明文字段、JWE 和密钥 ID。 |
| `provider_selected` | 已注册的提供商及其身份验证模式。 |
| `provider_credential_resolution_started` | OAuth 凭据来源，以及允许列表中的应用程序、托管标识和令牌租户 ID。 |
| `provider_credential_resolved` | 凭据解析和可用性检查已完成，包含耗时。排除机密、令牌、断言和声明。 |
| `provider_request_build_started` | 提供商正在准备出站请求。 |
| `provider_request_built` | 允许列表中的 HTTP 方法、最终终结点协议/主机/端口/API 路径、HTTPS 和已禁用的重定向。排除查询字符串、授权标头和正文。 |
| `provider_request_started` | 出站发送即将开始，包含其 HTTP 超时。方法和终结点由 `provider_request_built` 记录。 |
| `provider_response_received` | 实际的上游 HTTP 状态。在响应正文读取完成之前发出。 |
| `provider_response_processed` | 映射后的提供商状态/结果、固定的失败分类和持续时间。排除原始提供商描述和正文。 |
| `response_prepared` | 响应状态和指示是否包含 nonce/关联值的布尔值，不包含其值或响应正文。 |
| `request_completed` | 最终 HTTP 状态、结果和耗时。阶段特定字段保留在各自的事件中。 |

JavaScript 使用 `envelope_validated`。Python 和 .NET 使用 `payload_validated`。
评估跳过提供商操作，发出 `evaluation_completed`、`response_prepared` 和 `request_completed`。

失败会发出 `request_failed`，其中包含阶段、原因和 HTTP 状态（.NET 中为 `FailureStage` 和 `FailureReason`）。
提供商结果使用 `Outcome` 和安全分类：`provider_http_error`、`provider_blocked`、`provider_rejected`、
`unrecognized_provider_status`、`missing_provider_message_id` 或 `invalid_provider_json`。
`provider_response_processed` 包含该分类、上游 HTTP 状态和规范化状态，绝不包含描述/正文。
明确的风险/策略阻止使用结果 `Block`、原因 `provider_blocked` 和终结点 HTTP `422`。
提供商 HTTP `401`/`403` 仍作为上游状态可见，但返回终结点 `400`，而不是入站调用方身份验证错误。
凭据获取失败使用 `request_failed`，阶段为 `provider_credentials`、原因为 `credential_unavailable`、HTTP 为 `502`。
此前的 `provider_credential_resolution_failed` 事件提供[凭据诊断](#credential-diagnostics)。
意外失败使用 `unexpected_error`。

`response_prepared` 在成功和失败返回前运行。它不能证明调用方已收到响应。

响应标头到达时记录 `providerHttpStatus`。
上游 `200` 之后仍可能发生正文读取超时：`provider_response_received` 后可能出现 Function 状态为 `504` 的
`request_failed`，且没有映射后的提供商状态或成功确认。
未知状态文本和格式错误的 JSON 绝不写入日志。格式错误的 JSON 在运行提供商结果规则前仅发出
`provider_response_invalid_json`。

<a id="credential-diagnostics"></a>
## 凭据诊断

与请求关联的 `provider_credential_resolution_failed` 事件仅记录从 SDK 错误消息中提取的 `aadstsCode`
（.NET 中为 `AadstsCode`）。它包含 `AADSTS` 后跟 ASCII 数字；没有此类标识符时为 null。
代码不限于下列示例。原始错误文本、响应和凭据绝不写入日志。
Python/.NET 使用事件 ID **1103**，级别为 Error。

| 代码 | 含义和下一步检查 |
|---|---|
| [`AADSTS70025`](https://login.microsoftonline.com/error?code=70025) | 客户端应用程序未配置联合标识凭据。 |
| [`AADSTS70021`](https://login.microsoftonline.com/error?code=70021) | 没有匹配的联合配置；检查颁发者、使用者和受众。 |
| [`AADSTS700016`](https://login.microsoftonline.com/error?code=700016) | 在请求的目录中未找到应用程序；检查应用和租户 ID。仅此不能证明缺少提供商同意。 |

该事件不指明哪个获取步骤失败，也不推断根本原因。null 值不能证明身份验证成功，
也不能证明失败与 Entra 无关。

<a id="safe-fields-and-identifiers"></a>
## 安全字段和标识符

从已验证的允许列表字段构建元数据。排除未知值、租户、区域设置、风险和解密值。

对于随附的 OAuth 提供商，凭据来源为 `managed_identity_client_assertion`。
解析可以复用 SDK 的令牌缓存，而不要求进行新的交换。
凭据持续时间包括解析和可用性检查。

| 运行时 | 凭据来源字段 | 凭据持续时间字段 |
| --- | --- | --- |
| JavaScript | `providerCredentialSource` | `providerCredentialElapsedMs` |
| Python | `credentialSource` | `elapsedMs` |
| C# | `CredentialSource` | `ElapsedMs` |

这些字段出现在对应的凭据事件中。SDK 诊断仍保持抑制状态。

`providerEndpoint` 记录最终的协议、主机、端口和路径。它移除用户信息、查询字符串和片段，
但不移除路径段。不要将机密和个人数据放入 URL 路径。日志记录不会改变请求。

JavaScript 和 Python 事件包含 Function 请求和调用 ID，以及该阶段可用的 Microsoft 跟踪 ID。
JavaScript 还包含已知的通道、评估和提供商上下文。Python 从其适配器和事件参数派生这些字段。
最初只有标头 ID 可用。有效的信封随后可以提供选定的关联值。
即使 Microsoft ID 缺失或发生变化，生成的 Function 请求 ID 仍可关联事件。
日志名称有意区分这些来源：

| 日志字段 | 来源和含义 |
| --- | --- |
| `functionName` | 运行时函数名称：JavaScript/.NET 中为 `SendOtp`，Python 中为 `send_otp`。所有运行时的 HTTP 路由均为 `/api/SendOtp`。 |
| `functionRequestId` | 由此处理程序生成。与失败响应中的 `requestId` 匹配。它不是 Microsoft 的请求 ID。 |
| `functionInvocationId` | Azure Functions 主机调用 ID。没有主机上下文的直接处理程序调用中为 null。 |
| `x-ms-client-request-id` | 来自同名标头的原始 Microsoft 单次尝试 ID，不是调度使用的生成的 Function 请求 ID。 |
| `x-ms-correlation-id` | 原始的选定 Microsoft 关联值：优先使用信封 `correlationId`，然后使用同名标头。现有优先级不变，且绝不包含生成的 Function ID。 |
| `msCorrelationIdSource` | `envelope`、`header` 或 `none`。当信封和标头不同时，标识选定值的来源。 |
| `providerMessageId` | 提供商返回的原始、经提供商规范化的消息/引用 ID，包括 Telesign `reference_id`，用于支持查询。不从传送或 Function ID 填充，但提供商可能回显其收到的 ID。 |
| `providerTenantId` | 配置的 OAuth 令牌租户（`EPP_PROVIDER_TENANT_ID`），不是入站信封的 `tenantId`。与此日志字段不同，部署摘要的 `providerTenantId` 标识 Security Store 租户。 |
| `functionOutboundClientId` | 应用程序用于提供商访问的原始 `EPP_OUTBOUND_CLIENT_ID`，不是 Microsoft 请求 ID。引导式设置在此复用终结点应用客户端 ID。其出站用途与入站受众设置不同。 |
| `functionOutboundManagedIdentityClientId` | 用于获取应用断言的原始配置值 `EPP_OUTBOUND_MI_CLIENT_ID`，不是 Key Vault 标识或该标识的主体/Object ID。 |
| `providerEndpoint` | 已验证的最终出站 URL，不含用户信息、查询字符串或片段。协议、主机/端口和 API 路径仍然可见。 |

外部 ID 保留原始值和大小写。日志仅接受 1-128 个 ASCII 字符，以字母或数字开头，
后续为字母、数字、`.`、`_`、`:` 或 `-`。缺失或无效的值为 null。
无效字段名称出现在 `omittedIdFields` 中，绝不包含其值。
这些检查仅改变日志，不改变请求行为或信任关系。

<a id="levels-and-collection"></a>
## 级别和收集

正常和完成事件使用 **Information**。无效请求、非成功的 4xx 结果和建议使用 **Warning**。
5xx 失败和超时使用 **Error**。
调查时保持 Information 日志启用，但不要启用 SDK/正文跟踪。

筛选器和采样可能移除事件。应用程序事件是日志，而不是主机 Request 遥测。
将 `Request` 排除在采样之外不会保留每个事件。请有意识地配置收集和保留。
Easy Auth 拒绝发生在处理程序之前：请检查平台/身份验证诊断和调用方观察结果，而不要期望出现应用程序事件。

下一步：[验证收集](APPLICATION-INSIGHTS%20-%20zh-CN.md#single-region-configuration)，
然后使用[运行时特定查询](MONITORING%20-%20zh-CN.md#runtime-specific-log-discovery)。
