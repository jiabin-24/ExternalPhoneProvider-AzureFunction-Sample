# 阿里云短信转发服务

此目录是阿里云函数计算 Web 函数的 Python 服务。链路为
`Entra -> Azure Function -> Python /send -> 阿里云短信 API`。
Azure Function 仍负责 Entra 入站认证和 JWE 解密；Python 不接收 JWE 私钥或 Entra 原始令牌。
原 `aliyun` 直连模式不变，新模式必须显式选择 `aliyun-relay`。

## 1. Entra 与托管标识

以下要求适用于 Azure 公有云，Python 的令牌验证固定使用对应租户的 v2.0 签发者和签名公钥。

1. 在 Azure Function 上启用系统分配托管标识，或附加用户分配托管标识。记录该标识服务主体的
   **对象 ID** 和 **应用（客户端）ID**；它们不是 Function 的 Entra 入站应用 ID。
2. 在同一 Entra 租户中，为 Python API 新建专用单租户应用注册，记录其应用客户端 ID。
   将应用的 Application ID URI 设置为 `api://<python-api-client-id>`；将 API 接受的访问令牌版本
   设为 2（Graph 应用对象的 `api.requestedAccessTokenVersion`）。不要复用 BYOT 加密证书。
3. 在此 API 应用中创建启用的应用角色，允许的成员类型选择 **Applications**，值为 `Sms.Send`。
   把角色分配给第 1 步的托管标识服务主体。使用
   [微软托管标识应用角色分配指南](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/assign-app-role-managed-identity-powershell)
   中的 `New-MgServicePrincipalAppRoleAssignment`，不要误用 Azure 资源的 RBAC 角色分配。
   按指南准备 Graph 权限；角色和托管标识令牌缓存可能延迟生效。
4. Python 验证签名、有效期、签发者、租户、受众、`Sms.Send`、托管标识客户端 ID 和对象 ID。
   只有签名有效且所有检查通过才允许发送。无法获取签名公钥时返回 `503`，不会降级放行。

## 2. 创建阿里云 Web 函数

在与目标运行环境一致的 Linux/Python 环境构建代码包，安装 `requirements.txt` 依赖到代码包内，
将 `app.py` 放在包根目录。按[阿里云 Web 函数说明](https://www.alibabacloud.com/help/en/functioncompute/web-function-quick-start)
创建 Python Web 函数；设置监听端口 `9000`，启动命令：

```text
gunicorn --bind 0.0.0.0:9000 'app:create_app()'
```

配置 HTTPS 访问入口和以下环境变量；生产环境使用阿里云侧受控的密钥存储/注入机制，
不要将实际密钥放进代码、部署包、日志或本文件。

| 变量 | 值 |
| --- | --- |
| `ENTRA_TENANT_ID` | 第 1 步租户 ID |
| `ENTRA_API_CLIENT_ID` | Python API 应用客户端 ID，作为 v2 令牌受众 |
| `ENTRA_CALLER_CLIENT_ID` | Azure 托管标识的客户端 ID |
| `ENTRA_CALLER_OBJECT_ID` | 同一托管标识的服务主体对象 ID |
| `ALIYUN_SMS_PRODUCT` | `sms`（短信服务）或 `verification`（号码认证服务） |
| `ALIYUN_SMS_SIGN_NAME` | 所选产品匹配的签名 |
| `ALIYUN_SMS_TEMPLATE_CODE` | 所选产品匹配的模板 |
| `ALIBABA_CLOUD_ACCESS_KEY_ID` | 阿里云 RAM AccessKey ID |
| `ALIBABA_CLOUD_ACCESS_KEY_SECRET` | 对应 AccessKey Secret |
| `ALIBABA_CLOUD_SECURITY_TOKEN` | 仅使用 STS 临时凭据时需要 |

RAM 身份仅授予所选产品需要的 `dysms:SendSms` 或 `dypns:SendSmsVerifyCode` 权限。
当前服务读取上述注入值，**不会自动获取或刷新 RAM 角色/STS 凭据**；使用临时凭据时需由部署平台
负责同步更新三项并重启/更新实例。短信模板使用原 Entra OTP，保留前导零；号码认证产品使用
`code`、`min=5`、`ValidTime=300`、`ReturnVerifyCode=false` 和 `AutoRetry=0`。

入口需要允许 Azure Function 经 HTTPS 访问，Python 需要访问 `login.microsoftonline.com` 的
签名密钥端点及所选阿里云短信 API。限制入口和出站网络、禁用请求正文及授权头日志，并配置限流、
告警和密钥轮换。HTTPS 和网络限制不能代替令牌验证。

## 3. 切换 Azure Function

先按 [原有 .NET 指南](../dotnet/README.md) 部署包含本改动的包，保留 Easy Auth 和 Entra
加密密钥配置。部署脚本目前只配置原 `aliyun` 直连；以下设置需在部署后单独配置，重新运行脚本
可能覆盖它们。先备份现有设置，安排测试和回滚窗口。

| Function App 设置 | 值 |
| --- | --- |
| `EPP_PROVIDER_NAME` | `aliyun-relay` |
| `EPP_PROVIDER_AUTH_MODE` | `oauth` |
| `EPP_PROVIDER_SMS_ENDPOINT` | `https://<python-web-function-host>/send`，不要使用查询参数或用户信息 |
| `EPP_PROVIDER_SCOPE` | `api://<python-api-client-id>/.default` |
| `EPP_OUTBOUND_MI_CLIENT_ID` | 用户分配标识的客户端 ID；使用系统分配标识时不设置 |
| `EPP_PROVIDER_TIMEOUT_MS` | 可选；现有默认 `1500`、上限 `2500` 毫秒 |

确认 Python 所配置的调用方 ID 和实际使用的托管标识一致。确认新链路通过测试后，
从 Azure Function 移除不再需要的阿里云 AccessKey 配置及引用；保留回滚所需配置时须遵守密钥管理政策。
这些 AccessKey 只需要出现在阿里云侧。Azure 不向 Python 转发 Entra 入站令牌、nonce 或短信正文。

## 4. 验证与回滚

1. 在不带令牌、错误租户/受众、错误调用方和无 `Sms.Send` 角色的情况下请求 `/send`，
   确认分别被拒绝，且不产生短信。
2. 在 Entra 评估模式验证完整链路。未命中 `EvaluationUsers` 白名单的评估请求不会调用 Python；
   命中白名单才会真实发送。
3. 使用受控号码验证 live 模式：确认 Python 返回 `accepted`、阿里云接受发送、手机实际收到
   与 Entra 验证一致的 OTP。`accepted` 只表示阿里云接受请求，不保证送达。
4. 检查跨云延迟和冷启动是否满足 Azure Function 的 2.5 秒提供商调用上限；上线前量测并规划预热。
   令牌获取另有最多 5 秒的现有凭据获取时限。超时后先检查发送记录，不自动重试，避免重复短信。
5. 回滚时恢复备份的 `EPP_PROVIDER_NAME=aliyun`、`apiKey`、阿里云 endpoint 和 Azure 侧原凭据。
   恢复后重做评估及受控发送验证。

本仓库测试使用模拟服务，不会发送真实短信。部署到两个云以及实时投递必须在目标环境验证。
