using System.Net;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Extensions.Logging;

namespace Epp.Otp.Providers;

public sealed class AliyunProvider(IEnv credentialEnv) : PhoneProviderBase
{
    public override string Name => "aliyun";
    public override string AuthenticationMode => "apiKey";

    public override Task<ProviderCredentials> FetchCredentialsAsync(
        AppConfig config, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(new ProviderCredentials(
            AuthenticationMode,
            Secret: Required(credentialEnv, "ALIBABA_CLOUD_ACCESS_KEY_SECRET"),
            Identity: Required(credentialEnv, "ALIBABA_CLOUD_ACCESS_KEY_ID")));
    }

    public override Task<ProviderResult> SendOtpAsync(
        string channel, string endpoint, OtpDelivery delivery, ProviderCredentials credentials,
        IEnv env, HttpClient client, int timeoutMs, ILogger? logger = null)
    {
        var isVerification = Uri.TryCreate(endpoint, UriKind.Absolute, out var uri)
            && uri.Host.Equals("dypnsapi.aliyuncs.com", StringComparison.OrdinalIgnoreCase);
        return SendJsonAsync<Response>(
            () => CreateRequest(channel, endpoint, delivery, credentials, env),
            (payload, status) => MapResponse(payload, status, isVerification), client, timeoutMs, logger);
    }

    private static HttpRequestMessage CreateRequest(
        string channel, string endpoint, OtpDelivery delivery, ProviderCredentials credentials, IEnv env)
    {
        if (channel != "sms")
            throw new InvalidOperationException("Aliyun only supports the sms channel.");
        if (!IsHttpsEndpoint(endpoint)
            || !Uri.TryCreate(endpoint, UriKind.Absolute, out var uri)
            || uri.AbsolutePath != "/" || !string.IsNullOrEmpty(uri.Query))
            throw new InvalidOperationException("Aliyun requires a root HTTPS endpoint without a query.");
        var isVerification = uri.Host.Equals("dypnsapi.aliyuncs.com", StringComparison.OrdinalIgnoreCase);
        if (!isVerification && !uri.Host.Equals("dysmsapi.aliyuncs.com", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Aliyun requires a supported SMS or phone verification endpoint.");
        if (credentials.Mode != "apiKey" || string.IsNullOrWhiteSpace(credentials.Identity)
            || string.IsNullOrWhiteSpace(credentials.Secret))
            throw new InvalidOperationException("Aliyun AccessKey credentials are required.");
        if (string.IsNullOrWhiteSpace(delivery.Otp))
            throw new InvalidOperationException("Aliyun requires the Entra-provided otp.");

        var phone = delivery.PhoneNumber.Trim();
        if (phone.StartsWith("+86", StringComparison.Ordinal)) phone = phone[3..];
        if (phone.Length != 11 || phone[0] != '1' || phone.Any(c => c < '0' || c > '9'))
            throw new InvalidOperationException("Aliyun requires a mainland China mobile number.");

        var template = new Dictionary<string, string> { ["code"] = delivery.Otp };
        if (isVerification) template["min"] = "5";
        var parameters = new Dictionary<string, string>
        {
            [isVerification ? "PhoneNumber" : "PhoneNumbers"] = phone,
            ["SignName"] = Required(env, "ALIYUN_SMS_SIGN_NAME"),
            ["TemplateCode"] = Required(env, "ALIYUN_SMS_TEMPLATE_CODE"),
            ["TemplateParam"] = JsonSerializer.Serialize(template),
        };
        if (isVerification)
        {
            parameters["CountryCode"] = "86";
            parameters["ValidTime"] = "300";
            parameters["ReturnVerifyCode"] = "false";
            parameters["AutoRetry"] = "0";
        }
        var query = AliyunAcs3Signer.BuildCanonicalQuery(parameters);
        var request = new HttpRequestMessage(HttpMethod.Post, uri.AbsoluteUri + "?" + query);
        try
        {
            request.Headers.Add("x-acs-action", isVerification ? "SendSmsVerifyCode" : "SendSms");
            request.Headers.Add("x-acs-version", "2017-05-25");
            request.Headers.Accept.ParseAdd("application/json");
            AliyunAcs3Signer.Sign(request, query, credentials.Identity, credentials.Secret,
                env.Get("ALIBABA_CLOUD_SECURITY_TOKEN"), DateTime.UtcNow, Guid.NewGuid().ToString("N"));
            return request;
        }
        catch
        {
            request.Dispose();
            throw;
        }
    }

    private static ProviderResult MapResponse(Response? payload, HttpStatusCode httpStatus, bool isVerification)
    {
        var recognized = !string.IsNullOrWhiteSpace(payload?.Code);
        var outcome = (int)httpStatus is >= 200 and < 300 && payload?.Code == "OK"
            && (!isVerification || payload.Success == true)
            ? Outcome.Continue : Outcome.Fail;
        return new ProviderResult(outcome, recognized, (int)httpStatus,
            (isVerification ? payload?.Model?.BizId : payload?.BizId) ?? payload?.RequestId,
            ProviderStatusCode: payload?.Code)
        {
            FailureReason = ClassifyFailure(httpStatus, outcome, recognized),
        };
    }

    private static string Required(IEnv env, string name)
    {
        var value = env.Get(name);
        return !string.IsNullOrWhiteSpace(value) ? value
            : throw new InvalidOperationException(name + " is required for Aliyun.");
    }

    private sealed record Response(
        [property: JsonPropertyName("Code")] string? Code,
        [property: JsonPropertyName("BizId")] string? BizId,
        [property: JsonPropertyName("RequestId")] string? RequestId,
        [property: JsonPropertyName("Success")] bool? Success,
        [property: JsonPropertyName("Model")] VerificationModel? Model);

    private sealed record VerificationModel(
        [property: JsonPropertyName("BizId")] string? BizId);
}
