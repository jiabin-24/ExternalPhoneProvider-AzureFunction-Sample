<a id="multi-region-resiliency"></a>
# 多区域复原能力

[文档](README.md) | [单区域部署](GETTING-STARTED%20-%20zh-CN.md) | [监视](MONITORING%20-%20zh-CN.md)

在两个 Azure 区域中部署终结点，以便在某一区域不可用时支持恢复。
**Azure Front Door** 是路由服务，提供一个公共 HTTPS URL，并将请求
定向到区域 Function App。每个区域 Function App 在 Front Door 中称为**源站（origin）**。

本指南使用两个活动区域、Linux Premium 托管，并在两个区域中使用同一提供商。
从已验证的[单区域终结点](GETTING-STARTED%20-%20zh-CN.md)开始。

<a id="architecture"></a>
## 架构

![一个 Front Door 终结点路由到两个区域 Function，每个 Function 都具有 Easy Auth、匹配的加密证书、自身的 OAuth 标识和区域监视](images/multi-region-architecture.png)

[打开原尺寸图](images/multi-region-architecture.svg)。
Front Door 将每个请求路由到符合条件的源站。每个区域 Function 验证
同一调用方、使用同一 RSA 密钥解密，并获取自己的提供商 OAuth 令牌。

<a id="1-plan-the-regions-and-capacity"></a>
## 1. 规划区域和容量

1. 选择满足可用性、数据驻留和提供商要求的两个区域。
2. 检查 Premium 托管、存储、Key Vault 和监视的区域可用性及配额。
3. 将每个区域的容量配置为在另一区域不可用时承载**全部峰值工作负载**。
   对于通常均衡的双区域部署，这意味着至少是其常规份额的两倍，
   还需加上应对突发流量的容量。
4. 为两个区域部署、Front Door、遥测和提供商流量编制预算。
5. 测试前商定延迟、恢复、错误率和费用阈值。

记录应用程序客户端 ID、令牌颁发者和受众、获授权的 Microsoft 调用方、
加密证书、包版本和提供商配置。除区域特定资源和标识外，
在两个区域中使用相同值。

<a id="2-prepare-the-regional-function-apps"></a>
## 2. 准备区域 Function App

通过 Azure 部署流程预配每个区域。参考
[基础结构配置](../setup/infra/resources.bicep)和
[自定义部署清单](ONBOARDING%20-%20zh-CN.md#custom-deployment)。

1. 在每个区域创建 Function App、Premium 计划、存储帐户、Key Vault、出站托管标识、
   Application Insights 资源和 Log Analytics 工作区。
2. 为资源指定唯一名称，并在配置期间关闭公共入站访问。
3. 将同一运行时和包部署到两个 Function。保持包存储私有，并使用
   托管标识进行访问。
4. 在 Easy Auth 中配置相同的应用程序客户端 ID、颁发者、受众和获批的调用方允许列表。
   对 `/api/SendOtp` 要求 HTTPS 和身份验证。
5. 配置相同的提供商和通道 URL。将每个区域的
   `EPP_OUTBOUND_MI_CLIENT_ID` 设置为其自己的出站标识。
6. 为每个出站标识添加联合身份，并完成
   [提供商 OAuth 授权](ONBOARDING%20-%20zh-CN.md#complete-provider-authentication)。
7. 独立验证每个区域 Function 的遥测。

集中管理共享应用程序的标识符 URI、权限、证书和联合身份。
添加区域时保留现有配置。
每个区域应使用自己的存储和保管库，以便存活的 Function 可以启动，
而不依赖不可用的区域。

<a id="3-use-the-same-encryption-certificate-in-both-regions"></a>
## 3. 在两个区域使用同一加密证书

Microsoft Entra ID 必须能够加密可由任一 Function 解密的请求。
在两个区域保管库中使用同一加密证书及其对应的 RSA 私钥。

1. 通过批准的安全流程传输证书。
   [Key Vault 证书备份和还原](https://learn.microsoft.com/azure/key-vault/general/backup)
   会传输加密备份，并要求**相同订阅和 Azure 地理位置**。
   如果区域不在这些边界内，请评估其他安全传输方法。
2. 授予每个 Function 的系统分配标识读取其区域证书机密的权限。
3. 将 `EPP_DECRYPTION_KEY_PEM` 设置为该证书的**带版本 PEM 支持机密引用**。
   使用 Key Vault 返回的机密标识符；证书版本和机密版本可能不同。
4. 验证两个区域证书都与已注册的公共证书匹配，且每个
   Function 的 Key Vault 引用都成功解析。

对于支持边界内的备份/还原传输，打开源保管库的
**证书**，选择该证书，然后选择**下载备份**。在目标保管库中，
打开**证书** > **还原备份**并选择该加密备份。将备份保存在
受限存储中，确认还原后的证书和支持机密，并按照
组织的保留策略处理备份。

不要将私钥放入源代码、日志和支持材料中。还原的证书是独立
副本：跨所有区域协调[续订](../setup/docs/README.md#encryption-certificate-lifecycle)、应用
注册更改和 Function 引用。

<a id="4-add-a-readiness-endpoint"></a>
## 4. 添加就绪终结点

为 Front Door 运行状况探测创建专用路由，例如 `/api/health/ready`。

| 要求 | 行为 |
| --- | --- |
| 方法 | 支持 HTTPS `HEAD` 和 `GET`；`HEAD` 不返回正文。 |
| 就绪 | 处理程序正在运行且配置的解密密钥可用时，返回 `200`。 |
| 未就绪 | 返回通用的 `503`。 |
| 副作用 | 保持检查不进行传送：不发送 OTP，也不调用电话提供商。 |
| 响应 | 使用 `Cache-Control: no-store`；排除密钥、凭据和配置详情。 |
| 访问 | 将 Easy Auth 的 `globalValidation.excludedPaths` 设置为仅此精确的就绪路径，并保留步骤 6 中的源站访问限制。 |

保持 `/api/SendOtp` 受保护。Front Door 探测不携带获授权的 Microsoft 调用方
令牌，因此对 SendOtp 进行探测会测试拒绝行为，而不是就绪状态。
Front Door 仅将 `200` 视为正常。请参阅[运行状况探测](https://learn.microsoft.com/azure/frontdoor/health-probes)。

<a id="5-configure-front-door"></a>
## 5. 配置 Front Door

在 Azure 门户中，创建 **Front Door Standard 或 Premium** 配置文件、一个终结点和
一个源站组。将两个区域 Function App 添加为源站。

使用以下初始设置，并在验证期间进行调整：

| 设置 | 值 |
| --- | --- |
| 源站主机名和主机标头 | 对应 Function App 的默认主机名 |
| 源站协议 | 端口 443 上的 HTTPS，启用证书名称验证 |
| 优先级 | 两个源站均为 `1` |
| 权重 | 相同权重，例如每个源站为 `1000` |
| 会话相关性 | 禁用 |
| 运行状况探测 | 对就绪路由使用 HTTPS `HEAD` |
| 探测间隔 | 30 秒 |
| 样本大小 / 所需成功次数 | 4 / 3 |
| 额外延迟 | 50 毫秒 |
| 路由路径 | `/api/SendOtp` 和就绪路由 |
| 客户端和转发协议 | 仅 HTTPS |
| 缓存 | 禁用 |

将路由与终结点的域和源站组关联。保留原始
`Authorization` 标头和加密请求正文。将源站响应超时设置在
商定的端到端请求预算内。

在 **Front Door 管理器**中，打开终结点、添加路由、选择域和源站组，
然后保存。在**源站组** > **你的组** > **源站**下，确认两个区域
Function 主机名均已启用。在此路由上保持源站托管标识身份验证禁用，
以便 Front Door 保留 Microsoft 调用方的 `Authorization` 标头。

公共 URL 为 `https://<front-door-host>/api/SendOtp`。令牌受众仍然是
配置的终结点应用程序受众。

Front Door 根据运行状况、优先级、延迟和权重选择源站。相同权重并不
保证精确的流量分配比例。请参阅[路由方法](https://learn.microsoft.com/azure/frontdoor/routing-methods)。

<a id="6-restrict-access-to-each-origin"></a>
## 6. 限制对每个源站的访问

在每个 Function App 的**网络**下配置访问限制：

1. 为 **`AzureFrontDoor.Backend` 服务标记**添加允许规则。
2. 在该规则中，要求 **`X-Azure-FDID`** 与配置文件的 **Front Door ID** 匹配。
3. 将不匹配的请求设置为**拒绝**。
4. 确认 Easy Auth 仍要求 SendOtp 使用获批的 Microsoft 调用方。
5. 审查规则后，启用 Front Door 所需的入站访问。

同时使用服务标记和配置文件 ID 条件。单独的标头可以伪造，而
仅使用服务标记也会允许其他 Front Door 配置文件。
将部署访问保护与公共应用程序路由的保护分别保留。
请参阅[源站安全](https://learn.microsoft.com/azure/frontdoor/origin-security)。

<a id="7-validate-the-shared-endpoint"></a>
## 7. 验证共享终结点

使用获授权的调用方和受控测试数据。

| 检查 | 预期结果 |
| --- | --- |
| 直接访问 Function，包括伪造 Front Door ID 标头 | 被源站访问限制拒绝 |
| 通过 Front Door 使用缺失、无效或未经授权的调用方令牌 | 被拒绝 |
| 通过 Front Door 进行有效的加密评估 | 匹配的 nonce 和关联的区域遥测 |
| 由每个源站提供评估服务 | 两个源站使用同一已注册证书成功解密 |
| 受控的实时短信和语音测试 | 提供商接受，并单独确认收件人送达 |

在测试环境中，临时依次优先使用一个源站，以便通过
Front Door 验证两个源站，然后恢复相同优先级。

就绪检查和评估覆盖路径的不同部分。通过受控实时检查验证提供商授权和
传送。

<a id="8-test-regional-recovery"></a>
## 8. 测试区域恢复

在非生产环境中运行恢复测试，事先商定停止时间、中止阈值
和还原负责人。

1. 确认两个源站均正常，并在处理获授权的评估请求。
2. 限制评估流量，并记录请求时间、状态、延迟和服务区域。
3. 停止一个测试 Function，同时保持其 Front Door 源站**启用**。这测试的是
   基于运行状况的路由，而不是手动移除源站。
4. 确认流量在恢复目标时间内到达存活区域。记录切换期间的失败
   和超时。
5. 还原 Function，确认两个区域均正常并再次提供服务。
6. 在另一个方向重复测试。

每次测试前，保存路由、访问规则、包版本和证书引用。
记录故障时间、首次探测失败、客户端失败和存活区域中的首次成功请求。
当测试结束或达到中止阈值时，还原原始状态，
即使测试运行程序失败也要执行。等待两个源站稳定后再测试另一方向。

验证每个存活区域的全部峰值容量。评估负载覆盖身份验证、
解密和路由；使用提供商批准的不进行传送的测试系统，在负载下测试凭据
获取和提供商延迟。还应在另一区域的存储和
保管库不可用时测试启动，防止缓存的密钥或令牌掩盖跨区域依赖关系。

当所有源站都不正常时，Front Door 可以路由到所有源站。保持身份验证和
请求验证独立于探测运行状况持续有效。实际测量恢复情况，而不要假定
零停机，并在重试前调查不确定的实时发送结果。

<a id="9-activate-operate-and-roll-back"></a>
## 9. 激活、运行和回滚

验证和恢复测试通过后，使用 Front Door URL
和终结点应用程序客户端 ID 按照[激活流程](../setup/docs/README.md#activate-the-endpoint)操作。
保存之前的策略，保留无关设置，
并回读更改。

监视每个 Function、其依赖项以及 Front Door 的源站运行状况、延迟和响应
状态。使用[跨工作区查询](MONITORING%20-%20zh-CN.md#multiple-deployments)保持区域结果
可见。

保留之前的策略、包、身份验证设置、访问规则和证书
引用。如果回滚到直接 Function URL，请在保持 Easy Auth 启用的同时，
还原其获批的直接访问规则，然后更新策略并验证传送。
只有在流量已迁移且满足保留要求后，才停用额外资源。
