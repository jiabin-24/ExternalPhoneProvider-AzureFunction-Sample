<a id="deploy-an-external-phone-provider-endpoint"></a>
# 部署外部电话提供商终结点

[文档](README.md) | [设置参考](../setup/docs/README.md) | [故障排除](../setup/docs/Troubleshooting.md)

部署一个 Azure Function 终结点，将 Microsoft Entra ID 连接到 **Infobip、Soprano 或
Telesign**，用于短信和语音。在正式使用之前，先在测试环境中完成以下四个步骤。

<a id="1-get-ready"></a>
## 1. 做好准备

1. 查看 [Microsoft 的电话提供商指南](https://learn.microsoft.com/entra/identity/authentication/concept-phone-providers)，
   并确认提供商可用性、帐户访问权限、通道、目标位置和定价。
2. 准备 Microsoft Entra ID 租户、Azure 订阅和接入负责人。
3. 使用 **PowerShell 模式的 Azure Cloud Shell** 或安装了 Azure CLI 的 **PowerShell 7+**。
   设置需要 Azure CLI **2.60.0+（Flex Consumption，FC1）** 或 **2.48.1+（Premium，EP1）**。
4. 安排 Azure 部署和角色分配权限，以及所需的 Microsoft Entra 角色。
   设置所需的 Microsoft Graph 授权需要**特权角色管理员**。
   激活是由**身份验证策略管理员**执行的独立任务。
5. 检查区域可用性、配额和[费用估算](COST-CALCULATOR%20-%20zh-CN.md)。

有关完整权限和工具要求，请参阅[先决条件](../setup/docs/README.md#prerequisites)。
设置可以在确认后安装 Bicep。

<a id="2-register-your-application"></a>
<a id="2-let-guided-setup-create-your-application"></a>
<a id="3-run-guided-setup"></a>
<a id="3-download-and-run-the-setup-script"></a>
<a id="2-download-and-run-the-setup-script"></a>
## 2. 检出仓库并运行设置脚本

首先确认[所需访问权限和工具](#1-get-ready)。
在私有工作文件夹中打开 PowerShell 并克隆完整仓库：

```powershell
git clone https://github.com/Azure-Samples/ExternalPhoneProvider-AzureFunction-Sample.git
if ($LASTEXITCODE -ne 0) { throw 'Repository checkout failed.' }
Set-Location .\ExternalPhoneProvider-AzureFunction-Sample\setup
```

检查本地脚本和提供商配置后运行；流水线可直接使用 Agent 已检出的仓库：

```powershell
.\Setup-Epp.ps1
```

默认运行时为 JavaScript。要选择其他运行时，请使用
`.\Setup-Epp.ps1 -Language csharp` 或 `.\Setup-Epp.ps1 -Language python`。
在共享工作站上，添加 `-ForceAuthentication` 以重新登录。

![演示下载、检查和启动 Setup-Epp.ps1 的 PowerShell 会话](images/onboarding/cloud-shell-run-setup.png)

完成各项提示：

| 选项 | 指导 |
| --- | --- |
| 租户和订阅 | 选择步骤 1 中准备的客户环境。 |
| 应用程序 | 选择 **Create a new application（创建新应用程序）**，接受 **EPP Application** 或输入自己的名称。重新运行时，选择现有应用程序。 |
| Azure 区域 | 选择满足组织要求的可用区域。EU 租户会收到 EU 数据边界建议。 |
| 提供商 | 输入 **Infobip**、**Soprano** 或 **Telesign**。 |
| 托管计划 | **FC1** 是默认值，可缩减到零。**EP1** 保持付费预热容量。请参阅[计划详情](../setup/docs/README.md#service-plan-selection)。 |
| 资源前缀 | 使用 2-8 个小写字母或数字，以字母开头。默认值为 `epp`。 |

设置会根据租户检测 **EU 或 Global 提供商路由**，并配置两个通道。
它会下载运行时的发布包并验证其校验和。

![使用 Telesign、租户检测到的 Global 路由、JavaScript、FC1 和 contoso 前缀的选择示例](images/onboarding/cloud-shell-choose-options.png)

*示例选项。提示内容取决于所选租户和应用程序。*

> [!IMPORTANT]
> 如果应用程序已有加密证书，**Replace（替换）是默认选项**。
> 若要保留当前证书，请明确选择 **Reuse（重用）**。替换会影响共享该应用程序的
> 每个终结点。继续之前，请查看[证书选择](../setup/docs/README.md#encryption-certificate-selection)。

检查部署计划，包括帐户、区域、提供商 URL、资源名称、
权限和证书操作。输入 **Yes** 或 **Y** 以部署。输入 **No**、**N** 或
按 Enter 取消。

如果选择了新应用程序，计划会显示其显示名称和资源命名模式。
批准后，设置会打印新的客户端 ID 和解析后的资源名称。
对于现有部署，请使用其原始应用程序客户端 ID 和资源前缀。

保持会话打开，直到设置报告 **Deployment completed successfully（部署成功完成）** 并保存
部署摘要。保留私有 `epp-output` 文件夹，尤其是在使用临时
Cloud Shell 会话时。稍后会用到摘要中的**终结点 URL** 和**应用程序客户端 ID**。

![突出显示终结点 URL、应用程序客户端 ID、保存的 JSON 和后续步骤的部署完成摘要示意图](images/onboarding/cloud-shell-deployment-complete.png)

要保留交接信息：

1. 打开保存的 `deployment-*.json`，验证租户、订阅、提供商和资源名称。
2. 记录 `endpointUrl`、`applicationId`、`encryptionKeyId` 和 `certificateExpiresUtc`。
3. 将摘要和公共 `.cer` 文件保存在受限的运营存储中。
4. 在临时 Cloud Shell 会话中，关闭会话前使用文件下载控件
   保存这些文件。

要在以后查找创建的应用程序，打开 **Microsoft Entra 管理中心** > **应用注册**，
选择该应用程序并打开**概述**。使用其**应用程序（客户端）ID**，而不是对象 ID。

![应用程序概述中标明设置保存的客户端 ID 和租户 ID](images/onboarding/app-registration-overview.png)

设置会创建 Function App、托管计划、存储、Key Vault、标识和监视
资源，并验证加密密钥引用、Easy Auth 和 Function 注册。
在摘要记录的资源组中查找这些资源：

![包含 Function App、托管计划、存储、Key Vault、标识和监视资源的资源组示例](images/onboarding/resource-group.png)

如果设置在创建应用程序后失败，请重用
`application-<client-id>.json` 中的客户端 ID 和原始资源前缀。按照
[安全恢复](../setup/docs/Troubleshooting.md#recover-without-destructive-cleanup)操作，
而不是创建另一个应用或删除资源。

<a id="4-connect-your-provider-and-test"></a>
<a id="3-connect-your-provider-and-test"></a>
## 3. 连接提供商并测试

1. 完成[提供商 OAuth 授权](ONBOARDING%20-%20zh-CN.md#complete-provider-authentication)。
   设置配置客户侧联合身份；提供商授权客户
   应用程序和帐户。
2. 在 Function App 中，打开**设置** > **身份验证**。确认已启用身份验证、
   访问需要身份验证，且未经身份验证的请求返回 **HTTP 401**。
3. 使用获授权的 Microsoft 调用方和租户提供的测试流程运行
   [终结点检查](ONBOARDING%20-%20zh-CN.md#validate-the-deployed-endpoint)。
4. 在针对每个预期通道执行受控的实时测试前，
   确认调用方拒绝行为以及**评估**成功。
5. 分别确认提供商接受、收件人送达和[请求遥测](MONITORING%20-%20zh-CN.md)。

![Function 身份验证页面显示已启用身份验证、访问必须经过身份验证，以及未经身份验证的请求返回 HTTP 401](images/onboarding/authentication.png)

保持 Easy Auth 启用。普通 Azure CLI 令牌不是获授权的 Microsoft 调用方。
评估会检查身份验证和解密，而不发送消息。
对于实时请求，`200` 表示提供商已接受。重试前请调查超时，因为
提供商可能已经接受了请求。

<a id="5-activate-and-hand-over"></a>
<a id="4-activate-and-hand-over"></a>
## 4. 激活并交接

请策略管理员按照适用于租户的
[激活指南](../setup/docs/README.md#activate-the-endpoint)操作。
使用已保存部署摘要中的终结点 URL 和应用程序客户端 ID：

1. 保存当前短信或语音策略及其目标范围。
2. 使用 `telecomProviderSettings`
   [在 Graph Explorer 中配置评估](../setup/docs/README.md#configure-evaluation-in-graph-explorer)。
3. 回读保存的策略，验证终结点、应用 ID、评估标志和百分比。
4. 检查评估遥测，然后以商定的增量
   [推出实时流量](../setup/docs/README.md#evaluation-and-percentage-rollout)，并进行受控的送达检查。
5. 如果回读或送达检查失败，恢复之前的策略。

短信和语音可使用同一终结点。为每个通道重复策略配置和验证。

交接前：

- 保存之前的策略并商定[回滚流程](../setup/docs/README.md#rollback-and-decommissioning)。
- 确认评估、受控实时送达和策略回读。
- 创建并测试[警报和通知](MONITORING%20-%20zh-CN.md#alerts)。
- 为提供商访问、[证书续订](../setup/docs/README.md#encryption-certificate-lifecycle)、
  支持和费用指定负责人。

将部署摘要、策略快照和安全的验证证据保存在受限存储中。
